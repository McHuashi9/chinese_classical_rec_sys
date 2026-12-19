import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/font_scale_selector.dart';

Widget _wrap() => ChangeNotifierProvider<SettingsController>(
      create: (_) => SettingsController(),
      child: MaterialApp(
        theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
            accentColor: AppTheme.vermilion),
        home: const Scaffold(body: FontScaleSelector()),
      ),
    );

Future<void> _pumpAtWidth(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(_wrap());
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('窄屏（<600）字号选择退化为下拉框', (tester) async {
    // 560 落在旧 480 断点与主题 600 断点之间，用于锁定窄屏判定不再用 480。
    await _pumpAtWidth(tester, AppTheme.breakSmall - 40);
    expect(find.byType(DropdownButton<double>), findsOneWidget);
    expect(find.byType(SegmentedButton<double>), findsNothing);
  });

  testWidgets('宽屏（≥600）字号选择使用分段按钮', (tester) async {
    await _pumpAtWidth(tester, 1200);
    expect(find.byType(SegmentedButton<double>), findsOneWidget);
    expect(find.byType(DropdownButton<double>), findsNothing);
  });
}
