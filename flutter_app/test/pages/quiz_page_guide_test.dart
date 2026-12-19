import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chinese_classical_rec_sys/engine/one_shot_guide.dart';
import '../helpers/quiz_test_support.dart';

void main() {
  testWidgets('初始化答题页首次进入展示兜底提示，可跳过并写 seen', (tester) async {
    await pumpInitQuiz(tester);

    expect(find.text('提示'), findsOneWidget);
    expect(find.text('可回看原文对照'), findsOneWidget);
    expect(find.text('返回后答题进度保留'), findsOneWidget);

    await tester.tap(find.text('跳过引导'));
    await tester.pumpAndSettle();

    expect(find.text('可回看原文对照'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kInitQuizGuideSeenKey), isTrue);
  });

  testWidgets('初始化答题页已读引导后不再展示', (tester) async {
    await pumpInitQuiz(tester, seen: true);

    expect(find.text('提示'), findsNothing);
    expect(find.text('可回看原文对照'), findsNothing);
  });

  testWidgets('showQuizGuide 为 true 时展示第 5 步并写入 seen', (tester) async {
    await pumpInitQuiz(tester, showGuide: true);

    expect(find.text('第 5 步'), findsOneWidget);
    expect(find.text('可回看原文对照'), findsOneWidget);

    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();

    expect(find.text('第 5 步'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kInitQuizGuideSeenKey), isTrue);
  });

  testWidgets('未回应引导就离开页面不写 seen：下次进入仍展示', (tester) async {
    await pumpInitQuiz(tester);
    expect(find.text('可回看原文对照'), findsOneWidget);

    // 不点“跳过引导”也不点高亮入口，直接拆树模拟返回/离开页面。
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kInitQuizGuideSeenKey), isNull);
  });
}
