import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/engine/announcement.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/announcement_dialog.dart';
import 'package:chinese_classical_rec_sys/widgets/simple_markdown.dart';

/// 弹窗渲染用例的固定文案：弹窗只负责渲染，正文由调用方提供。
/// 不再引用引擎里的兜底公告——那份兜底文案已删除（公告唯一真相源是 asset）。
const Announcement _fixtureAnnouncement = Announcement(
  id: 'v1.2.1-1',
  markdown: '感谢使用文言文推荐系统。\n\n'
      '这个版本是维护版，重点完善了初始化答题引导、节日弹窗与设置页日志目录体验。\n\n'
      '## 版本改动\n\n'
      '- 初始化答题页新增“回看原文”引导\n'
      '- 七夕节日入口改为冷启动弹窗\n'
      '- 设置页日志按钮改为打开日志目录',
);

Future<void> _openDialog(
  WidgetTester tester, {
  AnnouncementMode initialMode = AnnouncementMode.always,
  ValueChanged<AnnouncementMode>? onModeChanged,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
        accentColor: AppTheme.vermilion),
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: () => AnnouncementDialog.show(
              context,
              announcement: _fixtureAnnouncement,
              initialMode: initialMode,
              onModeChanged: onModeChanged,
            ),
            child: const Text('打开公告'),
          ),
        ),
      ),
    ),
  ));

  await tester.tap(find.text('打开公告'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('公告弹窗渲染 Markdown 文案与弹出模式选项', (tester) async {
    await _openDialog(tester);

    expect(find.text('作者的话'), findsOneWidget);
    expect(find.text('版本改动'), findsOneWidget);
    expect(find.textContaining('感谢使用文言文推荐系统'), findsOneWidget);
    expect(find.textContaining('初始化答题页新增“回看原文”引导'), findsOneWidget);
    expect(find.text('以后只在更新后弹出'), findsOneWidget);
    final checkbox = tester.widget<CheckboxListTile>(
      find.byType(CheckboxListTile),
    );
    expect(checkbox.value, isFalse);
    expect(find.text('知道了'), findsOneWidget);

    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('作者的话'), findsNothing);
  });

  testWidgets('勾选后只在更新后弹出会回调 onUpdate', (tester) async {
    AnnouncementMode? changed;
    await _openDialog(tester, onModeChanged: (m) => changed = m);

    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();

    final checkbox = tester.widget<CheckboxListTile>(
      find.byType(CheckboxListTile),
    );
    expect(checkbox.value, isTrue);
    expect(changed, AnnouncementMode.onUpdate);
  });

  testWidgets('initialMode 为 onUpdate 时复选框默认勾选', (tester) async {
    await _openDialog(tester, initialMode: AnnouncementMode.onUpdate);

    final checkbox = tester.widget<CheckboxListTile>(
      find.byType(CheckboxListTile),
    );
    expect(checkbox.value, isTrue);
  });

  testWidgets('Markdown 行内加粗与代码正常渲染', (tester) async {
    const announcement = Announcement(
      id: 'test',
      markdown: '## 版本改动\n\n- **加粗** 与 `logs/`',
    );
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
          accentColor: AppTheme.vermilion),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => AnnouncementDialog.show(
                context,
                announcement: announcement,
              ),
              child: const Text('打开公告'),
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('打开公告'));
    await tester.pumpAndSettle();

    expect(find.text('版本改动'), findsOneWidget);
    expect(find.textContaining('加粗'), findsOneWidget);
    expect(find.textContaining('logs/'), findsOneWidget);
    expect(find.textContaining('**'), findsNothing);
    expect(find.textContaining('`'), findsNothing);
  });

  testWidgets('真实公告 asset 经对话框渲染：作者的话与版本改动条目均可见', (tester) async {
    final announcement = await loadCurrentAnnouncement();
    expect(announcement, isNotNull, reason: '内置公告 asset 应能解析出带 id 的公告');
    expect(announcement!.id, isNotEmpty);
    final bullets = announcement.markdown
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.startsWith('- '))
        .map((line) =>
            line.substring(2).replaceAll('**', '').replaceAll('`', ''))
        .toList();
    expect(bullets, isNotEmpty, reason: '版本改动至少应有一条可见条目');

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
          accentColor: AppTheme.vermilion),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => AnnouncementDialog.show(
                context,
                announcement: announcement,
              ),
              child: const Text('打开公告'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开公告'));
    await tester.pumpAndSettle();

    expect(find.text('作者的话'), findsOneWidget);
    expect(find.byType(SimpleMarkdown), findsOneWidget);
    expect(find.text('版本改动'), findsOneWidget);
    expect(
      find.textContaining('感谢您使用文言文推荐系统', findRichText: true),
      findsOneWidget,
    );
    for (final bullet in bullets) {
      expect(
        find.textContaining(bullet, findRichText: true),
        findsOneWidget,
        reason: '版本改动条目应渲染：$bullet',
      );
    }
    // 正文渲染后不应残留 Markdown 标记
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(find.textContaining('##', findRichText: true), findsNothing);
    expect(find.text('知道了'), findsOneWidget);
  });
}
