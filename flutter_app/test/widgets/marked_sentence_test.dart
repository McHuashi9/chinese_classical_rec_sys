import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/marked_sentence.dart';

/// 固定测试样式：高亮只能追加装饰，不得改动调用方传入的字号/字体/行高。
const TextStyle _style = TextStyle(
  fontSize: 16,
  height: 1.5,
  fontFamily: 'SourceHanSerifSC',
  color: Color(0xFF2C2416),
);

Future<void> _pump(
  WidgetTester tester, {
  required String text,
  required int markStart,
  required int markLen,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
        accentColor: AppTheme.vermilion),
    home: Scaffold(
      body: MarkedSentence(
        text: text,
        markStart: markStart,
        markLen: markLen,
        style: _style,
      ),
    ),
  ));
}

Text _textWidget(WidgetTester tester) => tester.widget<Text>(find.byType(Text));

/// 高亮路径下 `Text.rich` 的根 span 与三个子 span（前文 / 高亮 / 后文）。
TextSpan _richRoot(WidgetTester tester) =>
    _textWidget(tester).textSpan! as TextSpan;

List<TextSpan> _children(TextSpan root) =>
    root.children!.cast<TextSpan>().toList();

Color _accent(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(MarkedSentence))).colorScheme.primary;

void main() {
  testWidgets('目标词以强调色下划线高亮，前后文保持普通样式', (tester) async {
    const text = '项脊轩，旧南阁子也';
    await _pump(tester, text: text, markStart: 4, markLen: 1);

    final root = _richRoot(tester);
    expect(root.toPlainText(), text);
    final children = _children(root);
    expect(children.map((s) => s.text).toList(), ['项脊轩，', '旧', '南阁子也']);
    expect(children[0].style, isNull);
    expect(children[2].style, isNull);

    final accent = _accent(tester);
    final mark = children[1].style!;
    expect(mark.color, accent);
    expect(mark.decoration, TextDecoration.underline);
    expect(mark.decorationColor, accent);
    expect(mark.decorationThickness, 1.5);
    // 高亮只追加装饰，原字体/字号/行高保留
    expect(mark.fontFamily, _style.fontFamily);
    expect(mark.fontSize, _style.fontSize);
    expect(mark.height, _style.height);
    // 调用方传入的 style 挂在 Text/RichText 上，前文与后文继承它
    expect(_textWidget(tester).style, _style);
    final rich = tester.widget<RichText>(find.byType(RichText));
    expect(rich.text.style?.fontFamily, _style.fontFamily);
    expect(rich.text.style?.fontSize, _style.fontSize);
  });

  testWidgets('markLen 覆盖多个字时整段高亮', (tester) async {
    const text = '项脊轩，旧南阁子也';
    await _pump(tester, text: text, markStart: 4, markLen: 3);

    final children = _children(_richRoot(tester));
    expect(children.map((s) => s.text).toList(), ['项脊轩，', '旧南阁', '子也']);
    expect(children[1].style!.decoration, TextDecoration.underline);
    expect(children[1].style!.color, _accent(tester));
  });

  testWidgets('标记位于句首或句末均按区间切片高亮', (tester) async {
    const text = '项脊轩，旧南阁子也';
    await _pump(tester, text: text, markStart: 0, markLen: 2);
    var children = _children(_richRoot(tester));
    expect(children.map((s) => s.text).toList(), ['', '项脊', '轩，旧南阁子也']);
    expect(children[1].style!.decoration, TextDecoration.underline);

    await _pump(tester, text: text, markStart: 8, markLen: 1);
    children = _children(_richRoot(tester));
    expect(children.map((s) => s.text).toList(), ['项脊轩，旧南阁子', '也', '']);
    expect(children[1].style!.decoration, TextDecoration.underline);
  });

  testWidgets('markLen 越界或非正数时按剩余长度/至少一字收敛', (tester) async {
    const text = '项脊轩，旧南阁子也';

    // 超出句末：截到句末，不抛 RangeError
    await _pump(tester, text: text, markStart: 4, markLen: 99);
    var children = _children(_richRoot(tester));
    expect(children.map((s) => s.text).toList(), ['项脊轩，', '旧南阁子也', '']);
    expect(children[1].style!.decoration, TextDecoration.underline);

    // 非正长度：至少高亮 1 字
    await _pump(tester, text: text, markStart: 4, markLen: 0);
    children = _children(_richRoot(tester));
    expect(children.map((s) => s.text).toList(), ['项脊轩，', '旧', '南阁子也']);

    await _pump(tester, text: text, markStart: 4, markLen: -3);
    children = _children(_richRoot(tester));
    expect(children.map((s) => s.text).toList(), ['项脊轩，', '旧', '南阁子也']);
  });

  testWidgets('同一词多次出现只高亮 markStart/markLen 指定区间', (tester) async {
    const text = '旧南阁子，旧南阁子';
    await _pump(tester, text: text, markStart: 0, markLen: 2);

    final children = _children(_richRoot(tester));
    expect(children.map((s) => s.text).toList(), ['', '旧南', '阁子，旧南阁子']);
    expect(children[1].style!.decoration, TextDecoration.underline);
    expect(children[2].style, isNull);
  });

  testWidgets('markStart 非法时降级为纯文本且不抛异常', (tester) async {
    const text = '项脊轩，旧南阁子也';

    for (final markStart in [-1, -10, text.length, text.length + 5]) {
      await _pump(tester, text: text, markStart: markStart, markLen: 2);
      final widget = _textWidget(tester);
      expect(widget.data, text, reason: 'markStart=$markStart 应降级为纯文本');
      expect(widget.textSpan, isNull);
      expect(widget.style, _style);
    }
  });

  testWidgets('空串不渲染', (tester) async {
    await _pump(tester, text: '', markStart: 0, markLen: 1);

    expect(find.byType(MarkedSentence), findsOneWidget);
    expect(find.byType(Text), findsNothing);
  });
}
