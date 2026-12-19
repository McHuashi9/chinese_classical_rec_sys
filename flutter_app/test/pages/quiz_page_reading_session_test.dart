import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../helpers/quiz_test_support.dart';
import 'package:chinese_classical_rec_sys/models/text.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';
import 'package:chinese_classical_rec_sys/state/coordinator.dart';
import 'package:chinese_classical_rec_sys/state/navigation_controller.dart';
import 'package:chinese_classical_rec_sys/state/reading_controller.dart';
import 'package:chinese_classical_rec_sys/engine/read_tracker.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';

class _CountingCoordinator extends AppCoordinator {
  _CountingCoordinator({
    required super.navCtrl,
    required super.settingsCtrl,
    required super.readingCtrl,
    required super.userCtrl,
    required super.readTracker,
  });

  int finishCount = 0;

  @override
  void finishReadingSession() {
    finishCount++;
    super.finishReadingSession();
  }
}

ChineseText _readingText() => ChineseText(
      id: 1,
      title: '岳阳楼记',
      author: '范仲淹',
      dynasty: '宋',
      source: '古文观止',
      content: '庆历四年春，滕子京谪守巴陵郡。',
      charCount: 20,
      difficulties: List.filled(10, 0.5),
    );

void main() {
  testWidgets('活动阅读会话下切原文：计时继续、切回不结算', (tester) async {
    final settingsCtrl = SettingsController();
    final readTracker = ReadTracker();
    final readingCtrl = ReadingController(readTracker);
    readingCtrl.loadText(_readingText());
    final userCtrl = UserController()..setUser(User.allocate(calloc));
    final coord = _CountingCoordinator(
      navCtrl: NavigationController(),
      settingsCtrl: settingsCtrl,
      readingCtrl: readingCtrl,
      userCtrl: userCtrl,
      readTracker: readTracker,
    );
    addTearDown(readingCtrl.dispose);
    addTearDown(userCtrl.dispose);

    await pumpQuiz(
      tester,
      height: 1200,
      readingController: readingCtrl,
      coord: coord,
      settingsCtrl: settingsCtrl,
      userCtrl: userCtrl,
    );
    // 让活动会话的 1s 周期计时器真的走两拍（fake async 下需显式推进时钟）
    await tester.pump(const Duration(seconds: 2));

    final before = readingCtrl.elapsedSeconds;
    expect(before, greaterThan(0), reason: '活动会话应在计时中');

    await tester.tap(find.byIcon(Icons.article_outlined));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    // 复用同一控制器 → 原文视图里计时不停
    expect(readingCtrl.elapsedSeconds, greaterThan(before));

    await tester.tap(find.byIcon(Icons.quiz_outlined));
    await tester.pumpAndSettle();

    // 只切视图不是退出：不结算、会话仍在
    expect(coord.finishCount, 0);
    expect(readingCtrl.isReading, isTrue);

    // 活动会话的周期计时器须在用例内停掉（否则框架报 pending timer）
    readingCtrl.pauseTimer();
  });

  testWidgets('活动阅读进入答题并提交：finishReadingSession 恰好一次并丢弃阅读状态', (tester) async {
    final settingsCtrl = SettingsController();
    final readTracker = ReadTracker();
    final readingCtrl = ReadingController(readTracker);
    readingCtrl.loadText(_readingText());
    final userCtrl = UserController();
    final tracker = FakeQuizTracker();
    userCtrl.initTracker(tracker);
    userCtrl.setUser(User.allocate(calloc));
    addTearDown(userCtrl.dispose);
    final coord = _CountingCoordinator(
      navCtrl: NavigationController(),
      settingsCtrl: settingsCtrl,
      readingCtrl: readingCtrl,
      userCtrl: userCtrl,
      readTracker: readTracker,
    );
    addTearDown(readingCtrl.dispose);

    await pumpQuiz(
      tester,
      n: 2,
      height: 1200,
      readingController: readingCtrl,
      coord: coord,
      settingsCtrl: settingsCtrl,
      userCtrl: userCtrl,
    );

    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项2释义'));
    await tester.pump();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    expect(coord.finishCount, 1);
    expect(readingCtrl.isReading, isFalse);
  });

  testWidgets('活动阅读进入答题后返回：不结算且阅读状态保留', (tester) async {
    final settingsCtrl = SettingsController();
    final readTracker = ReadTracker();
    final readingCtrl = ReadingController(readTracker);
    readingCtrl.loadText(_readingText());
    final userCtrl = UserController();
    userCtrl.initTracker(FakeQuizTracker());
    userCtrl.setUser(User.allocate(calloc));
    addTearDown(userCtrl.dispose);
    final coord = _CountingCoordinator(
      navCtrl: NavigationController(),
      settingsCtrl: settingsCtrl,
      readingCtrl: readingCtrl,
      userCtrl: userCtrl,
      readTracker: readTracker,
    );

    await pumpQuiz(
      tester,
      n: 2,
      height: 1200,
      inHost: true,
      readingController: readingCtrl,
      coord: coord,
      settingsCtrl: settingsCtrl,
      userCtrl: userCtrl,
    );
    expect(find.text('第 1/2 题'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    expect(find.text('打开答题'), findsOneWidget);
    expect(coord.finishCount, 0);
    expect(readingCtrl.isReading, isTrue);
    readingCtrl.dispose();
  });
}
