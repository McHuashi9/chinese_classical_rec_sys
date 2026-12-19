import 'dart:convert';
import 'dart:ffi';
import 'package:ffi/ffi.dart';
import 'package:chinese_classical_rec_sys/bridge/ffi_bindings.dart';
import 'package:chinese_classical_rec_sys/bridge/c_types.dart';
import 'package:chinese_classical_rec_sys/models/text.dart';

import 'ffi_call.dart';

/// 注释 / 译文输出缓冲区上限，与 C 侧 `text_get_*` 的 `max_len` 约定一致。
const int _textFieldCapacity = 65536;

/// 内容库文章数据访问：维护文章摘要缓存，并按需读取详情、注释与译文。
///
/// 持有 [NativeBridge] 引用但不接管其生命周期；调用前引擎须已完成 `db_open`。
/// 除明确降级的情形（文章不存在返回 null、注释/译文不可读返回空串）外，桥返回负
/// 错误码统一抛 [FfiException]。缓存由本对象持有，[texts] 返回不可变快照。
class TextRepository {
  final NativeBridge _bridge;
  final List<ChineseText> _textCache = [];

  /// 绑定已打开的桥；不负责桥的释放。
  TextRepository(this._bridge);

  /// 重新加载全部文章摘要到缓存。
  ///
  /// 成功时整体替换旧缓存（重复调用覆盖而非追加），空库清空缓存；
  /// 加载失败抛 [FfiException]，旧缓存保持不变。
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

  /// 读取文章详情（正文、背景、真实字数与十维难度）。
  ///
  /// 文章不存在（`BRIDGE_ERR_TEXT`）返回 null；其它桥错误抛 [FfiException]。
  /// 返回对象只持有 Dart 拷贝，不引用原生缓冲区，调用方可长期持有。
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

  /// 读取文章原始注释串（`〔n〕内容` 序列，条目按换行分隔）。
  ///
  /// 文本行不存在或列查询失败（`BRIDGE_ERR_TEXT`）时静默降级为空串且不记日志；
  /// 列值为 NULL/空串时返回空串（`BRIDGE_OK`）。其它桥错误抛 [FfiException]。
  /// 输出上限 65536 字节，超长内容由 C 侧按 UTF-8 字符边界截断；非法 UTF-8 字节
  /// 以替换符解码，不抛错。
  String getAnnotations(int textId) =>
      readUtf8(textId, _bridge.textGetAnnotations, 'text_get_annotations');

  /// 读取文章原始译文串（按空行分段，不含零宽标记）；零宽标记由
  /// `TranslationBuilder.buildInterleaved` 在运行时注入。
  ///
  /// 文本行不存在或列查询失败（`BRIDGE_ERR_TEXT`）时静默降级为空串且不记日志；
  /// 其它错误与截断规则同 [getAnnotations]。
  String getTranslation(int textId) =>
      readUtf8(textId, _bridge.textGetTranslation, 'text_get_translation');

  /// 读取 C 侧写入定长缓冲区的 UTF-8 字段（[getAnnotations] / [getTranslation] 共用）。
  ///
  /// [readField] 返回 `BRIDGE_OK` 时按 NUL 截断解码缓冲区（字段为空串即 `''`，属成功）；
  /// 返回 `BRIDGE_ERR_TEXT` 表示文本行不存在或列查询失败，静默降级为空串且不记日志；
  /// 其余错误码抛 [FfiException]。输出缓冲区由本方法分配并释放，调用方不持有原生内存。
  /// [capacity] 为输出缓冲区字节数（默认 65536）；[readField] 须写入不超过该值的
  /// NUL 结尾 UTF-8，未写 NUL 时解码到容量边界；非法 UTF-8 字节以降级替换符处理。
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

  /// 当前缓存中的文章数；[loadTextCache] 前为 0。
  int get textCount => _textCache.length;

  /// 当前缓存的不可变快照；重新加载后旧快照不更新。
  List<ChineseText> get texts => List.unmodifiable(_textCache);
}
