import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/bridge/native_utf8.dart';

void main() {
  group('withNativeUtf8', () {
    test('把 Dart 字符串编码为 NUL 结尾 UTF-8 原生内存并传递 body 返回值', () {
      final result = withNativeUtf8('严先生祠堂记abc', (ptr) {
        expect(ptr.toDartString(), '严先生祠堂记abc');
        final bytes = ptr.cast<Uint8>();
        final encoded = utf8.encode('严先生祠堂记abc');
        for (var i = 0; i < encoded.length; i++) {
          expect(bytes[i], encoded[i]);
        }
        expect(bytes[encoded.length], 0, reason: '末尾必须有 NUL 终止符');
        return 42;
      });
      expect(result, 42);
    });

    test('空串编码为仅含 NUL 的缓冲区', () {
      var calls = 0;
      final result = withNativeUtf8('', (ptr) {
        calls++;
        expect(ptr.cast<Uint8>()[0], 0);
        return ptr.toDartString();
      });
      expect(calls, 1);
      expect(result, '');
    });

    test('body 抛错时异常原样传播', () {
      expect(
        () => withNativeUtf8<String>('x', (ptr) => throw StateError('boom')),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'boom')),
      );
    });

    test('可嵌套使用，内层释放不影响外层', () {
      final combined = withNativeUtf8(
        '甲',
        (a) => withNativeUtf8('乙', (b) => '${a.toDartString()}${b.toDartString()}'),
      );
      expect(combined, '甲乙');
    });

    test('重复调用持续可用（成对释放）', () {
      for (var i = 0; i < 200; i++) {
        final value = withNativeUtf8('第$i次', (ptr) => ptr.toDartString());
        expect(value, '第$i次');
      }
    });
  });
}
