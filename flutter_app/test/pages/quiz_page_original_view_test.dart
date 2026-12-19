import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../helpers/quiz_test_support.dart';
import 'package:chinese_classical_rec_sys/models/text.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';
import 'package:chinese_classical_rec_sys/pages/quiz_page.dart';
import 'package:chinese_classical_rec_sys/state/coordinator.dart';
import 'package:chinese_classical_rec_sys/state/navigation_controller.dart';
import 'package:chinese_classical_rec_sys/state/reading_controller.dart';
import 'package:chinese_classical_rec_sys/engine/read_tracker.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';

class _PreviewCoordinator extends AppCoordinator {
  _PreviewCoordinator({
    required super.navCtrl,
    required super.settingsCtrl,
    required super.readingCtrl,
    required super.userCtrl,
    required super.readTracker,
  });

  final ChineseText previewText = ChineseText(
    id: 1,
    title: '岳阳楼记',
    author: '范仲淹',
    dynasty: '宋',
    source: '古文观止',
    content: '庆历四年春，滕子京谪守巴陵郡。',
    charCount: 20,
    difficulties: List.filled(10, 0.5),
  );

  @override
  ChineseText? getTextDetail(int textId) =>
      textId == previewText.id ? previewText : null;

  @override
  String getAnnotations(int textId) => '';

  @override
  String getTranslation(int textId) => '';
}

/// 只读原文对照用例的挂载：装配预览 coordinator（含阅读/用户控制器与收尾）
/// 后复用 [pumpQuiz] 的挂载流程。
Future<void> _pumpPreviewQuiz(
  WidgetTester tester, {
  double height = 1200,
  bool inHost = false,
}) async {
  final readTracker = ReadTracker();
  final readingCtrl = ReadingController(readTracker);
  final previewUserCtrl = UserController()..setUser(User.allocate(calloc));
  final previewSettingsCtrl = SettingsController();
  final previewCoord = _PreviewCoordinator(
    navCtrl: NavigationController(),
    settingsCtrl: previewSettingsCtrl,
    readingCtrl: readingCtrl,
    userCtrl: previewUserCtrl,
    readTracker: readTracker,
  );
  addTearDown(() {
    readingCtrl.dispose();
    previewUserCtrl.dispose();
  });
  await pumpQuiz(
    tester,
    height: height,
    inHost: inHost,
    coord: previewCoord,
    settingsCtrl: previewSettingsCtrl,
    userCtrl: previewUserCtrl,
  );
}

void main() {
  testWidgets('AppBar 返回按钮带中文语义标签', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpQuiz(tester);

    // 改前图标按钮没有 content-desc，既读不出用途也无法被自动化定位。
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(
      tester.getSemantics(find.byIcon(Icons.arrow_back)),
      isSemantics(tooltip: '返回'),
    );
    handle.dispose();
  });

  testWidgets('AppBar 切换按钮进入只读原文，并可切回题目', (tester) async {
    await _pumpPreviewQuiz(tester, height: 1200);

    // 题目视图：不产生新路由，工具栏按钮 tooltip 指向“将要去”的原文
    expect(find.text('第 1/1 题'), findsOneWidget);
    expect(find.byTooltip('查看原文'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.article_outlined));
    await tester.pumpAndSettle();

    // 仍在同一路由内（方案 D：页内视图翻转），原文正文可见
    expect(find.byType(QuizPage), findsOneWidget);
    expect(find.textContaining('庆历四年春', findRichText: true), findsOneWidget);
    expect(find.text('第 1/1 题'), findsNothing);

    // 切回题目：按钮 tooltip 反向，答题视图恢复
    expect(find.byTooltip('返回题目'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.quiz_outlined));
    await tester.pumpAndSettle();
    expect(find.text('第 1/1 题'), findsOneWidget);
    expect(find.byTooltip('查看原文'), findsOneWidget);
  });

  testWidgets('切到原文再切回：已选答案仍在（双视图保活）', (tester) async {
    await pumpQuiz(tester, n: 2, height: 1200);

    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项2释义'));
    await tester.pump();

    // 往返一次原文视图
    await tester.tap(find.byIcon(Icons.article_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.quiz_outlined));
    await tester.pumpAndSettle();

    // 进度与答案都还在：末题已答 → 提交按钮可用
    expect(find.text('第 2/2 题'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
  });

  testWidgets('原文视图只读：不出现完成/放弃结算入口', (tester) async {
    await _pumpPreviewQuiz(tester, height: 1200);
    await tester.tap(find.byIcon(Icons.article_outlined));
    await tester.pumpAndSettle();

    // ReadingFrame 的“完成阅读/放弃”不得出现在对照视图里
    expect(find.text('完成阅读'), findsNothing);
    expect(find.text('放弃'), findsNothing);
    expect(find.text('返回'), findsWidgets);
  });

  testWidgets('退出轻确认：继续作答则留在原页，放弃才 pop', (tester) async {
    await pumpQuiz(tester, n: 2, height: 1200, inHost: true);

    // 未作答：直接退出，不弹确认
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('打开答题'), findsOneWidget);

    // 重新进入并作答
    await tester.tap(find.text('打开答题'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项1释义'));
    await tester.pump();

    // 有未提交答案：弹轻确认，选“继续作答”留在答题页
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('放弃本次作答？'), findsOneWidget);
    await tester.tap(find.text('继续作答'));
    await tester.pumpAndSettle();
    expect(find.text('第 1/2 题'), findsOneWidget);

    // 再退一次并确认放弃 → 回到宿主页
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃'));
    await tester.pumpAndSettle();
    expect(find.text('打开答题'), findsOneWidget);
  });

  // 系统返回（Android 手势/导航键）走 PopScope 的真实触发路径：
  // `tester.binding.handlePopRoute()` → WidgetsApp.didPopRoute → Navigator.maybePop
  // → Route.popDisposition → PopScope.onPopInvokedWithResult。
  // 不用 Navigator.pop 绕过，否则测不到拦截逻辑本身。
  group('系统返回键（PopScope）', () {
    testWidgets('有未提交答案时系统返回 → 弹轻确认，确认放弃才退出', (tester) async {
      await pumpQuiz(tester, n: 2, height: 1200, inHost: true);

      await tester.tap(find.text('选项1释义'));
      await tester.pump();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // 系统返回与 AppBar 返回箭头等价：先弹确认，未确认不 pop
      expect(find.text('放弃本次作答？'), findsOneWidget);
      expect(find.text('第 1/2 题'), findsOneWidget);
      expect(find.text('打开答题'), findsNothing);

      await tester.tap(find.text('继续作答'));
      await tester.pumpAndSettle();
      expect(find.text('第 1/2 题'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('放弃'));
      await tester.pumpAndSettle();
      expect(find.text('打开答题'), findsOneWidget);
    });

    testWidgets('无未提交答案时系统返回 → 不弹确认，直接退出', (tester) async {
      await pumpQuiz(tester, n: 2, height: 1200, inHost: true);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.text('放弃本次作答？'), findsNothing);
      expect(find.text('打开答题'), findsOneWidget);
    });

    testWidgets('原文视图系统返回 → 回题目视图且不弹确认（AppBar 返回同语义）', (tester) async {
      await _pumpPreviewQuiz(tester, height: 1200, inHost: true);

      // 先选一个答案：若返回弹确认说明走了退出路径，直接暴露语义错误
      await tester.tap(find.text('选项1释义'));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.article_outlined));
      await tester.pumpAndSettle();
      expect(find.textContaining('庆历四年春', findRichText: true), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // 只读原文不是路由级退出：系统返回回题目视图，不弹确认、不离开路由
      expect(find.text('放弃本次作答？'), findsNothing);
      expect(find.text('第 1/1 题'), findsOneWidget);
      expect(find.text('选项1释义'), findsOneWidget);
      expect(find.text('打开答题'), findsNothing);

      // AppBar 返回箭头与系统返回同语义：再看原文后点它，同样回题目
      await tester.tap(find.byIcon(Icons.article_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.text('放弃本次作答？'), findsNothing);
      expect(find.text('第 1/1 题'), findsOneWidget);
      expect(find.textContaining('庆历四年春', findRichText: true), findsNothing);
    });
  });
}
