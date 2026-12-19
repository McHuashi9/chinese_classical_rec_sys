import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/engine/translation_builder.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/annotated_text_builder.dart';

void main() {
  group('AnnotatedTextBuilder.build', () {
    final baseStyle = AppTheme.bodyReadingSize(ScreenSize.medium, 1.0);

    test('无标注 — 单个 TextSpan', () {
      final span = AnnotatedTextBuilder.build('纯文本', {}, baseStyle);
      expect(span.children!.length, 1);
      expect((span.children![0] as TextSpan).text, '纯文本');
    });

    test('有标注的 marker 获得 markerStyle', () {
      final span = AnnotatedTextBuilder.build('a〔1〕b', {1: '释义'}, baseStyle);
      final children = span.children!;
      expect(children.length, 3);
      expect((children[0] as TextSpan).text, 'a');
      expect((children[2] as TextSpan).text, 'b');

      final marker = children[1] as TextSpan;
      expect(marker.text, '〔1〕');
      expect(marker.style!.color, AppTheme.vermilion);
      expect(marker.style!.fontWeight, FontWeight.w600);
    });

    test('无对应 annotation 的 marker 用 baseStyle', () {
      final span = AnnotatedTextBuilder.build('〔1〕', {}, baseStyle);
      final marker = span.children![0] as TextSpan;
      expect(marker.text, '〔1〕');
      expect(marker.style!.color, isNot(AppTheme.vermilion));
    });

    test('多条标注', () {
      final span = AnnotatedTextBuilder.build(
        'a〔1〕b〔2〕c',
        {1: '一', 2: '二'},
        baseStyle,
      );
      expect(span.children!.length, 5);
      expect((span.children![0] as TextSpan).text, 'a');
      expect((span.children![1] as TextSpan).text, '〔1〕');
      expect((span.children![2] as TextSpan).text, 'b');
      expect((span.children![3] as TextSpan).text, '〔2〕');
      expect((span.children![4] as TextSpan).text, 'c');
    });

    test('尾部无文本', () {
      final span = AnnotatedTextBuilder.build('a〔1〕', {1: 'x'}, baseStyle);
      expect(span.children!.length, 2);
    });

    test('toPlainText 保持原文', () {
      final span = AnnotatedTextBuilder.build(
        '原文〔1〕内容', {1: '注'}, baseStyle,
      );
      expect(span.toPlainText(), '原文〔1〕内容');
    });

    group('译文样式（零宽字符标记）', () {
      const mark = TranslationBuilder.mark;

      test('标记内文本获得译文样式（浅色 stoneGreen 0.9x）', () {
        final span = AnnotatedTextBuilder.build(
          '原文段\n$mark译文段$mark',
          {},
          baseStyle,
        );
        final children = span.children!;
        expect(children.length, 2);
        expect((children[0] as TextSpan).text, '原文段\n');
        expect((children[0] as TextSpan).style, isNull);
        final transSpan = children[1] as TextSpan;
        expect(transSpan.text, '译文段');
        expect(transSpan.style!.color, AppTheme.stoneGreen);
        expect(
          transSpan.style!.fontSize,
          closeTo(baseStyle.fontSize! * 0.9, 0.001),
        );
      });

      test('深色模式用 darkInkSecondary', () {
        final span = AnnotatedTextBuilder.build(
          '$mark译文$mark',
          {},
          baseStyle,
          isDark: true,
        );
        final transSpan = span.children!.first as TextSpan;
        expect(transSpan.style!.color, AppTheme.darkInkSecondary);
      });

      test('标记字符本身不渲染', () {
        final span = AnnotatedTextBuilder.build(
          '$mark译$mark文',
          {},
          baseStyle,
        );
        expect(span.toPlainText(), '译文');
      });

      test('页尾无闭合标记：整段译文样式到结尾（容错）', () {
        final span = AnnotatedTextBuilder.build(
          '原文\n$mark未闭合译文',
          {},
          baseStyle,
        );
        final last = span.children!.last as TextSpan;
        expect(last.text, '未闭合译文');
        expect(last.style!.color, AppTheme.stoneGreen);
      });

      test('页首残留闭合标记忽略，后续正常', () {
        final span = AnnotatedTextBuilder.build(
          '$mark译$mark尾',
          {},
          baseStyle,
        );
        expect(span.toPlainText(), '译尾');
      });

      test('译文段内〔n〕不参与译文样式（原文段 marker 不受影响）', () {
        final span = AnnotatedTextBuilder.build(
          'a〔1〕b$mark译$mark',
          {1: '注'},
          baseStyle,
        );
        final marker = span.children![1] as TextSpan;
        expect(marker.text, '〔1〕');
        expect(marker.style!.color, AppTheme.vermilion);
      });
    });
  });

  group('AnnotatedTextBuilder.findAnnotationAtOffset', () {
    const page = '前文〔5〕后文';
    const annotations = {5: '注解'};

    test('在 marker 范围内返回编号', () {
      expect(
        AnnotatedTextBuilder.findAnnotationAtOffset(page, 2, annotations),
        5,
      );
      expect(
        AnnotatedTextBuilder.findAnnotationAtOffset(page, 4, annotations),
        5,
      );
    });

    test('在 marker 范围外返回 null', () {
      expect(
        AnnotatedTextBuilder.findAnnotationAtOffset(page, 0, annotations),
        isNull,
      );
      expect(
        AnnotatedTextBuilder.findAnnotationAtOffset(page, 6, annotations),
        isNull,
      );
    });

    test('无对应 annotation 的 marker 返回 null', () {
      expect(
        AnnotatedTextBuilder.findAnnotationAtOffset('〔3〕', 1, {}),
        isNull,
      );
    });
  });

  group('AnnotatedTextBuilder.markerSelection', () {
    const page = '前〔42〕后';

    test('已存在的 marker 返回正确 selection', () {
      final sel = AnnotatedTextBuilder.markerSelection(page, 42);
      expect(sel.baseOffset, 1);
      expect(sel.extentOffset, 5);
    });

    test('不存在的 marker 返回 collapsed(0)', () {
      final sel = AnnotatedTextBuilder.markerSelection(page, 99);
      expect(sel.baseOffset, 0);
      expect(sel.extentOffset, 0);
      expect(sel.isCollapsed, true);
    });

    test('多个 marker 中查找', () {
      final sel = AnnotatedTextBuilder.markerSelection('〔1〕〔2〕', 2);
      expect(sel.baseOffset, 3);
      expect(sel.extentOffset, 6);
    });

    test('译文零宽标记存在时 selection 返回渲染偏移（R3/R4）', () {
      const mark = TranslationBuilder.mark;
      const page = '原文$mark译文$mark〔5〕尾';
      final sel = AnnotatedTextBuilder.markerSelection(page, 5);
      expect(sel.baseOffset, 4);
      expect(sel.extentOffset, 7);
    });
  });

  group('AnnotatedTextBuilder 译文分页边界（R3/R4）', () {
    const mark = TranslationBuilder.mark;
    final baseStyle = AppTheme.bodyReadingSize(ScreenSize.medium, 1.0);

    test('paintedToRawOffset 跳过零宽标记', () {
      const page = '原文$mark译文$mark尾';
      expect(AnnotatedTextBuilder.paintedToRawOffset(page, 0), 0);
      expect(AnnotatedTextBuilder.paintedToRawOffset(page, 2), 2);
      expect(AnnotatedTextBuilder.paintedToRawOffset(page, 3), 4);
      expect(AnnotatedTextBuilder.paintedToRawOffset(page, 5), 7);
    });

    test('rawToPaintedOffset 扣除零宽标记', () {
      const page = '原文$mark译文$mark尾';
      expect(AnnotatedTextBuilder.rawToPaintedOffset(page, 0), 0);
      expect(AnnotatedTextBuilder.rawToPaintedOffset(page, 2), 2);
      expect(AnnotatedTextBuilder.rawToPaintedOffset(page, 4), 3);
      expect(AnnotatedTextBuilder.rawToPaintedOffset(page, 6), 4);
      expect(AnnotatedTextBuilder.rawToPaintedOffset(page, 7), 5);
    });

    test('translationActive=true 时页首无标记的续段仍为译文样式', () {
      final span = AnnotatedTextBuilder.build(
        '续译$mark原文',
        {},
        baseStyle,
        translationActive: true,
      );
      final children = span.children!;
      expect(children.length, 2);
      final trans = children[0] as TextSpan;
      expect(trans.text, '续译');
      expect(trans.style!.color, AppTheme.stoneGreen);
      final plain = children[1] as TextSpan;
      expect(plain.text, '原文');
      expect(plain.style, isNull);
    });

    test('translationActive=true 且页首为闭合标记时后续为原文样式', () {
      final span = AnnotatedTextBuilder.build(
        '$mark原文',
        {},
        baseStyle,
        translationActive: true,
      );
      expect(span.toPlainText(), '原文');
      expect((span.children!.single as TextSpan).style, isNull);
    });

    test('译文模式点击偏移可映射回原始页串（R3）', () {
      const page = '原文$mark译文〔5〕尾$mark后';
      // 渲染文本：原文译文〔5〕尾后；marker 前有 2 个零宽标记
      final rawMarkerStart = page.indexOf('〔5〕');
      final paintedStart =
          AnnotatedTextBuilder.rawToPaintedOffset(page, rawMarkerStart);
      expect(paintedStart, 4);
      final rawBack =
          AnnotatedTextBuilder.paintedToRawOffset(page, paintedStart);
      expect(rawBack, rawMarkerStart);
    });
  });
}
