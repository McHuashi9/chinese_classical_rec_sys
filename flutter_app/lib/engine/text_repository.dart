import 'dart:convert';
import 'dart:ffi';
import 'package:ffi/ffi.dart';
import 'package:chinese_classical_rec_sys/bridge/ffi_bindings.dart';
import 'package:chinese_classical_rec_sys/bridge/c_types.dart';
import 'package:chinese_classical_rec_sys/models/text.dart';

import 'ffi_call.dart';

/// 注释 / 译文输出缓冲区上限，与 C 侧 `text_get_*` 的 `max_len` 约定一致。
const int _textFieldCapacity = 65536;

class TextRepository {
  final NativeBridge _bridge;
  final List<ChineseText> _textCache = [];

  TextRepository(this._bridge);

  void loadTextCache() {
    final count = _bridge.textGetCount();
    if (count < 0) requireBridgeCount(count, 'text_get_count');
    if (count == 0) {
      _textCache.clear();
      return;
    }

    final infos = calloc<TextInfo>(count);
    final copied = _bridge.textGetAll(infos, count);
    if (copied < 0) {
      calloc.free(infos);
      requireBridgeCount(copied, 'text_get_all');
    }
    final actual = copied > count ? count : copied;

    _textCache.clear();
    for (int i = 0; i < actual; i++) {
      final info = infos[i];
      _textCache.add(ChineseText.fromInfo(
        info.id,
        readCString(info.title, 256),
        readCString(info.author, 128),
        readCString(info.dynasty, 64),
        source: readCString(info.source, 64),
      ));
    }
    calloc.free(infos);
  }

  ChineseText? getTextDetail(int textId) {
    final detail = calloc<TextDetail>();
    final rc = _bridge.textGetDetail(textId, detail);
    if (rc != BridgeError.ok) {
      calloc.free(detail);
      if (rc == BridgeError.errText) return null;
      requireBridgeOk(rc, 'text_get_detail');
    }
    final d = detail.ref;
    final text = ChineseText.fromDetail(
      d.id,
      readCString(d.title, 256),
      readCString(d.author, 128),
      readCString(d.dynasty, 64),
      readCString(d.source, 64),
      readCString(d.background, 2048),
      readCString(d.content, 65536),
      d.charCount,
      [for (int i = 0; i < 10; i++) d.difficulties[i]],
    );
    calloc.free(detail);
    return text;
  }

  String getAnnotations(int textId) =>
      readUtf8(textId, _bridge.textGetAnnotations, 'text_get_annotations');

  String getTranslation(int textId) =>
      readUtf8(textId, _bridge.textGetTranslation, 'text_get_translation');

  /// 读取 C 侧写入定长缓冲区的 UTF-8 字段（[getAnnotations] / [getTranslation] 共用）。
  ///
  /// [readField] 返回 `BRIDGE_OK` 时按 NUL 截断解码缓冲区（字段为空串即 `''`，属成功）；
  /// 返回 `BRIDGE_ERR_TEXT` 表示该文本或字段行不存在，静默降级为空串且不记日志；
  /// 其余错误码抛 [FfiException]。输出缓冲区由本方法分配并释放，调用方不持有原生内存。
  static String readUtf8(
    int textId,
    int Function(int id, Pointer<Utf8> out, int maxLen) readField,
    String operation, {
    int capacity = _textFieldCapacity,
  }) {
    final out = calloc<Uint8>(capacity);
    try {
      final rc = readField(textId, out.cast<Utf8>(), capacity);
      if (rc != BridgeError.ok) {
        if (rc == BridgeError.errText) return '';
        requireBridgeOk(rc, operation);
      }
      return _decodeUtf8(out, capacity);
    } finally {
      calloc.free(out);
    }
  }

  /// 按 NUL 截断解码定长缓冲区；无效 UTF-8 字节以降级替换符处理，不抛错。
  static String _decodeUtf8(Pointer<Uint8> out, int capacity) {
    final bytes = <int>[];
    for (int i = 0; i < capacity; i++) {
      final b = out[i];
      if (b == 0) break;
      bytes.add(b);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  int get textCount => _textCache.length;
  List<ChineseText> get texts => List.unmodifiable(_textCache);
}
