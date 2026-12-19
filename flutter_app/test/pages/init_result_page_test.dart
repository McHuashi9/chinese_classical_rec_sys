import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:chinese_classical_rec_sys/models/question.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';
import 'package:chinese_classical_rec_sys/pages/init_result_page.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import '../helpers/quiz_test_support.dart';

ThemeData _theme() => AppTheme.lightTheme(ScreenSize.medium, 1.0,
    accentColor: AppTheme.vermilion);

/// 单页挂载：验证完成页本身的内容与样式。
Widget _wrapPage(Widget child, UserController userCtrl) {
  return ChangeNotifierProvider<UserController>.value(
    value: userCtrl,
    child: MaterialApp(theme: _theme(), home: child),
  );
}

/// 首页 → 中间页 → 初始化完成页：验证“开始使用”回到根路由而非只退一层。
Widget _wrapStack(UserController userCtrl, List<Question> questions) {
  return ChangeNotifierProvider<UserController>.value(
    value: userCtrl,
    child: MaterialApp(
      theme: _theme(),
      home: Builder(
        builder: (rootContext) => Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('首页'),
                FilledButton(
                  onPressed: () => Navigator.of(rootContext).push(
                    MaterialPageRoute(
                      builder: (middleContext) => Scaffold(
                        body: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('中间页'),
                              FilledButton(
                                onPressed: () =>
                                    Navigator.of(middleContext).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        InitResultPage(questions: questions),
                                  ),
                                ),
                                child: const Text('进入结果页'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('打开中间页'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('渲染完成提示、成功图标与开始使用按钮，且不提供返回入口', (tester) async {
    final userCtrl = UserController();
    final tracker = FakeQuizTracker();
    userCtrl.initTracker(tracker);
    userCtrl.setUser(User.allocate(calloc));
    addTearDown(userCtrl.dispose);
    final questions = fakeQuestions(2);

    await tester.pumpWidget(
      _wrapPage(InitResultPage(questions: questions), userCtrl),
    );
    await tester.pumpAndSettle();

    expect(find.text('初始化完成'), findsOneWidget);
    expect(find.text('能力画像已建立'), findsOneWidget);
    expect(find.text('现在可以开始阅读与随堂练习了。'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '开始使用'), findsOneWidget);
    // 初始化完成页是收尾页：AppBar 不提供返回按钮
    expect(find.byIcon(Icons.arrow_back), findsNothing);
    expect(find.byType(BackButton), findsNothing);

    final context = tester.element(find.byType(InitResultPage));
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      context.appColors.paper,
    );
    final icon = tester.widget<Icon>(find.byIcon(Icons.check_circle));
    expect(icon.size, 72);
    expect(icon.color, context.appColors.success);

    // 页面存续期间不释放题组内存
    expect(tracker.disposeCount, 0);
  });

  testWidgets('开始使用回到根路由，并在页面销毁时释放题组内存恰好一次', (tester) async {
    final userCtrl = UserController();
    final tracker = FakeQuizTracker();
    userCtrl.initTracker(tracker);
    addTearDown(userCtrl.dispose);
    final questions = fakeQuestions(2);

    await tester.pumpWidget(_wrapStack(userCtrl, questions));
    await tester.tap(find.text('打开中间页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('进入结果页'));
    await tester.pumpAndSettle();
    expect(find.text('能力画像已建立'), findsOneWidget);
    expect(tracker.disposeCount, 0);

    await tester.tap(find.text('开始使用'));
    await tester.pumpAndSettle();

    // popUntil(isFirst)：中间页与结果页一并退出，回到首页
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('中间页'), findsNothing);
    expect(find.text('能力画像已建立'), findsNothing);
    expect(tracker.disposeCount, 1);
  });
}
