import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chinese_classical_rec_sys/state/navigation_controller.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/state/reading_controller.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';
import 'package:chinese_classical_rec_sys/state/coordinator.dart';
import 'package:chinese_classical_rec_sys/engine/app_logger.dart';
import 'package:chinese_classical_rec_sys/engine/read_tracker.dart';
import 'package:chinese_classical_rec_sys/engine/algorithm_constants.dart';
import 'package:chinese_classical_rec_sys/engine/remote_db_sync.dart';
import 'package:chinese_classical_rec_sys/engine/text_repository.dart';
import 'package:chinese_classical_rec_sys/models/text.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/bridge/c_types.dart';
import 'package:chinese_classical_rec_sys/engine/ffi_call.dart';
import 'package:chinese_classical_rec_sys/widgets/reading_paginator.dart';

import '../helpers/quiz_test_support.dart';

/// 阅读写库可控的 tracker：[readOk] 为 false 时 applyRead 抛 FFI 失败。
class _ReadEffectTracker extends FakeQuizTracker {
  bool readOk = false;

  @override
  User applyRead(User user, int textId, double readTime) {
    if (!readOk) {
      throw const FfiException(
          operation: 'tracker_apply_read', code: BridgeError.errGeneric);
    }
    return User.allocate(calloc);
  }
}

/// 仅实现列表与详情读取的文本仓库：记录详情请求次数以验证初始化篇缓存。
class _FakeTextRepository implements TextRepository {
  _FakeTextRepository(
    this.summaries, {
    this.details = const {},
    this.detailErrors = const {},
  });

  final List<ChineseText> summaries;
  final Map<int, ChineseText> details;
  final Map<int, FfiException> detailErrors;
  final List<int> detailRequests = [];

  @override
  void loadTextCache() {}

  @override
  ChineseText? getTextDetail(int textId) {
    detailRequests.add(textId);
    final error = detailErrors[textId];
    if (error != null) throw error;
    return details[textId];
  }

  @override
  String getAnnotations(int textId) => '';

  @override
  String getTranslation(int textId) => '';

  @override
  int get textCount => summaries.length;

  @override
  List<ChineseText> get texts => summaries;
}

/// 远程同步器替身：记录调用顺序并控制下载结果，不触网、不写库。
class _FakeRemoteDbSync extends RemoteDbSync {
  _FakeRemoteDbSync(super.prefs, super.dbDirPath);

  String? downloadResult;
  final List<String> calls = <String>[];
  final List<String> committedVersions = <String>[];
  int markSyncedCalls = 0;
  int markCheckedCalls = 0;

  @override
  Future<String?> trySyncFromRelease({
    required String remoteVersion,
    required String downloadUrl,
  }) async {
    calls.add('trySyncFromRelease:$remoteVersion:$downloadUrl');
    return downloadResult;
  }

  @override
  Future<void> commitVersion(String version) async {
    calls.add('commitVersion:$version');
    committedVersions.add(version);
  }

  @override
  Future<void> markSynced() async {
    calls.add('markSynced');
    markSyncedCalls++;
  }

  @override
  Future<void> markChecked() async {
    calls.add('markChecked');
    markCheckedCalls++;
  }
}

/// 构造真实视图侧分页器：分页算法经状态层测试验证，状态层本身不依赖排版度量。
ReadingPaginator _readingPaginator({
  double width = 400,
  double height = 600,
  ScreenSize screenSize = ScreenSize.medium,
  double fontScale = 1.0,
  bool isDark = false,
  Color accentColor = AppTheme.vermilion,
}) =>
    buildReadingPaginator(
      pageWidth: width,
      pageHeight: height,
      screenSize: screenSize,
      fontScale: fontScale,
      isDark: isDark,
      accentColor: accentColor,
    );

void main() {
  group('NavigationController', () {
    late NavigationController nav;

    setUp(() => nav = NavigationController());
    tearDown(() => nav.dispose());

    test('pageIndex starts at 0', () => expect(nav.pageIndex, 0));
    test('switchPage changes index', () {
      nav.switchPage(1);
      expect(nav.pageIndex, 1);
      expect(nav.previousPageIndex, 0);
    });
    test('switchPage is no-op for same index', () {
      nav.switchPage(0);
      expect(nav.pageIndex, 0);
      expect(nav.previousPageIndex, 0);
    });
  });

  group('SettingsController', () {
    late SettingsController ctrl;

    setUp(() => ctrl = SettingsController());
    tearDown(() => ctrl.dispose());

    test('初始默认值', () {
      expect(ctrl.darkMode, false, reason: '深色模式默认关闭');
      expect(ctrl.showTranslation, false, reason: '默认不显示译文');
      expect(ctrl.fontScale, 1.0, reason: '字号默认 1.0');
      expect(ctrl.logLevel, 'INFO', reason: '日志级别默认 INFO');
      expect(ctrl.error, null, reason: '初始无错误');
      expect(ctrl.updateCheckError, null, reason: '初始无更新检查错误');
      expect(SettingsController.fontScaleSteps, isNotEmpty, reason: '字号档位列表非空');
      expect(ctrl.accentColorValue, AppTheme.vermilion.toARGB32(),
          reason: '强调色默认朱红');
    });
    test('setDarkMode toggles', () {
      ctrl.setDarkMode(true);
      expect(ctrl.darkMode, true);
    });
    test('setShowTranslation toggles', () {
      ctrl.setShowTranslation(true);
      expect(ctrl.showTranslation, true);
      ctrl.setShowTranslation(false);
      expect(ctrl.showTranslation, false);
    });
    test('setLogLevel updates', () {
      ctrl.setLogLevel('DEBUG');
      expect(ctrl.logLevel, 'DEBUG');
    });
    test('clearError resets', () {
      ctrl.setError('test');
      expect(ctrl.error, 'test');
      ctrl.clearError();
      expect(ctrl.error, null);
    });
    test('setAccentColor updates and notifies', () {
      var notified = 0;
      ctrl.addListener(() => notified++);
      ctrl.setAccentColor(0xFF3A6B8C);
      expect(ctrl.accentColorValue, 0xFF3A6B8C);
      expect(notified, 1);
    });
    test('accentColor persists through prefs and init', () async {
      SharedPreferences.setMockInitialValues({'accentColor': 0xFF4A7B6B});
      final prefs = await SharedPreferences.getInstance();
      await ctrl.init(prefs, null);
      expect(ctrl.accentColorValue, 0xFF4A7B6B);

      ctrl.setAccentColor(0xFF8B5E3C);
      expect((await SharedPreferences.getInstance()).getInt('accentColor'),
          0xFF8B5E3C);
    });
    test('init without saved accentColor falls back to vermilion', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await ctrl.init(prefs, null);
      expect(ctrl.accentColorValue, AppTheme.vermilion.toARGB32());
    });
  });

  group('ReadingController', () {
    late ReadTracker tracker;
    late ReadingController ctrl;

    setUp(() {
      tracker = ReadTracker();
      ctrl = ReadingController(tracker);
    });
    tearDown(() {
      ctrl.stopTimer();
      ctrl.dispose();
    });

    test('初始状态', () {
      expect(ctrl.isReading, false, reason: '初始未在阅读');
      expect(ctrl.readingText, null, reason: '初始无阅读文本');
      expect(ctrl.elapsedSeconds, 0, reason: '计时从 0 开始');
      expect(ctrl.formattedReadingTime, '00:00', reason: '计时格式化从 00:00 开始');
      expect(ctrl.currentPageNumberLabel, '', reason: '无分页时页码标签为空');
      expect(ctrl.isTextRead(1), false, reason: '未知篇目不算已读');
      expect(ctrl.hasUnrecordedReading, false, reason: '初始无未记录阅读');
      expect(ctrl.showTranslation, false, reason: '默认不显示译文');
    });
    test('setShowTranslation toggles', () {
      ctrl.setShowTranslation(true);
      expect(ctrl.showTranslation, true);
      ctrl.setShowTranslation(false);
      expect(ctrl.showTranslation, false);
    });
    test('空闲态计时/丢弃调用不抛错', () {
      expect(ctrl.stopTimer, returnsNormally, reason: '未开始阅读时 stopTimer 不应抛错');
      expect(ctrl.discardReading, returnsNormally,
          reason: '未开始阅读时 discardReading 不应抛错');
      expect(ctrl.startTimer, returnsNormally, reason: '空闲态 startTimer 不应抛错');
      expect(ctrl.pauseTimer, returnsNormally, reason: '空闲态 pauseTimer 不应抛错');
      expect(ctrl.resumeTimer, returnsNormally, reason: '空闲态 resumeTimer 不应抛错');
      expect(ctrl.stopTimer, returnsNormally, reason: '结束计时不应抛错');
    });

    void withCleanup(VoidCallback fn) {
      try {
        fn();
      } finally {
        ctrl.stopTimer();
      }
    }

    testWidgets('paginate 空内容返回空页', (tester) async {
      withCleanup(() {
        const text = ChineseText(
          id: 1,
          title: 't',
          author: 'a',
          dynasty: '唐',
        );
        ctrl.loadText(text);
        ctrl.paginate(_readingPaginator());
        expect(ctrl.pages, isEmpty);
        expect(ctrl.totalPages, 0);
      });
    });

    testWidgets('paginate 短内容一页显示', (tester) async {
      withCleanup(() {
        const text = ChineseText(
          id: 1,
          title: 't',
          author: 'a',
          dynasty: '唐',
          content: 'Hello World',
        );
        ctrl.loadText(text);
        ctrl.paginate(_readingPaginator());
        expect(ctrl.pages.length, 1);
        expect(ctrl.currentPage, 0);
        expect(ctrl.totalPages, 1);
      });
    });

    testWidgets('paginate 长内容分多页', (tester) async {
      withCleanup(() {
        final longContent = 'Hello world, this is a test paragraph that should '
                'wrap across multiple lines when laid out at a reasonable page width. '
                'We repeat this several times to ensure enough content for multi-page '
                'pagination behavior in the reading controller. ' *
            30;
        final text = ChineseText(
          id: 2,
          title: 'long',
          author: 'a',
          dynasty: '唐',
          content: longContent,
        );
        ctrl.loadText(text);
        ctrl.paginate(_readingPaginator(width: 200, height: 100));
        expect(ctrl.pages.length, greaterThan(1));
        expect(ctrl.totalPages, greaterThan(1));
      });
    });

    testWidgets('paginate 后翻页/回翻', (tester) async {
      withCleanup(() {
        final longContent =
            'Page test content for navigation verification. ' * 50;
        final text = ChineseText(
          id: 3,
          title: 'nav',
          author: 'a',
          dynasty: '唐',
          content: longContent,
        );
        ctrl.loadText(text);
        ctrl.paginate(_readingPaginator(width: 200, height: 100));
        expect(ctrl.currentPage, 0);

        ctrl.nextPage();
        expect(ctrl.currentPage, 1);

        ctrl.nextPage();
        expect(ctrl.currentPage, 2);

        ctrl.prevPage();
        expect(ctrl.currentPage, 1);

        ctrl.prevPage();
        expect(ctrl.currentPage, 0);
      });
    });

    testWidgets('paginate 末尾不越界', (tester) async {
      withCleanup(() {
        final longContent = 'Boundary test. ' * 30;
        final text = ChineseText(
          id: 4,
          title: 'bnd',
          author: 'a',
          dynasty: '唐',
          content: longContent,
        );
        ctrl.loadText(text);
        ctrl.paginate(_readingPaginator(width: 200, height: 100));
        final last = ctrl.totalPages - 1;
        for (int i = 0; i < last + 5; i++) {
          ctrl.nextPage();
        }
        expect(ctrl.currentPage, last);

        for (int i = 0; i < last + 5; i++) {
          ctrl.prevPage();
        }
        expect(ctrl.currentPage, 0);
      });
    });

    testWidgets('loadText 无译文时 showTranslation 开关不影响分页内容', (tester) async {
      withCleanup(() {
        const text = ChineseText(
          id: 5,
          title: 'no-trans',
          author: 'a',
          dynasty: '唐',
          content: '原文内容\n\n第二段',
        );
        ctrl.loadText(text);
        ctrl.setShowTranslation(true);
        expect(ctrl.showTranslation, true);
      });
    });

    testWidgets('loadText 带译文默认不显示，开关后分页源切换为交错文本', (tester) async {
      withCleanup(() {
        const text = ChineseText(
          id: 6,
          title: 'trans',
          author: 'a',
          dynasty: '唐',
          content: '原文一\n\n原文二',
        );
        ctrl.loadText(
          text,
          translation: '译文一\n\n译文二',
          showTranslation: false,
        );
        expect(ctrl.showTranslation, false);
        ctrl.paginate(_readingPaginator());
        expect(ctrl.pages.join('\n'), isNot(contains('\u200B')));

        ctrl.setShowTranslation(true);
        ctrl.paginate(_readingPaginator());
        final joined = ctrl.pages.join('\n');
        expect(joined, contains('\u200B译文一\u200B'));
        expect(joined, contains('原文一'));
      });
    });

    testWidgets('译文交错分页完整性：多页下所有段不丢、首尾段保持', (tester) async {
      withCleanup(() {
        const text = ChineseText(
          id: 7,
          title: 'interleaved',
          author: 'a',
          dynasty: '唐',
          content: '原文一\n\n原文二\n\n原文三\n\n原文四',
        );
        ctrl.loadText(
          text,
          translation: '译文一\n\n译文二\n\n译文三\n\n译文四',
          showTranslation: true,
        );
        // 小页高强制分多页（2 行/页）
        ctrl.paginate(_readingPaginator(width: 400, height: 60));
        expect(ctrl.pages.length, greaterThan(1));

        final joined = ctrl.pages.join('\n');
        // 全部原文段与译文段都出现在分页结果中
        for (final seg in ['原文一', '原文二', '原文三', '原文四']) {
          expect(joined, contains(seg));
        }
        for (final seg in ['译文一', '译文二', '译文三', '译文四']) {
          expect(joined, contains('\u200B$seg\u200B'));
        }
        // 顺序保持：首段在首页首行，末段在末页尾部
        expect(ctrl.pages.first.trimRight(), startsWith('原文一'));
        expect(ctrl.pages.last.trimRight(), endsWith('\u200B译文四\u200B'));
      });
    });

    testWidgets('paginate 把页源文本与注释交给视图分页器并保存结果', (tester) async {
      withCleanup(() {
        const text = ChineseText(
          id: 8,
          title: 'inject',
          author: 'a',
          dynasty: '唐',
          content: '原文内容',
        );
        ctrl.loadText(text, annotations: const {1: '注'});
        String? receivedContent;
        Map<int, String>? receivedAnnotations;
        ctrl.paginate((content, annotations) {
          receivedContent = content;
          receivedAnnotations = annotations;
          return const ReadingPagination(
            pages: ['第一页', '第二页'],
            pageStartsInTranslation: [false, true],
          );
        });
        expect(receivedContent, '原文内容');
        expect(receivedAnnotations, {1: '注'});
        expect(ctrl.pages, ['第一页', '第二页']);
        expect(ctrl.pageStartsInTranslation, [false, true]);

        ctrl.nextPage();
        expect(ctrl.currentPage, 1);
        // 重分页后页数变少，当前页收敛到新末页。
        ctrl.paginate((_, __) => const ReadingPagination(
              pages: ['仅一页'],
              pageStartsInTranslation: [true],
            ));
        expect(ctrl.currentPage, 0);
        expect(ctrl.pages, ['仅一页']);
        expect(ctrl.pageStartsInTranslation, [true]);
      });
    });

    testWidgets('译文模式下 paginate 把交错文本交给分页器', (tester) async {
      withCleanup(() {
        const text = ChineseText(
          id: 9,
          title: 'trans',
          author: 'a',
          dynasty: '唐',
          content: '原文一\n\n原文二',
        );
        ctrl.loadText(
          text,
          translation: '译文一\n\n译文二',
          showTranslation: true,
        );
        String? received;
        ctrl.paginate((content, _) {
          received = content;
          return const ReadingPagination(pages: ['页']);
        });
        expect(received, contains('\u200B译文一\u200B'));
      });
    });

    testWidgets('paginate 单页兜底不覆盖上次页首译文状态', (tester) async {
      withCleanup(() {
        const text = ChineseText(
          id: 10,
          title: 'fallback',
          author: 'a',
          dynasty: '唐',
          content: '原文',
        );
        ctrl.loadText(text);
        ctrl.paginate((_, __) => const ReadingPagination(
              pages: ['页一', '页二'],
              pageStartsInTranslation: [false, true],
            ));
        expect(ctrl.pageStartsInTranslation, [false, true]);
        ctrl.paginate((_, __) => const ReadingPagination(pages: ['整页']));
        expect(ctrl.pages, ['整页']);
        expect(ctrl.pageStartsInTranslation, [false, true],
            reason: '单页兜底未重新切页，沿用旧页首状态');
      });
    });

    testWidgets('paginate 返回空页：当前页归零并清空页首译文状态', (tester) async {
      withCleanup(() {
        const text = ChineseText(
          id: 11,
          title: 'empty-pages',
          author: 'a',
          dynasty: '唐',
          content: '原文',
        );
        ctrl.loadText(text);
        ctrl.paginate((_, __) => const ReadingPagination(
              pages: ['页一', '页二'],
              pageStartsInTranslation: [false, true],
            ));
        ctrl.nextPage();
        expect(ctrl.currentPage, 1);

        ctrl.paginate((_, __) => const ReadingPagination(pages: []));
        expect(ctrl.pages, isEmpty);
        expect(ctrl.totalPages, 0);
        expect(ctrl.currentPage, 0, reason: '空页归零，不触发 clamp 越界');
        expect(ctrl.pageStartsInTranslation, isEmpty,
            reason: '空页不沿用旧页首译文状态');

        // 即使分页器带回了页首状态，空页也一律清空。
        ctrl.paginate((_, __) => const ReadingPagination(
              pages: [],
              pageStartsInTranslation: [false],
            ));
        expect(ctrl.pageStartsInTranslation, isEmpty);
      });
    });
  });

  group('AppCoordinator.getInitTexts 初始化篇详情', () {
    late NavigationController navCtrl;
    late SettingsController settingsCtrl;
    late ReadTracker readTracker;
    late ReadingController readingCtrl;
    late UserController userCtrl;
    late _FakeTextRepository repo;

    setUp(() {
      navCtrl = NavigationController();
      settingsCtrl = SettingsController();
      readTracker = ReadTracker();
      readingCtrl = ReadingController(readTracker);
      userCtrl = UserController();
    });

    AppCoordinator buildCoord() {
      final coord = AppCoordinator(
        navCtrl: navCtrl,
        settingsCtrl: settingsCtrl,
        readingCtrl: readingCtrl,
        userCtrl: userCtrl,
        readTracker: readTracker,
        textRepo: repo,
      );
      coord.initialized.value = true;
      addTearDown(coord.dispose);
      return coord;
    }

    const summaryYan = ChineseText(
      id: 41,
      title: '严先生祠堂记',
      author: '范仲淹',
      dynasty: '宋',
    );
    const summaryZhou = ChineseText(
      id: 166,
      title: '周郑交质',
      author: '左丘明',
      dynasty: '先秦',
    );

    test('按标题筛出两篇并按 id 补详情（真实 charCount）', () {
      repo = _FakeTextRepository(
        const [
          summaryYan,
          ChineseText(
              id: 999, title: '岳阳楼记', author: '范仲淹', dynasty: '宋'),
          summaryZhou,
        ],
        details: const {
          41: ChineseText(
            id: 41,
            title: '严先生祠堂记',
            author: '范仲淹',
            dynasty: '宋',
            content: '正文41',
            charCount: 1520,
          ),
          166: ChineseText(
            id: 166,
            title: '周郑交质',
            author: '左丘明',
            dynasty: '先秦',
            content: '正文166',
            charCount: 200,
          ),
        },
      );
      final coord = buildCoord();

      final texts = coord.getInitTexts();
      expect(texts.map((t) => t.id), [41, 166]);
      expect(texts[0].content, '正文41');
      expect(texts[0].charCount, 1520);
      expect(texts[1].charCount, 200);
      expect(minReadTimeSeconds(texts[0].charCount), 608.0,
          reason: '清单阈值按真实字数计算（1520 / 150 * 60 = 608s），不落到 30s 兜底');
      expect(repo.detailRequests, [41, 166]);
    });

    test('重复调用复用详情缓存，不重复走 FFI', () {
      repo = _FakeTextRepository(
        const [summaryYan, summaryZhou],
        details: const {
          41: ChineseText(
            id: 41,
            title: '严先生祠堂记',
            author: '范仲淹',
            dynasty: '宋',
            content: '正文41',
            charCount: 1520,
          ),
          166: ChineseText(
            id: 166,
            title: '周郑交质',
            author: '左丘明',
            dynasty: '先秦',
            content: '正文166',
            charCount: 200,
          ),
        },
      );
      final coord = buildCoord();

      final first = coord.getInitTexts();
      final second = coord.getInitTexts();
      expect(repo.detailRequests, [41, 166], reason: '每个 id 只取一次详情');
      expect(identical(first[0], second[0]), isTrue);
      expect(second[0].charCount, 1520);
    });

    test('详情缺失时回退摘要并缓存，后续调用不重复请求', () {
      repo = _FakeTextRepository(const [summaryYan]);
      final coord = buildCoord();

      final first = coord.getInitTexts();
      expect(first.single.title, '严先生祠堂记');
      expect(first.single.charCount, 0);
      final second = coord.getInitTexts();
      expect(second.single.charCount, 0);
      expect(repo.detailRequests, [41],
          reason: '回退摘要同样缓存，避免每次 build 反复取详情');
    });

    test('详情抛 FfiException 时回退摘要并缓存，不向调用方抛出', () {
      final logs = <String>[];
      AppLogger().sinkOverride = (level, message) => logs.add('$level:$message');
      addTearDown(() => AppLogger().sinkOverride = null);
      repo = _FakeTextRepository(
        const [summaryYan],
        detailErrors: const {
          41: FfiException(
              operation: 'text_get_detail', code: BridgeError.errGeneric),
        },
      );
      final coord = buildCoord();

      final first = coord.getInitTexts();
      expect(first.single.title, '严先生祠堂记');
      expect(first.single.charCount, 0, reason: '回退摘要按 30s 兜底阈值');
      expect(logs.join('\n'), contains('text_id=41'));
      expect(logs.join('\n'), contains('BRIDGE_ERR_GENERIC'));
      expect(logs.join('\n'), isNot(contains('正文')));

      final second = coord.getInitTexts();
      expect(second.single.charCount, 0);
      expect(repo.detailRequests, [41],
          reason: '回退结果同样缓存，后续调用不再请求详情');
      expect(logs, hasLength(1), reason: '回退结果缓存后不再重复记日志');
    });

    test('未初始化时返回空列表，不请求详情', () {
      repo = _FakeTextRepository(const [summaryYan]);
      final coord = AppCoordinator(
        navCtrl: navCtrl,
        settingsCtrl: settingsCtrl,
        readingCtrl: readingCtrl,
        userCtrl: userCtrl,
        readTracker: readTracker,
        textRepo: repo,
      );
      addTearDown(coord.dispose);

    expect(coord.getInitTexts(), isEmpty);
    expect(repo.detailRequests, isEmpty);
    });
  });

  group('AppCoordinator 内容数据版本', () {
    late NavigationController navCtrl;
    late SettingsController settingsCtrl;
    late ReadTracker readTracker;
    late ReadingController readingCtrl;
    late UserController userCtrl;
    late AppCoordinator coord;

    setUp(() {
      navCtrl = NavigationController();
      settingsCtrl = SettingsController();
      readTracker = ReadTracker();
      readingCtrl = ReadingController(readTracker);
      userCtrl = UserController();
      coord = AppCoordinator(
        navCtrl: navCtrl,
        settingsCtrl: settingsCtrl,
        readingCtrl: readingCtrl,
        userCtrl: userCtrl,
        readTracker: readTracker,
      );
    });

    tearDown(() => coord.dispose());

    test('默认 unknown；setContentDataVersion 更新值并通知监听者', () {
      expect(coord.contentDataVersion, 'unknown');
      expect(coord.contentDataVersionListenable.value, 'unknown');
      final seen = <String>[];
      coord.contentDataVersionListenable
          .addListener(() => seen.add(coord.contentDataVersionListenable.value));

      coord.setContentDataVersion('202612200247-608ddd3');
      expect(coord.contentDataVersion, '202612200247-608ddd3');
      expect(coord.contentDataVersionListenable.value, '202612200247-608ddd3');
      expect(seen, ['202612200247-608ddd3']);

      // 同值重复设置不触发通知。
      coord.setContentDataVersion('202612200247-608ddd3');
      expect(seen, hasLength(1));
    });
  });

  group('UserController', () {
    late UserController ctrl;

    setUp(() {
      ctrl = UserController();
    });
    tearDown(() => ctrl.dispose());

    test('初始状态与无 tracker 调用安全', () {
      expect(ctrl.user, null, reason: '新建控制器无当前用户');
      expect(ctrl.averageAbility, 0.3, reason: '无用户时能力均值兜底 0.3');
      expect(() => ctrl.applyReadEffect(1, 60), returnsNormally,
          reason: '无 tracker 时调用不应抛错');
      expect(ctrl.applyReadEffect(1, 60), false,
          reason: '无 tracker 时安全返回 false，不产生半成功');
    });
    test('setUser updates user（真实 User 对象，旧用户被释放）', () {
      final u1 = User.allocate(calloc);
      final u2 = User.allocate(calloc);
      ctrl.setUser(u1);
      expect(identical(ctrl.user, u1), isTrue);
      ctrl.setUser(u2);
      expect(identical(ctrl.user, u2), isTrue);
    });
  });

  group('AppCoordinator 阅读结算收尾', () {
    late NavigationController navCtrl;
    late SettingsController settingsCtrl;
    late ReadTracker readTracker;
    late ReadingController readingCtrl;
    late UserController userCtrl;
    late AppCoordinator coord;

    setUp(() {
      navCtrl = NavigationController();
      settingsCtrl = SettingsController();
      readTracker = ReadTracker();
      readingCtrl = ReadingController(readTracker);
      userCtrl = UserController();
      coord = AppCoordinator(
        navCtrl: navCtrl,
        settingsCtrl: settingsCtrl,
        readingCtrl: readingCtrl,
        userCtrl: userCtrl,
        readTracker: readTracker,
      );
      readingCtrl.loadText(
        const ChineseText(
          id: 1,
          title: '岳阳楼记',
          author: '范仲淹',
          dynasty: '宋',
          content: '庆历四年春',
          charCount: 20,
        ),
      );
    });

    tearDown(() {
      readingCtrl.stopTimer();
      readingCtrl.dispose();
      userCtrl.dispose();
    });

    test('discard=false 保留阅读状态并恢复计时', () {
      coord.settleReadingAfterDiscardChoice(discard: false);
      expect(readingCtrl.isReading, isTrue);
      expect(readingCtrl.hasUnrecordedReading, isTrue);
    });

    test('discard=true 结算并丢弃阅读状态', () {
      coord.settleReadingAfterDiscardChoice(discard: true);
      expect(readingCtrl.isReading, isFalse);
      expect(readingCtrl.hasUnrecordedReading, isFalse);
    });

    testWidgets('写库失败不置已读（按写入返回码标记）', (tester) async {
      final tracker = _ReadEffectTracker();
      userCtrl.initTracker(tracker);
      userCtrl.setUser(User.allocate(calloc));
      // setUp 里 loadText 启动的计时器在 fake async 区之外，先重启到用例内再推进时钟
      readingCtrl.pauseTimer();
      readingCtrl.startTimer();
      await tester.pump(const Duration(seconds: 9));
      readingCtrl.pauseTimer();
      expect(readingCtrl.elapsedSeconds, greaterThanOrEqualTo(8),
          reason: '前置：应已超过本篇最低阅读时间（charCount=20 → 8s）');

      tracker.readOk = false;
      coord.applyReadingEffect();
      expect(readTracker.isTextRead(1), isFalse,
          reason: '写库失败不得置已读（否则本会话内守卫会拦掉补记）');
      expect(settingsCtrl.error, '阅读记录写入失败，请稍后重试');

      tracker.readOk = true;
      coord.applyReadingEffect();
      expect(readTracker.isTextRead(1), isTrue, reason: '下次结算应补记成功');
      expect(settingsCtrl.error, isNull, reason: '补记成功后清掉旧错误提示');
    });
  });

  group('AppCoordinator.applyReadingEffect 分支', () {
    late NavigationController navCtrl;
    late SettingsController settingsCtrl;
    late ReadTracker readTracker;
    late ReadingController readingCtrl;
    late UserController userCtrl;
    late AppCoordinator coord;
    late List<String> logs;

    setUp(() {
      navCtrl = NavigationController();
      settingsCtrl = SettingsController();
      readTracker = ReadTracker();
      readingCtrl = ReadingController(readTracker);
      userCtrl = UserController();
      coord = AppCoordinator(
        navCtrl: navCtrl,
        settingsCtrl: settingsCtrl,
        readingCtrl: readingCtrl,
        userCtrl: userCtrl,
        readTracker: readTracker,
      );
      logs = <String>[];
      AppLogger().sinkOverride = (level, message) => logs.add('$level:$message');
    });

    tearDown(() {
      AppLogger().sinkOverride = null;
      coord.dispose();
    });

    void loadText({int charCount = 20}) {
      readingCtrl.loadText(
        ChineseText(
          id: 1,
          title: '岳阳楼记',
          author: '范仲淹',
          dynasty: '宋',
          content: '庆历四年春',
          charCount: charCount,
        ),
        autoStart: false,
      );
    }

    test('同步窗口内跳过并记诊断日志', () {
      loadText();
      coord.syncing.value = true;
      coord.applyReadingEffect();
      expect(logs.join('\n'), contains('applyReadingEffect 跳过: 数据同步窗口'));
      expect(readTracker.isTextRead(1), isFalse);
    });

    test('缺用户时按阅读状态不完整跳过', () {
      loadText();
      coord.applyReadingEffect();
      expect(logs.join('\n'), contains('applyReadingEffect 跳过: 阅读状态不完整'));
      expect(logs.join('\n'), contains('has_user=false'));
      expect(readTracker.isTextRead(1), isFalse);
    });

    test('已读篇目跳过重复应用', () {
      loadText();
      userCtrl.initTracker(_ReadEffectTracker()..readOk = true);
      userCtrl.setUser(User.allocate(calloc));
      readTracker.markEffectApplied(1);
      coord.applyReadingEffect();
      expect(logs.join('\n'), contains('applyReadingEffect 跳过: 已应用 text_id=1'));
      expect(settingsCtrl.error, isNull);
    });

    test('未达最低时长跳过并记录阈值信息', () {
      loadText(charCount: 1500); // 1500 / 150 * 60 = 600s
      userCtrl.initTracker(_ReadEffectTracker()..readOk = true);
      userCtrl.setUser(User.allocate(calloc));
      coord.applyReadingEffect();
      expect(logs.join('\n'), contains('applyReadingEffect 跳过: 未达最低时长'));
      expect(logs.join('\n'), contains('threshold=600.0'));
      expect(readTracker.isTextRead(1), isFalse);
    });

    test('charCount=0 时按 30s 兜底阈值判定', () {
      loadText(charCount: 0);
      userCtrl.initTracker(_ReadEffectTracker()..readOk = true);
      userCtrl.setUser(User.allocate(calloc));
      coord.applyReadingEffect();
      expect(logs.join('\n'), contains('threshold=30.0'));
    });

    testWidgets('达阈值写库成功：标记已读并记成功日志', (tester) async {
      loadText(); // charCount=20 → 8s
      userCtrl.initTracker(_ReadEffectTracker()..readOk = true);
      userCtrl.setUser(User.allocate(calloc));
      readingCtrl.startTimer();
      await tester.pump(const Duration(seconds: 9));
      readingCtrl.pauseTimer();

      coord.applyReadingEffect();
      expect(readTracker.isTextRead(1), isTrue);
      expect(logs.join('\n'), contains('applyReadingEffect 成功 text_id=1'));
      expect(settingsCtrl.error, isNull);
    });

    testWidgets('写库返回 false：不置已读并记警告', (tester) async {
      loadText();
      // 未注入 tracker：applyReadEffect 返回 false（用户状态更新被拒绝）。
      userCtrl.setUser(User.allocate(calloc));
      readingCtrl.startTimer();
      await tester.pump(const Duration(seconds: 9));
      readingCtrl.pauseTimer();

      coord.applyReadingEffect();
      expect(readTracker.isTextRead(1), isFalse);
      expect(logs.join('\n'), contains('applyReadingEffect 失败: 用户状态更新被拒绝'));
      expect(settingsCtrl.error, isNull);
    });
  });

  group('AppCoordinator.remoteSyncDb 分支', () {
    late NavigationController navCtrl;
    late SettingsController settingsCtrl;
    late ReadTracker readTracker;
    late ReadingController readingCtrl;
    late UserController userCtrl;
    late AppCoordinator coord;
    late SharedPreferences prefs;
    late Directory workDir;
    late List<String> logs;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      workDir = Directory.systemTemp.createTempSync('coord_sync_branch');
      navCtrl = NavigationController();
      settingsCtrl = SettingsController();
      readTracker = ReadTracker();
      readingCtrl = ReadingController(readTracker);
      userCtrl = UserController();
      coord = AppCoordinator(
        navCtrl: navCtrl,
        settingsCtrl: settingsCtrl,
        readingCtrl: readingCtrl,
        userCtrl: userCtrl,
        readTracker: readTracker,
      );
      logs = <String>[];
      AppLogger().sinkOverride = (level, message) => logs.add('$level:$message');
    });

    tearDown(() {
      AppLogger().sinkOverride = null;
      coord.dispose();
      try {
        workDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    _FakeRemoteDbSync attachFakeSync({String? downloadResult}) {
      final sync = _FakeRemoteDbSync(prefs, workDir.path)
        ..downloadResult = downloadResult;
      coord.initRemoteDbSync(prefs, workDir.path, remoteDbSync: sync);
      return sync;
    }

    test('远端版本或下载地址缺失：跳过且不调用同步器', () async {
      final sync = attachFakeSync(downloadResult: '${workDir.path}/tmp.db');
      await coord.remoteSyncDb();
      await coord.remoteSyncDb(remoteVersion: '20990101-deadbeef');
      await coord.remoteSyncDb(downloadUrl: 'http://example.com/classical.db');
      expect(
        logs.where((l) => l.contains('remoteSyncDb 跳过: 远端版本或下载地址为空')).length,
        3,
      );
      expect(sync.calls, isEmpty);
      expect(settingsCtrl.error, isNull);
    });

    test('同步器未初始化：跳过并记诊断日志', () async {
      await coord.remoteSyncDb(
        remoteVersion: '20990101-deadbeef',
        downloadUrl: 'http://example.com/classical.db',
      );
      expect(logs.join('\n'), contains('remoteSyncDb 跳过: 远程同步器未初始化'));
    });

    test('下载阶段无产物：不写版本、不置冷却、不提示更新', () async {
      final sync = attachFakeSync(downloadResult: null);
      await coord.remoteSyncDb(
        remoteVersion: '20990101-deadbeef',
        downloadUrl: 'http://example.com/classical.db',
      );
      expect(sync.calls, [
        'trySyncFromRelease:20990101-deadbeef:http://example.com/classical.db',
      ]);
      expect(logs.join('\n'), contains('remoteSyncDb 跳过: 下载阶段未产生待替换文件'));
      expect(sync.committedVersions, isEmpty);
      expect(sync.markSyncedCalls, 0);
      expect(sync.markCheckedCalls, 0);
      expect(settingsCtrl.notice, isNull);
    });

    test('引擎未就绪：清理待替换文件，不写版本与冷却', () async {
      final tmp = File('${workDir.path}/classical.db.tmp')
        ..writeAsStringSync('downloaded');
      final sync = attachFakeSync(downloadResult: tmp.path);
      await coord.remoteSyncDb(
        remoteVersion: '20990101-deadbeef',
        downloadUrl: 'http://example.com/classical.db',
      );
      expect(tmp.existsSync(), isFalse, reason: '引擎未就绪时应清理下载产物');
      expect(logs.join('\n'), contains('remoteSyncDb 失败: 引擎与内容路径未就绪'));
      expect(sync.committedVersions, isEmpty);
      expect(sync.markSyncedCalls, 0);
      expect(sync.markCheckedCalls, 0);
      expect(settingsCtrl.error, isNull);
      expect(settingsCtrl.notice, isNull);
    });
  });
}
