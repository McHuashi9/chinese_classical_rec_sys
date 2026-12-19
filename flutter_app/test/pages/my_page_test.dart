import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:chinese_classical_rec_sys/engine/read_tracker.dart';
import 'package:chinese_classical_rec_sys/engine/tracker.dart';
import 'package:chinese_classical_rec_sys/models/question.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';
import 'package:chinese_classical_rec_sys/pages/my_page.dart';
import 'package:chinese_classical_rec_sys/service/history_service.dart';
import 'package:chinese_classical_rec_sys/state/coordinator.dart';
import 'package:chinese_classical_rec_sys/state/navigation_controller.dart';
import 'package:chinese_classical_rec_sys/state/reading_controller.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';

class _HistoryCoordinator extends AppCoordinator {
  _HistoryCoordinator({
    required super.navCtrl,
    required super.settingsCtrl,
    required super.readingCtrl,
    required super.userCtrl,
    required super.readTracker,
  });

  @override
  int getTotalReadCount() => 1;

  @override
  List<ReadingRecord> getRecentHistory() => [];

  @override
  ReadingStats getReadingStats() => const ReadingStats(
        totalSeconds: 0,
        totalTexts: 0,
        dailyAvgSeconds: 0,
        longestStreak: 0,
      );
}

class _ReviewCountTracker implements QuizTracker {
  final int due;
  final int total;
  _ReviewCountTracker({required this.due, required this.total});

  @override
  User applyRead(User user, int textId, double readTime) => user;

  @override
  User prune(User user) => user;

  @override
  QuizBatch getQuestionsForText(int textId) => QuizBatch([]);

  @override
  List<ReviewItem> getDueReviews(int textId) => [];

  @override
  int getDueReviewCount(int textId) => due;

  @override
  int getTotalReviewCount(int textId) => total;

  @override
  List<Question> getQuestionsByIds(List<int> ids) => [];

  @override
  QuizAttemptSummary? getAttemptSummary(int textId) => null;

  @override
  QuizBatchResult applyQuizBatch(
          User user, List<int> questionIds, List<int> choices,
          {bool isReview = false}) =>
      throw UnimplementedError();

  @override
  void disposeQuestions(List<Question> questions) {}
}

/// 挂载带能力画像与错题计数的 MyPage（主题使用生产 AppTheme）。
Future<void> _pumpMyPage(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final navCtrl = NavigationController();
  final settingsCtrl = SettingsController();
  final readTracker = ReadTracker();
  final readingCtrl = ReadingController(readTracker);
  final userCtrl = UserController()
    ..initTracker(_ReviewCountTracker(due: 2, total: 5))
    ..setUser(User.allocate(calloc));
  final user = userCtrl.user!;
  for (var i = 0; i < 10; i++) {
    user.setAbility(i, 0.5);
  }
  final coord = _HistoryCoordinator(
    navCtrl: navCtrl,
    settingsCtrl: settingsCtrl,
    readingCtrl: readingCtrl,
    userCtrl: userCtrl,
    readTracker: readTracker,
  );
  addTearDown(() {
    readingCtrl.dispose();
    userCtrl.dispose();
  });

  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: navCtrl),
      ChangeNotifierProvider.value(value: settingsCtrl),
      ChangeNotifierProvider.value(value: readingCtrl),
      ChangeNotifierProvider.value(value: userCtrl),
      Provider<AppCoordinator>.value(value: coord),
    ],
    child: MaterialApp(
      theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
          accentColor: AppTheme.vermilion),
      home: const Scaffold(body: MyPage()),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('错题复习入口卡：形状/底色/圆角走 CardTheme，描边用强调色', (tester) async {
    await _pumpMyPage(tester);

    expect(find.text('错题复习 · 共 5 题 · 2 道到期'), findsOneWidget);
    final cardFinder = find.ancestor(
      of: find.text('错题复习 · 共 5 题 · 2 道到期'),
      matching: find.byType(Card),
    );
    expect(cardFinder, findsOneWidget);
    final card = tester.widget<Card>(cardFinder);
    expect(card.margin, EdgeInsets.zero);
    final material = tester.widget<Material>(
      find.descendant(of: cardFinder, matching: find.byType(Material)).first,
    );
    final context = tester.element(find.byType(MyPage));
    final cardTheme = Theme.of(context).cardTheme;
    final baseShape = cardTheme.shape! as RoundedRectangleBorder;
    final shape = material.shape! as RoundedRectangleBorder;
    expect(material.color, cardTheme.color);
    expect(material.elevation, 0);
    // 圆角与描边宽度沿用 CardTheme；描边改强调色以标识可进入的复习入口。
    expect(shape.borderRadius, baseShape.borderRadius);
    expect(shape.borderRadius, BorderRadius.circular(4));
    expect(shape.side.width, baseShape.side.width);
    expect(shape.side.color, context.accent);
  });

  testWidgets('错题复习入口卡点击进入复习列表页', (tester) async {
    await _pumpMyPage(tester);

    await tester.ensureVisible(find.text('错题复习 · 共 5 题 · 2 道到期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('错题复习 · 共 5 题 · 2 道到期'));
    await tester.pumpAndSettle();

    expect(find.text('错题复习'), findsOneWidget);
    expect(find.text('暂无到期错题'), findsOneWidget);
  });
}
