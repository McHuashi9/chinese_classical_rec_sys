import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../helpers/quiz_test_support.dart';

void main() {
  testWidgets('初始化按篇模式退出不确认（进度在共享答案表里）', (tester) async {
    final answers = <int, int?>{100: 1, 101: null};
    // 本用例验退出确认语义，引导浮层先标记已读以免遮挡返回键
    await pumpInitQuiz(tester,
        n: 2, seen: true, answers: answers, inHost: true);

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    expect(find.text('放弃本次作答？'), findsNothing);
    expect(find.text('打开答题'), findsOneWidget);
  });

  testWidgets('初始化按篇模式：共享答案表回填已选记录，改选写回共享表', (tester) async {
    final answers = <int, int?>{100: 1, 101: null};
    await pumpInitQuiz(tester, n: 2, seen: true, answers: answers);

    // 初始选中态来自共享答案表（第 1 题已选 B）
    final handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.text('选项2释义')),
      isSemantics(isSelected: true, isButton: true),
    );
    handle.dispose();

    // 改选写回共享表，覆盖旧值
    await tester.tap(find.text('选项3释义'));
    await tester.pump();
    expect(answers[100], 2);
    expect(answers[101], isNull);
  });

  testWidgets('初始化按篇模式记录答案并返回，不调用 applyInit', (tester) async {
    final answers = <int, int?>{100: null, 101: null};
    final userCtrl = await pumpInitQuiz(
      tester,
      n: 2,
      seen: true,
      answers: answers,
      inHost: true,
    );
    expect(find.textContaining('初始化答题'), findsOneWidget);

    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项2释义'));
    await tester.pump();

    expect(answers[100], 0);
    expect(answers[101], 1);

    await tester.tap(find.text('完成本篇'));
    await tester.pumpAndSettle();
    expect(find.text('打开答题'), findsOneWidget);
    expect(userCtrl.isInitialized, isFalse);
  });

  testWidgets('初始化按篇模式系统返回不弹确认（进度在共享答案表里）', (tester) async {
    final answers = <int, int?>{100: null, 101: null};
    await pumpInitQuiz(
      tester,
      n: 2,
      seen: true,
      answers: answers,
      inHost: true,
    );

    await tester.tap(find.text('选项1释义'));
    await tester.pump();
    expect(answers[100], 0);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // isInitPart 免确认语义不变：已选答案仍写进共享答案表后直接退出
    expect(find.text('放弃本次作答？'), findsNothing);
    expect(find.text('打开答题'), findsOneWidget);
    expect(answers[100], 0);
  });
}
