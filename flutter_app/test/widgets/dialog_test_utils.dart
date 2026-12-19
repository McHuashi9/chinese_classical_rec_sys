import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';

/// 弹窗渲染用例的公共宿主：统一主题的 MaterialApp + 居中触发按钮，点击后等待弹窗打开。
///
/// 只统一装配与打开动作；弹窗内容、模式与断言留在各用例，避免把断言语义藏进共享文件。
Future<void> openDialogFromButton(
  WidgetTester tester, {
  required String buttonLabel,
  required void Function(BuildContext context) onPressed,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
        accentColor: AppTheme.vermilion),
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: () => onPressed(context),
            child: Text(buttonLabel),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text(buttonLabel));
  await tester.pumpAndSettle();
}
