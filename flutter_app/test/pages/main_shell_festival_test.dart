import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/engine/chinese_festivals.dart';
import 'package:chinese_classical_rec_sys/pages/main_shell.dart';

/// 同一农历日（七月初七）的两个节日，用于验证同日多节日依次展示。
const _sameDayRegistry = [
  Festival(
    id: 'first',
    lunarMonth: 7,
    lunarDay: 7,
    title: '节日甲',
    subtitle: '甲副标题',
    content: '甲内容',
  ),
  Festival(
    id: 'second',
    lunarMonth: 7,
    lunarDay: 7,
    title: '节日乙',
    subtitle: '乙副标题',
    content: '乙内容',
  ),
];

/// 宿主页：按钮用注入时间调用节日入口（生产由启动链传当前时间）。
Future<void> _pumpHost(
  WidgetTester tester, {
  required DateTime now,
  List<Festival>? registry,
}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: FilledButton(
            onPressed: () =>
                showFestivalDialogs(context, now, registry: registry),
            child: const Text('打开节日'),
          ),
        ),
      ),
    ),
  ));
}

void main() {
  testWidgets('注入七夕当天时间：展示对应节日弹窗', (tester) async {
    await _pumpHost(tester, now: DateTime(2024, 8, 10));
    await tester.tap(find.text('打开节日'));
    await tester.pumpAndSettle();

    expect(find.text('七夕快乐'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('七夕快乐'), findsNothing);
  });

  testWidgets('注入非节日日期：不展示任何节日弹窗', (tester) async {
    await _pumpHost(tester, now: DateTime(2024, 8, 9));
    await tester.tap(find.text('打开节日'));
    await tester.pumpAndSettle();

    expect(find.text('七夕快乐'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('同日多节日按注册顺序逐个展示', (tester) async {
    await _pumpHost(
      tester,
      now: DateTime(2024, 8, 10),
      registry: _sameDayRegistry,
    );
    await tester.tap(find.text('打开节日'));
    await tester.pumpAndSettle();

    expect(find.text('节日甲'), findsOneWidget);
    expect(find.text('节日乙'), findsNothing);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();

    expect(find.text('节日甲'), findsNothing);
    expect(find.text('节日乙'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('节日乙'), findsNothing);
  });

  testWidgets('调用方页面销毁后，关闭当前弹窗不再展示后续节日', (tester) async {
    late StateSetter setHostState;
    var showCaller = true;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            if (!showCaller) return const Center(child: Text('宿主已卸载'));
            return Center(
              child: Builder(
                builder: (callerContext) => FilledButton(
                  onPressed: () => showFestivalDialogs(
                    callerContext,
                    DateTime(2024, 8, 10),
                    registry: _sameDayRegistry,
                  ),
                  child: const Text('打开节日'),
                ),
              ),
            );
          },
        ),
      ),
    ));
    await tester.tap(find.text('打开节日'));
    await tester.pumpAndSettle();
    expect(find.text('节日甲'), findsOneWidget);

    // 弹窗仍在栈上时卸载调用方，再关闭当前弹窗：后续节日不得再弹出。
    setHostState(() => showCaller = false);
    await tester.pump();
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();

    expect(find.text('节日乙'), findsNothing);
    expect(find.text('宿主已卸载'), findsOneWidget);
  });
}
