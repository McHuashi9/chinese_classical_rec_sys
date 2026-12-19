import 'package:flutter/painting.dart';
import 'package:chinese_classical_rec_sys/engine/translation_builder.dart';
import 'package:chinese_classical_rec_sys/state/reading_controller.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/annotated_text_builder.dart';

/// 构建视图侧分页器：按当前页面尺寸、字号档位、亮暗与主色把页源文本排版切页。
///
/// 排版样式与阅读页渲染共用 [AnnotatedTextBuilder] 与 [AppTheme.bodyReadingSize]，
/// 保证切页行高与渲染行高一致。
ReadingPaginator buildReadingPaginator({
  required double pageWidth,
  required double pageHeight,
  required ScreenSize screenSize,
  required double fontScale,
  required bool isDark,
  required Color accentColor,
}) {
  final bodyStyle = AppTheme.bodyReadingSize(screenSize, fontScale);
  return (content, annotations) {
    final tp = TextPainter(
      text: AnnotatedTextBuilder.build(
        content,
        annotations,
        bodyStyle,
        isDark: isDark,
        accentColor: accentColor,
      ),
      textDirection: TextDirection.ltr,
    );
    tp.layout(maxWidth: pageWidth);
    final lineMetrics = tp.computeLineMetrics();

    final lineHeight = (bodyStyle.fontSize ?? 16.0) * (bodyStyle.height ?? 1.8);
    final linesPerPage = (pageHeight / lineHeight).floor();
    if (linesPerPage <= 0 || lineMetrics.isEmpty) {
      return ReadingPagination(pages: [content]);
    }

    final (pages, rawStarts) =
        _splitIntoPages(tp, lineMetrics, linesPerPage, content);
    return ReadingPagination(
      pages: pages,
      pageStartsInTranslation:
          _computePageStartsInTranslation(content, rawStarts),
    );
  };
}

(List<String>, List<int>) _splitIntoPages(
  TextPainter tp,
  List<LineMetrics> lineMetrics,
  int linesPerPage,
  String content,
) {
  // 译文交错文本的零宽标记（\u200B）不参与排版（AnnotatedTextBuilder 仅作样式
  // 分隔符），TextPainter 返回的偏移是去标记后的“排版空间”；直接用它切含标记的
  // 原始字符串会逐页错位、末页截断。先把排版偏移映射回原始字符串偏移。
  final paintedToRaw = _buildPaintedOffsetMap(content);
  final result = <String>[];
  final rawStarts = <int>[];
  for (int startLine = 0; startLine < lineMetrics.length; startLine += linesPerPage) {
    final startOffset = startLine == 0
        ? 0
        : _getLineStartOffset(tp, lineMetrics, startLine);
    final rawStart = paintedToRaw[startOffset];
    final endLine = (startLine + linesPerPage - 1).clamp(0, lineMetrics.length - 1);
    final endOffset = tp.getPositionForOffset(
      Offset(tp.width, lineMetrics[endLine].baseline),
    ).offset;
    rawStarts.add(rawStart);
    result.add(
      content
          .substring(rawStart, paintedToRaw[endOffset])
          .trimRight(),
    );
  }
  return (result, rawStarts);
}

/// 排版偏移 → 原始字符串偏移映射：`map[p]` = 原始串中第 p 个排版字符的位置；
/// 末尾追加原始串总长（排版末尾边界 = 原始串末尾）。
/// 无标记文本（纯原文）时映射为恒等，行为不变。
List<int> _buildPaintedOffsetMap(String content) {
  final map = <int>[];
  for (int i = 0; i < content.length; i++) {
    if (content[i] == TranslationBuilder.mark) continue;
    map.add(i);
  }
  map.add(content.length);
  return map;
}

/// 计算每页原始起点是否处于译文段内部（起点前零宽标记数为奇数）。
List<bool> _computePageStartsInTranslation(
    String content, List<int> rawStarts) {
  final marks = <int>[];
  for (int i = 0; i < content.length; i++) {
    if (content[i] == TranslationBuilder.mark) marks.add(i);
  }
  return [
    for (final start in rawStarts)
      marks.where((m) => m < start).length.isOdd,
  ];
}

int _getLineStartOffset(
  TextPainter tp,
  List<LineMetrics> lineMetrics,
  int lineIndex,
) {
  if (lineIndex <= 0) return 0;
  final pos = tp.getPositionForOffset(
    Offset(0, lineMetrics[lineIndex].baseline),
  );
  return pos.offset;
}
