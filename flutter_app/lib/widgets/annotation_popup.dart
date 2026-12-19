import 'package:flutter/material.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/engine/annotation_parser.dart';

/// 阅读页注释浮层：展示单条或多条注释的词头、编号与正文。
///
/// [text] 先按 [AnnotationParser.parseEntries] 拆分：单条带词头时标题显示词头，
/// 多条逐条展示；无词头时单条标题降级为 `注释 [n]`。正文可选中复制，内容超出
/// 遮罩高度 60% 时在浮层内滚动；浮层宽度上限 480，位置以 [markerCenterGlobal]
/// 为锚点并夹在遮罩边距内。
class AnnotationPopup extends StatelessWidget {
  /// 注释编号，仅用于标题展示（`〔n〕` 或 `注释 [n]`）。
  final int number;

  /// 注释原文；词头与正文的拆分规则由 [AnnotationParser] 决定。
  final String text;

  /// 关闭按钮或点击遮罩外部时的回调；直接移除 [OverlayEntry] 不触发本回调。
  final VoidCallback onDismiss;

  /// 字号缩放系数：正文按 [AppTheme.bodyReadingSize] 与 [fontScale] 计算，附属标签同步缩放。
  final double fontScale;

  /// 触发注释的标记在全局逻辑坐标中的锚点（通常为标记矩形底边中心），只参与定位。
  final Offset markerCenterGlobal;

  const AnnotationPopup({
    super.key,
    required this.number,
    required this.text,
    required this.onDismiss,
    required this.fontScale,
    required this.markerCenterGlobal,
  });

  @override
  Widget build(BuildContext context) {
    final bgColor = context.appColors.cardBg;
    final textColor = context.appColors.ink;
    final secondaryColor = context.appColors.inkSecondary;
    final accentColor = context.accent;
    final screenSize =
        AppTheme.screenSizeForWidth(MediaQuery.sizeOf(context).width);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final entries = AnnotationParser.parseEntries(text);
    final single = entries.length == 1 ? entries.single : null;
    final headword =
        single != null && single.headword.isNotEmpty ? single.headword : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final overlayWidth = constraints.maxWidth;
        final overlayHeight = constraints.maxHeight;
        const maxPopupWidth = 480.0;
        const margin = 16.0;
        final popupWidth = overlayWidth < maxPopupWidth + margin * 2
            ? overlayWidth - margin * 2
            : maxPopupWidth;

        double left = markerCenterGlobal.dx - popupWidth / 2;
        left = left.clamp(margin, overlayWidth - popupWidth - margin);

        final bodyFontSize =
            AppTheme.bodyReadingSize(screenSize, fontScale).fontSize ?? 16;
        final lineCount = (text.length / 30).ceil().clamp(1, 200);
        final estimatedHeight = (lineCount * bodyFontSize * 1.7 + 80)
            .clamp(120.0, screenHeight * 0.6);

        double top = markerCenterGlobal.dy + 4;
        if (top + estimatedHeight + margin > overlayHeight) {
          top = markerCenterGlobal.dy - 4 - estimatedHeight;
        }
        top = top.clamp(margin, overlayHeight - margin - 60);

        return Stack(
          children: [
            GestureDetector(
              onTap: onDismiss,
              child: Container(
                  width: overlayWidth,
                  height: overlayHeight,
                  // 合法例外：透明用于点击外部关闭的遮罩。
                  color: Colors.transparent),
            ),
            Positioned(
              left: left,
              top: top,
              width: popupWidth,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: overlayHeight * 0.6),
                child: Material(
                  elevation: 12,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: bgColor,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: accentColor.withAlpha(60),
                        width: 1,
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (headword != null)
                                Expanded(
                                  child: Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          headword,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: bodyFontSize,
                                            fontWeight: FontWeight.w600,
                                            color: accentColor,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        '〔$number〕',
                                        // 编号小标是注释的局部语义尺寸（11px 基准），
                                        // 随 fontScale 缩放，不另立 textTheme 层级。
                                        style: TextStyle(
                                          fontSize: 11 * fontScale,
                                          color: secondaryColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                Text(
                                  '注释 [$number]',
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(color: accentColor),
                                ),
                              const SizedBox(width: 8),
                              GestureDetector(
                                onTap: onDismiss,
                                child: Icon(
                                  Icons.close,
                                  size: 18 * fontScale,
                                  color: secondaryColor,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          if (single != null)
                            SelectableText(
                              single.content.isNotEmpty ? single.content : text,
                              style: TextStyle(
                                fontFamily: AppTheme.fontBody,
                                fontSize: bodyFontSize,
                                height: 1.7,
                                color: textColor,
                              ),
                            )
                          else
                            for (final entry in entries)
                              Padding(
                                padding: EdgeInsets.only(
                                    bottom: entry == entries.last ? 0 : 12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (entry.headword.isNotEmpty)
                                      Text(
                                        entry.headword,
                                        // 多条注释时词头相对正文略小（0.92×），随正文字号缩放。
                                        style: TextStyle(
                                          fontSize: bodyFontSize * 0.92,
                                          fontWeight: FontWeight.w600,
                                          color: accentColor,
                                        ),
                                      ),
                                    SelectableText(
                                      entry.content.isNotEmpty
                                          ? entry.content
                                          : text,
                                      style: TextStyle(
                                        fontFamily: AppTheme.fontBody,
                                        fontSize: bodyFontSize,
                                        height: 1.7,
                                        color: textColor,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 向最近的 [Overlay] 插入注释浮层并返回其 [OverlayEntry]。
  ///
  /// 用户点关闭按钮或遮罩外部时，浮层自行移除 entry 并调用一次 [onDismissed]；
  /// 调用方在宿主销毁或切页时可直接 `entry.remove()`，此时不会收到 [onDismissed]，
  /// 需自行清理引用。entry 不得在宿主 Overlay 销毁后继续持有或操作。
  static OverlayEntry show(
    BuildContext context,
    int number,
    String text, {
    VoidCallback? onDismissed,
    required double fontScale,
    required Offset markerCenterGlobal,
  }) {
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => AnnotationPopup(
        number: number,
        text: text,
        onDismiss: () {
          entry.remove();
          onDismissed?.call();
        },
        fontScale: fontScale,
        markerCenterGlobal: markerCenterGlobal,
      ),
    );
    Overlay.of(context).insert(entry);
    return entry;
  }
}
