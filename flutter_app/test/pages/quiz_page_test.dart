import 'dart:ffi' hide Size;

import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../helpers/quiz_test_support.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';
import 'package:chinese_classical_rec_sys/pages/quiz_page.dart';
import 'package:chinese_classical_rec_sys/state/coordinator.dart';
import 'package:chinese_classical_rec_sys/state/navigation_controller.dart';
import 'package:chinese_classical_rec_sys/state/reading_controller.dart';
import 'package:chinese_classical_rec_sys/engine/read_tracker.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';

void main() {
  testWidgets('QuizPage 渲染题干、选项与题型徽标', (tester) async {
    await pumpQuiz(tester, n: 2);

    expect(find.text('第 1/2 题'), findsOneWidget);
    expect(find.textContaining('第1题题干'), findsOneWidget);
    expect(find.text('诗句理解'), findsOneWidget);
    expect(find.text('选项1释义'), findsOneWidget);
    expect(find.text('选项4释义'), findsOneWidget);
    expect(find.text('下一题'), findsOneWidget);
  });

  testWidgets('新题型 badge：虚词/断句显示中文文案', (tester) async {
    final questions = fakeQuestions(2);
    writeQuestionStr(questions[0].ptr.ref.qType, 'xuci');
    writeQuestionStr(questions[1].ptr.ref.qType, 'duanju');

    await pumpQuiz(tester, questions: questions, articleTitle: '新题型');

    expect(find.text('虚词'), findsOneWidget);
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    expect(find.text('断句'), findsOneWidget);
  });

  testWidgets('带原句题目：题干下渲染划线句并高亮目标词', (tester) async {
    final questions = fakeQuestions(1);
    final q = questions.first;
    writeQuestionStr(q.ptr.ref.context, '项脊轩，旧南阁子也');
    q.ptr.ref.markStart = 4;
    q.ptr.ref.markLen = 1;

    await pumpQuiz(tester, questions: questions, articleTitle: '项脊轩志');

    expect(
      find.textContaining('项脊轩，旧南阁子也', findRichText: true),
      findsOneWidget,
    );
    final rich = tester
        .widgetList<RichText>(find.byType(RichText))
        .firstWhere((r) => r.text.toPlainText().contains('旧南阁子'));
    final markStyle = findUnderlinedMark(rich.text, '旧');
    expect(markStyle, isNotNull);
    expect(markStyle!.decoration, TextDecoration.underline);
    // 划线颜色随主题强调色（默认朱砂），断言取当前主题 primary 而非硬编码
    final scheme = Theme.of(tester.element(find.byType(QuizPage))).colorScheme;
    expect(markStyle.color, scheme.primary);
  });

  testWidgets('无原句题目：不渲染额外句子', (tester) async {
    await pumpQuiz(tester);

    expect(find.textContaining('原句', findRichText: true), findsNothing);
  });

  testWidgets('选择选项前进后退，末题变为提交并校验必答', (tester) async {
    await pumpQuiz(tester, n: 2);

    // 未选题时"下一题"可点（不强制），先选题
    await tester.tap(find.text('选项2释义'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();

    expect(find.text('第 2/2 题'), findsOneWidget);
    expect(find.text('提交'), findsOneWidget);
    // 末题未答：提交禁用 + 常驻提示还有未答题
    final submitBtn = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(submitBtn.onPressed, isNull);
    expect(find.text('还有 1 题未作答，可返回补充后再提交'), findsOneWidget);

    // 答完末题 → 提交可用，提示消失
    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
    expect(find.text('还有 1 题未作答，可返回补充后再提交'), findsNothing);

    // 上一题回改
    await tester.tap(find.text('上一题'));
    await tester.pumpAndSettle();
    expect(find.text('第 1/2 题'), findsOneWidget);

    // 无 tracker（未 initTracker）→ 提交失败提示 SnackBar
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    await tester.tap(find.text('提交'));
    await tester.pump();
    expect(find.text('提交失败，请重试'), findsOneWidget);
  });

  testWidgets('未作答时“下一题”为次按钮样式，选中后恢复主按钮（P3 降级样式）', (tester) async {
    await pumpQuiz(tester, n: 2);

    // 未作答：次按钮，但仍可点（行为不变：不强制作答）
    final nextOutlined = find.widgetWithText(OutlinedButton, '下一题');
    expect(nextOutlined, findsOneWidget);
    expect(tester.widget<OutlinedButton>(nextOutlined).onPressed, isNotNull);
    expect(find.widgetWithText(FilledButton, '下一题'), findsNothing);

    // 选中后恢复主按钮
    await tester.tap(find.text('选项2释义'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, '下一题'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '下一题'), findsNothing);
  });

  testWidgets('数据同步中（syncing）提交被短路：提示稍后重试，不判分', (tester) async {
    final userCtrl = UserController();
    final tracker = FakeQuizTracker();
    userCtrl.initTracker(tracker);
    final coord = AppCoordinator(
      navCtrl: NavigationController(),
      settingsCtrl: SettingsController(),
      readingCtrl: ReadingController(ReadTracker()),
      userCtrl: userCtrl,
      readTracker: ReadTracker(),
    );
    addTearDown(coord.dispose);
    coord.syncing.value = true; // 模拟 db_replace 替换窗口

    await pumpQuiz(tester, coord: coord);

    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    await tester.tap(find.text('提交'));
    await tester.pump();

    expect(find.text('数据同步中，请稍后重试'), findsOneWidget);
    expect(tracker.disposeCount, 0, reason: '未进入判题链路，题目内存未被释放');
    // 页面未跳转（仍在答题页）
    expect(find.byType(QuizPage), findsOneWidget);
  });

  testWidgets('回改后前进：已答答案保留（提交可用而非被清空）', (tester) async {
    await pumpQuiz(tester, n: 2);

    // 第 1 题选"选项1"，第 2 题选"选项2"
    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项2释义'));
    await tester.pump();

    // 回第 1 题改选"选项3"
    await tester.tap(find.text('上一题'));
    await tester.pumpAndSettle();
    expect(find.text('第 1/2 题'), findsOneWidget);
    await tester.tap(find.text('选项3释义'));
    await tester.pump();

    // 前进：第 2 题答案保留（非空 → 提交按钮可用，而非被清回禁用）
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    expect(find.text('第 2/2 题'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
  });

  testWidgets('成功提交 → pushReplacement 结果页：渲染统计与解析（H1 回归：结果页读题内存须仍有效）',
      (tester) async {
    final settingsCtrl = SettingsController();
    final userCtrl = UserController();
    final tracker = FakeQuizTracker();
    userCtrl.initTracker(tracker);
    userCtrl.setUser(User.allocate(calloc));
    addTearDown(userCtrl.dispose);
    await pumpQuiz(
      tester,
      n: 2,
      height: 1200,
      settingsCtrl: settingsCtrl,
      userCtrl: userCtrl,
    );

    // 作答并提交
    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项2释义'));
    await tester.pump();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    // 结果页：统计 + 每题解析（读取题目内存 → UAF 回归点）
    expect(find.textContaining('1 / 2', findRichText: true), findsOneWidget);
    expect(find.textContaining('第1题解析'), findsOneWidget);
    expect(find.textContaining('第2题解析'), findsOneWidget);
    expect(find.text('你的选择'), findsNWidgets(2));
    expect(find.textContaining('你的答案'), findsNothing);
    expect(find.text('返回文库'), findsOneWidget);
    expect(find.textContaining('能力已随作答更新'), findsOneWidget);

    // 题目内存所有权恰好一次释放：拆树后 QuizPage（已置位转移）与结果页都只释放一次
    await tester.pumpWidget(const SizedBox());
    expect(tracker.disposeCount, 1);
  });

  testWidgets('复习模式：标题错题复习，结果页显示复习不改变能力画像', (tester) async {
    final settingsCtrl = SettingsController();
    final userCtrl = UserController();
    final tracker = FakeQuizTracker();
    userCtrl.initTracker(tracker);
    userCtrl.setUser(User.allocate(calloc));
    addTearDown(userCtrl.dispose);
    await pumpQuiz(
      tester,
      n: 2,
      height: 1200,
      isReview: true,
      settingsCtrl: settingsCtrl,
      userCtrl: userCtrl,
    );

    expect(find.textContaining('错题复习'), findsOneWidget);

    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项2释义'));
    await tester.pump();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    expect(find.text('复习不改变能力画像'), findsOneWidget);
    expect(find.textContaining('错题已入复习队列'), findsNothing);
    expect(find.textContaining('能力已随作答更新'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    expect(tracker.disposeCount, 1);
  });

  testWidgets('选项选中态暴露到语义树（读屏/自动化可断言）', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpQuiz(tester);

    // 初始四选项皆未选中，且都作为按钮暴露。
    const letters = ['A', 'B', 'C', 'D'];
    for (var i = 0; i < 4; i++) {
      expect(
        tester.getSemantics(find.text('选项${i + 1}释义')),
        isSemantics(
          isSelected: false,
          isButton: true,
          label: '选项 ${letters[i]}：选项${i + 1}释义\n选项${i + 1}释义',
        ),
        reason: '选项${i + 1}应作为未选中按钮暴露',
      );
    }

    await tester.tap(find.text('选项2释义'));
    await tester.pumpAndSettle();

    // 回归点：没有 selected 标记时，语义树里四项恒 false，读屏与自动化都判不出选中。
    expect(
      tester.getSemantics(find.text('选项2释义')),
      isSemantics(
        isSelected: true,
        isButton: true,
        label: '选项 B：选项2释义\n选项2释义',
      ),
    );
    expect(
      tester.getSemantics(find.text('选项1释义')),
      isSemantics(isSelected: false, isButton: true),
    );
    handle.dispose();
  });

  testWidgets('正式测验答错：结果页提示错题已入复习队列', (tester) async {
    final settingsCtrl = SettingsController();
    final userCtrl = UserController();
    final tracker = FakeQuizTracker(); // 第 1 题对、第 2 题错
    userCtrl.initTracker(tracker);
    userCtrl.setUser(User.allocate(calloc));
    addTearDown(userCtrl.dispose);
    await pumpQuiz(
      tester,
      n: 2,
      height: 1200,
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

    expect(find.textContaining('错题已入复习队列'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    expect(tracker.disposeCount, 1);
  });

  testWidgets('批量提交失败：整批回滚，留在答题页可重试且不转移题目所有权', (tester) async {
    final settingsCtrl = SettingsController();
    final userCtrl = UserController();
    final tracker = FakeQuizTracker()..failFrom = 1;
    userCtrl.initTracker(tracker);
    userCtrl.setUser(User.allocate(calloc));
    addTearDown(userCtrl.dispose);
    await pumpQuiz(
      tester,
      n: 2,
      height: 1200,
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

    expect(find.textContaining('本次作答未保存'), findsOneWidget);
    expect(find.text('答题结果 · 岳阳楼记'), findsNothing);
    expect(tracker.batchCalls, 1);
    // 未进入结果页，题目所有权仍归答题页，销毁时释放一次。
    await tester.pumpWidget(const SizedBox());
    expect(tracker.disposeCount, 1);
  });

  group('构造器不变量', () {
    testWidgets('初始化按篇缺共享答案表：构造即断言失败', (tester) async {
      expect(
        () => QuizPage(
          articleTitle: '岳阳楼记',
          questions: fakeQuestions(1),
          isInitPart: true,
        ),
        throwsAssertionError,
      );
    });

    testWidgets('错题复习与初始化按篇互斥：构造即断言失败', (tester) async {
      expect(
        () => QuizPage(
          articleTitle: '岳阳楼记',
          questions: fakeQuestions(1),
          isReview: true,
          isInitPart: true,
          initAnswers: <int, int?>{},
        ),
        throwsAssertionError,
      );
    });

    testWidgets('共享答案表只用于初始化按篇：普通模式传入即断言失败', (tester) async {
      expect(
        () => QuizPage(
          articleTitle: '岳阳楼记',
          questions: fakeQuestions(1),
          initAnswers: <int, int?>{},
        ),
        throwsAssertionError,
      );
    });

    testWidgets('第 5 步引导只用于初始化按篇：普通模式开启即断言失败', (tester) async {
      expect(
        () => QuizPage(
          articleTitle: '岳阳楼记',
          questions: fakeQuestions(1),
          showQuizGuide: true,
        ),
        throwsAssertionError,
      );
    });
  });
}
