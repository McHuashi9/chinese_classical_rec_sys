import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/simple_markdown.dart';

/// SimpleMarkdown 渲染契约：只覆盖当前支持的语法子集
/// （标题、段落、无序列表、行内加粗与代码），不支持的语法按普通文本输出。
Future<void> _pump(WidgetTester tester, String data) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
        accentColor: AppTheme.vermilion),
    home: Scaffold(body: SimpleMarkdown(data: data)),
  ));
}

ThemeData _theme(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(SimpleMarkdown)));

/// 按树序收集所有 `Text.rich` 的根 span（普通 `Text` 不含 textSpan）。
List<TextSpan> _richSpans(WidgetTester tester) => [
      for (final text in tester.widgetList<Text>(find.byType(Text)))
        if (text.textSpan is TextSpan) text.textSpan! as TextSpan,
    ];

TextSpan _spanWithText(WidgetTester tester, String plain) =>
    _richSpans(tester).firstWhere((s) => s.toPlainText() == plain);

void main() {
  testWidgets('空字符串与纯空白不渲染任何节点', (tester) async {
    await _pump(tester, '');
    expect(find.byType(Text), findsNothing);

    await _pump(tester, '\n\n   \n\t');
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('标题按级别渲染：H1 titleLarge、H2 强调色、H3+ titleSmall', (tester) async {
    await _pump(tester, '# 一级标题\n\n## 二级标题\n\n### 三级标题\n\n###### 六级标题');
    final theme = _theme(tester);

    expect(_spanWithText(tester, '一级标题').style, theme.textTheme.titleLarge);
    expect(
      _spanWithText(tester, '二级标题').style,
      theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary),
    );
    expect(_spanWithText(tester, '三级标题').style, theme.textTheme.titleSmall);
    expect(_spanWithText(tester, '六级标题').style, theme.textTheme.titleSmall);
    // 标题标记不进入可见文本
    expect(find.textContaining('#', findRichText: true), findsNothing);
  });

  testWidgets('段落逐行合并为一个文本块，空行分段', (tester) async {
    await _pump(tester, '第一行\n第二行\n\n第二段');
    final theme = _theme(tester);

    final spans = _richSpans(tester);
    expect(
      spans.map((s) => s.toPlainText()).toList(),
      ['第一行\n第二行', '第二段'],
    );
    for (final span in spans) {
      expect(span.style, theme.textTheme.bodyMedium?.copyWith(height: 1.6));
    }
  });

  testWidgets('无序列表支持 - 与 *，条目行内格式生效且标记不泄漏', (tester) async {
    await _pump(tester, '- 甲\n* 乙\n- **重点** 与 `logs/`');
    final theme = _theme(tester);

    expect(find.text('· '), findsNWidgets(3));
    final itemSpans = _richSpans(tester);
    expect(
      itemSpans.map((s) => s.toPlainText()).toList(),
      ['甲', '乙', '重点 与 logs/'],
    );
    for (final span in itemSpans) {
      expect(span.style, theme.textTheme.bodyMedium?.copyWith(height: 1.5));
    }
    final rich = itemSpans[2].children!.cast<TextSpan>().toList();
    expect(rich.map((s) => s.text).toList(), ['重点', ' 与 ', 'logs/']);
    expect(rich[0].style, const TextStyle(fontWeight: FontWeight.bold));
    expect(rich[1].style, isNull);
    expect(rich[2].style, const TextStyle(fontFamily: 'monospace'));
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(find.textContaining('`', findRichText: true), findsNothing);
  });

  testWidgets('标题、段落、列表按行块边界切分', (tester) async {
    await _pump(tester, '正文\n## 版本改动\n后文\n- 项1\n- 项2\n结尾');

    expect(
      _richSpans(tester).map((s) => s.toPlainText()).toList(),
      ['正文', '版本改动', '后文', '项1', '项2', '结尾'],
    );
    expect(find.text('· '), findsNWidgets(2));
  });

  testWidgets('行内加粗与行内代码按 span 渲染且不泄漏标记', (tester) async {
    await _pump(tester, '前 **加粗** 中 `logs/` 后');

    final root = _richSpans(tester).single;
    expect(root.toPlainText(), '前 加粗 中 logs/ 后');
    final children = root.children!.cast<TextSpan>().toList();
    expect(
      children.map((s) => s.text).toList(),
      ['前 ', '加粗', ' 中 ', 'logs/', ' 后'],
    );
    expect(children[1].style, const TextStyle(fontWeight: FontWeight.bold));
    expect(children[3].style, const TextStyle(fontFamily: 'monospace'));
    expect(children[0].style, isNull);
    expect(children[2].style, isNull);
    expect(children[4].style, isNull);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(find.textContaining('`', findRichText: true), findsNothing);
  });

  testWidgets('标题内行内格式可用：强调色根样式下加粗/代码各自生效', (tester) async {
    await _pump(tester, '## 版本 **改动** 与 `logs/`');
    final theme = _theme(tester);
    final root = _richSpans(tester).single;

    expect(
      root.style,
      theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary),
    );
    final children = root.children!.cast<TextSpan>().toList();
    expect(children.map((s) => s.text).toList(), ['版本 ', '改动', ' 与 ', 'logs/']);
    expect(children[1].style, const TextStyle(fontWeight: FontWeight.bold));
    expect(children[3].style, const TextStyle(fontFamily: 'monospace'));
  });

  testWidgets('未闭合标记与不支持的语法按普通文本渲染', (tester) async {
    await _pump(tester, '**未闭合 与 `未闭合');
    var root = _richSpans(tester).single;
    expect(root.toPlainText(), '**未闭合 与 `未闭合');
    expect(root.children!.cast<TextSpan>().single.style, isNull);

    await _pump(tester, '1. 有序列表\n[链接](https://example.com)\n| 表 | 格 |');
    root = _richSpans(tester).single;
    expect(
      root.toPlainText(),
      '1. 有序列表\n[链接](https://example.com)\n| 表 | 格 |',
    );
  });
}
