import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/reading_paginator.dart';

void main() {
  group('buildReadingPaginator（真实排版）', () {
    const mark = '\u200B';

    testWidgets('跨页译文段：页首译文状态序列与页切割正确', (tester) async {
      // 每行一个短段，译文标记放在行尾，使“页首是否处于译文段”只由跨行标记决定：
      // 页 0 从原文开始，页 1 从译文开始，页 2 回到原文，页 3 再次从译文开始。
      const content = '原文一$mark\n'
          '译文一\n'
          '译文二\n'
          '译文三$mark\n'
          '原文二\n'
          '原文三$mark\n'
          '译文四\n'
          '译文五$mark';
      final paginator = buildReadingPaginator(
        pageWidth: 400,
        pageHeight: 60, // 行高 16 * 1.8 = 28.8 → 每页 2 行
        screenSize: ScreenSize.medium,
        fontScale: 1.0,
        isDark: false,
        accentColor: AppTheme.vermilion,
      );

      final result = paginator(content, const {});

      expect(result.pages.length, 4);
      expect(result.pages, [
        '原文一$mark\n译文一',
        '译文二\n译文三$mark',
        '原文二\n原文三$mark',
        '译文四\n译文五$mark',
      ]);
      expect(result.pageStartsInTranslation, [false, true, false, true]);
      // 页间用换行拼回后覆盖全部原文/译文与零宽标记（页界恰好落在行尾换行处）。
      expect(result.pages.join('\n'), content);
    });

    testWidgets('页高不足一行：单页兜底且不给出页首译文状态', (tester) async {
      const content = '原文一$mark\n译文一';
      final paginator = buildReadingPaginator(
        pageWidth: 400,
        pageHeight: 10, // < 28.8 → linesPerPage = 0
        screenSize: ScreenSize.medium,
        fontScale: 1.0,
        isDark: false,
        accentColor: AppTheme.vermilion,
      );

      final result = paginator(content, const {});
      expect(result.pages, [content]);
      expect(result.pageStartsInTranslation, isNull,
          reason: '单页兜底未重新切页，状态层沿用旧页首状态');
    });
  });
}
