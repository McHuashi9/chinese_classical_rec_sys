import 'dart:collection';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import '../bridge/ffi_bindings.dart';
import 'log_redaction.dart';

/// 底层日志写入通道：level 取值 0=DEBUG / 1=INFO / 2=WARN / 3=ERROR。
typedef AppLogSink = void Function(int level, String message);

/// 桥未就绪期内存环形缓冲的容量上限。
const int kAppLoggerPendingCapacity = 200;

/// 调用点无法从栈帧解析时的固定前缀（空栈、裁剪栈或未知格式都落到这里）。
const String kUnknownCallSiteTag = '[unknown]';

/// 从 [stack] 提取调用点标识，格式为 `[<源文件基名>:<行号>]`。
///
/// 取第一个不在 `app_logger.dart` 内部、且带 `路径:行号` 位置的栈帧；路径只保留
/// 最后一段基名，不暴露绝对路径。`dart:` / `org-dartlang-sdk:` 帧与异步挂起标记
/// 会被跳过。栈为空、格式无法识别或只剩内部帧时返回 [kUnknownCallSiteTag]，
/// 不抛异常。
@visibleForTesting
String callSiteTagFromStack(StackTrace stack) {
  for (final rawLine in stack.toString().split('\n')) {
    final line = rawLine.trim();
    if (!line.startsWith('#')) continue;
    final open = line.lastIndexOf('(');
    final close = line.lastIndexOf(')');
    if (open < 0 || close <= open) continue;
    final location = line.substring(open + 1, close).trim();
    final match = _frameLocationWithColumn.firstMatch(location) ??
        _frameLocation.firstMatch(location);
    if (match == null) continue;
    final path = match.group(1)!;
    final fileName = _baseName(path);
    if (fileName == 'app_logger.dart') continue;
    if (path.startsWith('dart:') || path.startsWith('org-dartlang-sdk:')) {
      continue;
    }
    return '[$fileName:${match.group(2)}]';
  }
  return kUnknownCallSiteTag;
}

/// 栈帧位置：`<path>:<line>:<column>` 或 `<path>:<line>`。
/// 拆成两条正则，避免贪婪路径吞掉行号列号（路径本身可能含 `:`，如 `file:///C:`）。
final RegExp _frameLocationWithColumn = RegExp(r'^(.+):(\d+):(\d+)$');
final RegExp _frameLocation = RegExp(r'^(.+):(\d+)$');

String _baseName(String path) {
  final slash = path.lastIndexOf('/');
  final backslash = path.lastIndexOf('\\');
  final cut = slash > backslash ? slash : backslash;
  return cut >= 0 ? path.substring(cut + 1) : path;
}

/// 应用日志入口（硬单例）。
///
/// 转发链路：`AppLogger` --FFI `log_write`--> `bridge_log.cpp` --> spdlog。
/// 每条消息在脱敏后的正文前加调用点前缀 `[<文件基名>:<行号>]`（解析失败为
/// `[unknown]`，契约见 [callSiteTagFromStack]），避免 Dart 日志在 C++ 侧全部
/// 定位到 `bridge_log.cpp`。
/// 桥未就绪期（如核心库加载失败）的日志先落内存环形缓冲，
/// 待桥与 C++ 文件 sink 就绪后由 [flushPending] 一次性回放（保留原前缀）。
class AppLogger {
  static AppLogger? _instance;
  AppLogger._();
  factory AppLogger() => _instance ??= AppLogger._();

  /// 桥未就绪期的日志缓冲，上限 [kAppLoggerPendingCapacity] 条（环形，超限丢最旧）。
  final ListQueue<(int, String)> _pending = ListQueue<(int, String)>();

  /// 测试注入的写入通道；非 null 时视为“桥已就绪”并绕过 FFI。
  @visibleForTesting
  AppLogSink? sinkOverride;

  NativeBridge? get _bridge => NativeBridge.instance;

  bool get _channelReady => sinkOverride != null || _bridge != null;

  /// 当前缓冲条数（A2 测试用）。
  @visibleForTesting
  int get pendingCount => _pending.length;

  void _log(int level, String message) {
    // A1：日志自身任何失败都不得外抛（会打断业务调用），
    // 且 `toNativeUtf8` 分配的内存必须释放（见 [_tryDeliver] 的 finally）。
    final safeMessage = _withCallSite(redactLogText(message));
    try {
      if (_tryDeliver(level, safeMessage)) return;
      _enqueue(level, safeMessage);
      debugPrint('[${_levelTag(level)}] $safeMessage');
    } catch (e) {
      debugPrint('[${_levelTag(level)}] (日志写入失败: $e) $safeMessage');
    }
  }

  /// 在脱敏后的正文前加调用点前缀；栈解析异常时退回固定前缀。
  static String _withCallSite(String safeMessage) {
    try {
      return '${callSiteTagFromStack(StackTrace.current)} $safeMessage';
    } catch (_) {
      return '$kUnknownCallSiteTag $safeMessage';
    }
  }

  /// 尝试立即写入底层通道。
  ///
  /// 返回 false 表示桥未就绪（调用方转入缓冲）；写入本身抛错则由 `_log` 兜底。
  bool _tryDeliver(int level, String message) {
    final sink = sinkOverride;
    if (sink != null) {
      sink(level, message);
      return true;
    }
    final bridge = _bridge;
    if (bridge == null) return false;

    final ptr = message.toNativeUtf8();
    try {
      bridge.logWrite(level, ptr);
    } finally {
      // A1：无论 logWrite 是否抛错都释放 native 内存。
      calloc.free(ptr);
    }
    return true;
  }

  /// 入环形缓冲；满 [kAppLoggerPendingCapacity] 时丢弃最旧一条。
  void _enqueue(int level, String message) {
    if (_pending.length >= kAppLoggerPendingCapacity) {
      _pending.removeFirst();
    }
    _pending.addLast((level, message));
  }

  /// 回放桥未就绪期缓冲的日志（A2）。
  ///
  /// 调用时机（写在 [main.dart] `_initApp`）：`coord.init` 返回之后——此刻
  /// `db_open` 已执行过 C++ 侧 `Logger::init`，旋转文件 sink 才真正可用；
  /// 若在 `NativeBridge.fromLib` 之后、`db_open` 之前回放，日志只会进
  /// spdlog 的默认 stdout sink，Windows release 仍会丢。
  ///
  /// 桥仍未就绪时保留缓冲等待下一次调用；单条回放失败静默丢弃，绝不影响调用方。
  void flushPending() {
    if (_pending.isEmpty || !_channelReady) return;
    final entries = List<(int, String)>.of(_pending);
    _pending.clear();
    for (final (level, message) in entries) {
      try {
        _tryDeliver(level, message);
      } catch (_) {
        // A2：回放失败静默——日志不是关键路径。
      }
    }
  }

  void debug(String msg) => _log(0, msg);
  void info(String msg) => _log(1, msg);
  void warn(String msg) => _log(2, msg);
  void error(String msg) => _log(3, msg);

  static String _levelTag(int level) {
    switch (level) {
      case 0:
        return 'DEBUG';
      case 1:
        return 'INFO';
      case 2:
        return 'WARN';
      case 3:
        return 'ERROR';
      default:
        return 'INFO';
    }
  }
}
