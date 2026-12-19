import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/bridge/ffi_bindings.dart';
import 'package:chinese_classical_rec_sys/engine/app_logger.dart';

/// 去掉 debugPrint 的级别与调用点前缀，返回消息正文。
String _bodyOf(String line) =>
    line.replaceFirst(RegExp(r'^\[(?:DEBUG|INFO|WARN|ERROR)\] \[[^\]]+\] '), '');

void _logThroughHelper() {
  AppLogger().info('helper');
}

void main() {
  late DebugPrintCallback originalDebugPrint;
  late List<String> printed;

  /// 用一次性 sink 回放并清空缓冲，保证用例之间互不影响。
  void drainPending() {
    AppLogger().sinkOverride = (_, __) {};
    AppLogger().flushPending();
    AppLogger().sinkOverride = null;
  }

  setUp(() {
    // 生产环境由 main.dart 在引擎就绪后回放；测试默认桥为 null。
    NativeBridge.instance = null;
    originalDebugPrint = debugPrint;
    printed = <String>[];
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) printed.add(message);
    };
    drainPending();
  });

  tearDown(() {
    debugPrint = originalDebugPrint;
    AppLogger().sinkOverride = null;
    drainPending();
  });

  group('桥未就绪（A2）', () {
    test('走 debugPrint，同时进入内存缓冲', () {
      AppLogger().warn('FFI load failed');

      expect(printed, hasLength(1));
      expect(printed.single, startsWith('[WARN] [app_logger_test.dart:'));
      expect(printed.single, endsWith('] FFI load failed'));
      expect(AppLogger().pendingCount, 1);
    });

    test('级别映射为 DEBUG/INFO/WARN/ERROR', () {
      AppLogger().debug('d');
      AppLogger().info('i');
      AppLogger().warn('w');
      AppLogger().error('e');

      expect(printed, hasLength(4));
      expect(printed.map(_bodyOf).toList(), ['d', 'i', 'w', 'e']);
      expect(printed[0], startsWith('[DEBUG] [app_logger_test.dart:'));
      expect(printed[1], startsWith('[INFO] [app_logger_test.dart:'));
      expect(printed[2], startsWith('[WARN] [app_logger_test.dart:'));
      expect(printed[3], startsWith('[ERROR] [app_logger_test.dart:'));
    });

    test('通道未就绪时 flushPending 保留缓冲、不回放', () {
      AppLogger().info('a');
      AppLogger().debug('b');

      AppLogger().flushPending();

      expect(AppLogger().pendingCount, 2);
    });
  });

  group('桥就绪（A2 回放）', () {
    test('通道就绪时直接写入，不进缓冲也不 debugPrint', () {
      final delivered = <String>[];
      AppLogger().sinkOverride =
          (level, message) => delivered.add('$level:$message');

      AppLogger().info('hello');

      expect(delivered, hasLength(1));
      expect(delivered.single, startsWith('1:[app_logger_test.dart:'));
      expect(delivered.single, endsWith('] hello'));
      expect(AppLogger().pendingCount, 0);
      expect(printed, isEmpty);
    });

    test('回放保持入队顺序与调用点前缀并清空缓冲', () {
      AppLogger().error('e1');
      AppLogger().info('i2');
      final replayed = <String>[];
      AppLogger().sinkOverride =
          (level, message) => replayed.add('$level:$message');

      AppLogger().flushPending();

      expect(replayed, hasLength(2));
      expect(replayed[0], startsWith('3:[app_logger_test.dart:'));
      expect(replayed[0], endsWith('] e1'));
      expect(replayed[1], startsWith('1:[app_logger_test.dart:'));
      expect(replayed[1], endsWith('] i2'));
      expect(AppLogger().pendingCount, 0);
    });

    test('回放失败静默丢弃，不影响调用方', () {
      AppLogger().info('a');
      AppLogger().sinkOverride = (_, __) => throw StateError('replay boom');

      expect(AppLogger().flushPending, returnsNormally);
      expect(AppLogger().pendingCount, 0);
    });
  });

  group('异常隔离（A1）', () {
    test('底层写入抛错时异常不外抛、不污染缓冲', () {
      AppLogger().sinkOverride = (_, __) => throw StateError('boom');

      expect(() => AppLogger().error('x'), returnsNormally);
      expect(AppLogger().pendingCount, 0);
      expect(printed.single, startsWith('[ERROR] (日志写入失败'));
      expect(printed.single, endsWith('] x'));
    });
  });

  group('内存环形缓冲上限（A2）', () {
    test('超过 $kAppLoggerPendingCapacity 条时丢弃最旧，回放只含最近 $kAppLoggerPendingCapacity 条',
        () {
      const total = kAppLoggerPendingCapacity + 50;
      for (var i = 0; i < total; i++) {
        AppLogger().info('m$i');
      }
      expect(AppLogger().pendingCount, kAppLoggerPendingCapacity);

      final replayed = <(int, String)>[];
      AppLogger().sinkOverride =
          (level, message) => replayed.add((level, message));

      AppLogger().flushPending();

      expect(replayed.length, kAppLoggerPendingCapacity);
      expect(replayed.first.$2, startsWith('[app_logger_test.dart:'));
      expect(replayed.first.$2, endsWith('] m50'));
      expect(replayed.last.$2, startsWith('[app_logger_test.dart:'));
      expect(replayed.last.$2, endsWith('] m${total - 1}'));
      expect(replayed.every((entry) => entry.$1 == 1), isTrue);
      expect(AppLogger().pendingCount, 0);
    });
  });

  group('调用点标识（B7）', () {
    test('消息前缀为 [文件基名:行号]，取自 AppLogger 之外的首个调用帧', () {
      final delivered = <String>[];
      AppLogger().sinkOverride = (_, message) => delivered.add(message);

      AppLogger().info('caller');

      expect(delivered, hasLength(1));
      final match =
          RegExp(r'^\[([^:\]]+):(\d+)\] caller$').firstMatch(delivered.single);
      expect(match, isNotNull, reason: '前缀应为 [文件基名:行号]：${delivered.single}');
      expect(match!.group(1), 'app_logger_test.dart');
      expect(int.parse(match.group(2)!), greaterThan(0));
    });

    test('跨文件调用定位到实际调用方，不退化为 app_logger.dart', () {
      final delivered = <String>[];
      AppLogger().sinkOverride = (_, message) => delivered.add(message);

      _logThroughHelper();

      expect(delivered.single, startsWith('[app_logger_test.dart:'));
      expect(delivered.single, endsWith('] helper'));
      expect(delivered.single, isNot(contains('app_logger.dart:')));
    });

    test('正文先脱敏，调用点前缀不被改写', () {
      final delivered = <String>[];
      AppLogger().sinkOverride = (_, message) => delivered.add(message);

      AppLogger().error('打开 /home/alice/app/user.db 失败');

      expect(delivered.single, startsWith('[app_logger_test.dart:'));
      expect(delivered.single, contains('<appdata>/user.db'));
      expect(delivered.single, isNot(contains('/home/alice')));
    });

    test('解析不到调用帧时固定降级为 [unknown]', () {
      expect(kUnknownCallSiteTag, '[unknown]');
      expect(callSiteTagFromStack(StackTrace.empty), kUnknownCallSiteTag);
      expect(
        callSiteTagFromStack(StackTrace.fromString(
          '#0      AppLogger.info (package:chinese_classical_rec_sys/engine/app_logger.dart:158:5)\n'
          '#1      _rootRun (dart:async/zone.dart:1525:13)\n'
          '#2      <asynchronous suspension>\n',
        )),
        kUnknownCallSiteTag,
      );
      expect(
        callSiteTagFromStack(StackTrace.fromString('not a stack trace')),
        kUnknownCallSiteTag,
      );
    });

    test('按契约解析 package/file/Windows 路径与异步挂起行', () {
      expect(
        callSiteTagFromStack(StackTrace.fromString(
          '#0      AppLogger._log (package:chinese_classical_rec_sys/engine/app_logger.dart:83:5)\n'
          '#1      AppLogger.info (package:chinese_classical_rec_sys/engine/app_logger.dart:157:5)\n'
          '#2      main.<anonymous closure> (package:chinese_classical_rec_sys/state/coordinator.dart:128:9)\n',
        )),
        '[coordinator.dart:128]',
      );
      expect(
        callSiteTagFromStack(StackTrace.fromString(
          '#0      helper (file:///home/dev/app/test/engine/app_logger_test.dart:36:18)\n'
          '#1      _rootRunUnary (dart:async/zone.dart:1525:13)\n',
        )),
        '[app_logger_test.dart:36]',
      );
      expect(
        callSiteTagFromStack(StackTrace.fromString(
          '#0      main (file:///C:/Users/dev/app/lib/main.dart:12:3)\n',
        )),
        '[main.dart:12]',
      );
      expect(
        callSiteTagFromStack(StackTrace.fromString(
          '#0      AppLogger.info (package:chinese_classical_rec_sys/engine/app_logger.dart:157:5)\n'
          '#1      <asynchronous suspension>\n'
          '#2      run (package:chinese_classical_rec_sys/engine/update_checker.dart:140:7)\n',
        )),
        '[update_checker.dart:140]',
      );
      expect(
        callSiteTagFromStack(StackTrace.fromString(
          '#0      main (file:///home/dev/my app/lib/main.dart:9:1)\n',
        )),
        '[main.dart:9]',
      );
    });

    test('无列号栈帧可解析，org-dartlang-sdk 帧被跳过', () {
      expect(
        callSiteTagFromStack(StackTrace.fromString(
          '#0      run (file:///home/dev/app/lib/file.dart:12)\n',
        )),
        '[file.dart:12]',
      );
      expect(
        callSiteTagFromStack(StackTrace.fromString(
          '#0      _log (org-dartlang-sdk:///sdk/lib/core/errors.dart:42:5)\n'
          '#1      run (package:chinese_classical_rec_sys/engine/update_checker.dart:140:7)\n',
        )),
        '[update_checker.dart:140]',
      );
    });
  });
}
