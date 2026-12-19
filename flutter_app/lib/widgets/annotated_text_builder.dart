import 'package:flutter/material.dart';
import 'package:chinese_classical_rec_sys/engine/translation_builder.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';

/// 阅读页富文本样式构建：把页文本、注释表与译文零宽标记转成 [TextSpan]，
/// 并提供点击命中、选区与偏移映射所需的纯计算。
class AnnotatedTextBuilder {
  /// 构建一页的富文本 [TextSpan]。
  ///
  /// `〔n〕` 标记在 [annotations] 中有对应项时套强调色标记样式，否则保持 [baseStyle]；
  /// 译文零宽标记包裹的文本套译文样式，标记字符本身不进入输出。
  /// [isDark] 与 [accentColor] 只影响派生样式，[baseStyle] 决定正文字号与颜色；
  /// 不修改入参。
  static TextSpan build(
    String pageContent,
    Map<int, String> annotations,
    TextStyle baseStyle, {
    bool isDark = false,
    Color accentColor = AppTheme.vermilion,
    bool translationActive = false,
  }) {
    // 注释标号与译文相对正文的局部比例：标号 0.75×、译文 0.9×。
    final markerStyle = baseStyle.copyWith(
      color: accentColor,
      fontSize: baseStyle.fontSize != null ? baseStyle.fontSize! * 0.75 : null,
      fontWeight: FontWeight.w600,
    );
    final translationStyle = baseStyle.copyWith(
      color: isDark ? AppColors.dark.inkSecondary : AppColors.light.success,
      fontSize: baseStyle.fontSize != null ? baseStyle.fontSize! * 0.9 : null,
    );
    final spans = <InlineSpan>[];
    final re = RegExp(r'〔(\d+)〕');
    int lastEnd = 0;
    for (final match in re.allMatches(pageContent)) {
      if (match.start > lastEnd) {
        spans.addAll(_buildPlainSpans(
            pageContent.substring(lastEnd, match.start), translationStyle,
            initialTranslationActive: translationActive));
      }
      final num = int.parse(match.group(1)!);
      spans.add(TextSpan(
        text: match.group(0),
        style: annotations.containsKey(num) ? markerStyle : baseStyle,
      ));
      lastEnd = match.end;
    }
    if (lastEnd < pageContent.length) {
      spans.addAll(_buildPlainSpans(
          pageContent.substring(lastEnd), translationStyle,
          initialTranslationActive: translationActive));
      lastEnd = pageContent.length;
    }
    return TextSpan(style: baseStyle, children: spans);
  }

  /// 解析零宽字符标记（`\u200B` 成对包裹译文段）：
  /// 标记内文本赋译文样式，标记字符本身不渲染；
  /// 页尾无闭合标记 → 整段按译文样式到结尾；页首残留闭合标记 → 忽略。
  static List<InlineSpan> _buildPlainSpans(
      String text, TextStyle translationStyle,
      {bool initialTranslationActive = false}) {
    if (!text.contains(TranslationBuilder.mark)) {
      return [
        TextSpan(
            text: text,
            style: initialTranslationActive ? translationStyle : null)
      ];
    }
    final spans = <InlineSpan>[];
    final re = RegExp(TranslationBuilder.mark);
    var inTranslation = initialTranslationActive;
    var lastEnd = 0;
    for (final match in re.allMatches(text)) {
      if (match.start > lastEnd) {
        spans.add(TextSpan(
          text: text.substring(lastEnd, match.start),
          style: inTranslation ? translationStyle : null,
        ));
      }
      inTranslation = !inTranslation;
      lastEnd = match.end;
    }
    if (lastEnd < text.length) {
      spans.add(TextSpan(
        text: text.substring(lastEnd),
        style: inTranslation ? translationStyle : null,
      ));
    }
    return spans;
  }

  /// 按原始页串（含 `〔n〕` 标记）的 [offset] 查找命中的注释编号。
  ///
  /// 偏移不在任何 `〔n〕` 标记范围内，或该编号不在 [annotations] 中时返回 null。
  static int? findAnnotationAtOffset(
    String pageContent,
    int offset,
    Map<int, String> annotations,
  ) {
    final re = RegExp(r'〔(\d+)〕');
    for (final match in re.allMatches(pageContent)) {
      if (offset >= match.start && offset < match.end) {
        final num = int.parse(match.group(1)!);
        if (annotations.containsKey(num)) return num;
      }
    }
    return null;
  }

  /// 渲染偏移 → 原始页串偏移：译文零宽标记不参与排版，需跳过。
  static int paintedToRawOffset(String pageContent, int paintedOffset) {
    var raw = 0;
    var painted = 0;
    while (raw < pageContent.length && painted < paintedOffset) {
      if (pageContent[raw] != TranslationBuilder.mark) painted++;
      raw++;
    }
    return raw;
  }

  /// 原始页串偏移 → 渲染偏移：译文零宽标记不参与排版，需扣除。
  static int rawToPaintedOffset(String pageContent, int rawOffset) {
    var painted = 0;
    for (var i = 0; i < rawOffset && i < pageContent.length; i++) {
      if (pageContent[i] != TranslationBuilder.mark) painted++;
    }
    return painted;
  }

  /// 返回编号 [number] 的首个 `〔n〕` 标记在渲染空间（去掉译文零宽标记）的选区。
  ///
  /// 页内无该编号标记时返回 offset 为 0 的折叠选区。
  static TextSelection markerSelection(String pageContent, int number) {
    final re = RegExp(r'〔(\d+)〕');
    for (final match in re.allMatches(pageContent)) {
      if (int.parse(match.group(1)!) == number) {
        return TextSelection(
          baseOffset: rawToPaintedOffset(pageContent, match.start),
          extentOffset: rawToPaintedOffset(pageContent, match.end),
        );
      }
    }
    return const TextSelection.collapsed(offset: 0);
  }
}
