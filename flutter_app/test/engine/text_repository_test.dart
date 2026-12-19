import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/bridge/c_types.dart';
import 'package:chinese_classical_rec_sys/engine/app_logger.dart';
import 'package:chinese_classical_rec_sys/engine/ffi_call.dart';
import 'package:chinese_classical_rec_sys/engine/text_repository.dart';

/// 模拟 C 侧写字段：在容量内写入 UTF-8 字节并补 NUL。
void _writeCString(Pointer<Utf8> out, String value, int capacity) {
  final bytes = utf8.encode(value);
  final buf = out.cast<Uint8>();
  final n = bytes.length < capacity ? bytes.length : capacity - 1;
  for (var i = 0; i < n; i++) {
    buf[i] = bytes[i];
  }
  buf[n] = 0;
}

void main() {
  late List<String> logs;

  setUp(() {
    logs = <String>[];
    AppLogger().sinkOverride = (level, message) => logs.add('$level:$message');
  });

  tearDown(() {
    AppLogger().sinkOverride = null;
  });

  group('TextRepository.readUtf8', () {
    const capacity = 64;

    String readField(
      int rc,
      void Function(Pointer<Utf8> out, int maxLen) fill,
    ) {
      return TextRepository.readUtf8(
        7,
        (id, out, maxLen) {
          expect(id, 7, reason: 'text_id 应原样传给桥函数');
          expect(maxLen, capacity, reason: '缓冲区容量应传给桥函数');
          fill(out, maxLen);
          return rc;
        },
        'text_get_annotations',
        capacity: capacity,
      );
    }

    test('正常读取：多字节 UTF-8 与换行原样返回', () {
      const raw = '〔1〕严先生：指严光。\n〔2〕祠堂：祭祀之所。';
      final result = readField(
        BridgeError.ok,
        (out, maxLen) => _writeCString(out, raw, maxLen),
      );
      expect(result, raw);
      expect(logs, isEmpty);
    });

    test('列值为空串（BRIDGE_OK + 首字节 NUL）：返回空串', () {
      final result = readField(
        BridgeError.ok,
        (out, maxLen) => _writeCString(out, '', maxLen),
      );
      expect(result, '');
    });

    test('缓冲区被填满且无 NUL 时读取整个容量，不越界', () {
      final result = readField(BridgeError.ok, (out, maxLen) {
        final buf = out.cast<Uint8>();
        for (var i = 0; i < maxLen; i++) {
          buf[i] = 0x61; // 'a'，故意不写 NUL
        }
      });
      expect(result, 'a' * capacity);
    });

    test('中间出现 NUL 时只解码其前的内容', () {
      final result = readField(BridgeError.ok, (out, maxLen) {
        final buf = out.cast<Uint8>();
        buf[0] = 0x61; // a
        buf[1] = 0;
        buf[2] = 0x62; // b
      });
      expect(result, 'a');
    });

    test('无效 UTF-8 字节降级为替换符而不抛错', () {
      final result = readField(BridgeError.ok, (out, maxLen) {
        final buf = out.cast<Uint8>();
        buf[0] = 0xE4;
        buf[1] = 0xBD; // 截断的三字节序列
        buf[2] = 0;
      });
      expect(result, contains('\uFFFD'));
    });

    // C 侧 text_get_annotations / text_get_translation：文本行不存在或列查询失败
    // 返回 BRIDGE_ERR_TEXT；列值为 NULL/空串则返回 BRIDGE_OK + 空串。
    test('BRIDGE_ERR_TEXT：文本行不存在或列查询失败时静默降级为空串且不记日志', () {
      final result = readField(
        BridgeError.errText,
        (out, maxLen) => _writeCString(out, '不应被读取', maxLen),
      );
      expect(result, '');
      expect(logs, isEmpty);
    });

    test('其他错误码：抛 FfiException 并记录操作与错误码', () {
      expect(
        () => readField(BridgeError.errNotInit, (out, maxLen) => _writeCString(out, '', maxLen)),
        throwsA(
          isA<FfiException>()
              .having((e) => e.operation, 'operation', 'text_get_annotations')
              .having((e) => e.code, 'code', BridgeError.errNotInit),
        ),
      );
      expect(logs, hasLength(1));
      expect(logs.single, contains('text_get_annotations'));
      expect(logs.single, contains('BRIDGE_ERR_NOT_INIT'));
    });
  });
}
