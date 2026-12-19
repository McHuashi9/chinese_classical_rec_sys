/// 注释文本解析：把 `〔n〕内容` 原文标注串与单条注释释义拆成结构化数据。
///
/// 纯 Dart 解析，不依赖 Flutter；阅读页样式构建见 `widgets/annotated_text_builder.dart`。
class ParsedEntry {
  /// 词头；无词头格式时为空的 `''`。
  final String headword;

  /// 释义正文（已去除首尾空白）。
  final String content;

  const ParsedEntry({required this.headword, required this.content});
}

/// 注释原文解析入口：把标注串拆成编号映射或词头/正文条目。
class AnnotationParser {
  /// 把 `〔n〕内容` 原文标注串解析为 编号 → 释义 映射。
  ///
  /// 释义截到下一个条目标记（`〔n〕`）或串尾并去除首尾空白；`注〔n〕` 这类行内交叉
  /// 引用不算条目标记，保留在释义内且不覆盖被引用编号。没有条目标记的文本被忽略；
  /// 空串返回空 map。
  static Map<int, String> parse(String raw) {
    if (raw.isEmpty) return {};
    final re = RegExp(r'(?<!注)〔(\d+)〕(.+?)(?=(?<!注)〔|$)', dotAll: true);
    final matches = re.allMatches(raw);
    return {for (final m in matches) int.parse(m[1]!): m[2]!.trim()};
  }

  /// 解析单条注释的词头与正文：先匹配语文课本 `[词]内容`，再匹配古文观止 `词：内容`。
  ///
  /// 两种格式都不匹配或词头为空时，`headword` 为空串、`content` 保留整段原文并去除
  /// 首尾空白。
  static ParsedEntry parseEntry(String entry) {
    final textbookRe = RegExp(r'^\[(.+?)\](.*)');
    final textbookMatch = textbookRe.firstMatch(entry);
    if (textbookMatch != null) {
      final word = textbookMatch.group(1)!.trim();
      if (word.isNotEmpty) {
        return ParsedEntry(
          headword: word,
          content: textbookMatch.group(2)!.trim(),
        );
      }
    }

    final anthologyRe = RegExp(r'^(.+?)：(.+)');
    final anthologyMatch = anthologyRe.firstMatch(entry);
    if (anthologyMatch != null) {
      final word = anthologyMatch.group(1)!.trim();
      if (word.isNotEmpty) {
        return ParsedEntry(
          headword: word,
          content: anthologyMatch.group(2)!.trim(),
        );
      }
    }

    return ParsedEntry(headword: '', content: entry.trim());
  }

  /// 按全角空格（`\u3000`）切分一条注释并合并无词头续段。
  ///
  /// 带词头的片段开启新条目；首个带词头片段之前的无词头片段只并入该条正文（只产生
  /// 一条记录），其余无词头片段并入上一条；片段间以单个全角空格连接。整段都无词头
  /// 时归为一条 `headword` 为空、`content` 为合并原文的记录；空串或纯空白返回空列表。
  static List<ParsedEntry> parseEntries(String entry) {
    final chunks = entry
        .split('\u3000')
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList();
    if (chunks.isEmpty) return const [];

    final results = <ParsedEntry>[];
    final leading = <String>[];
    for (final chunk in chunks) {
      final parsed = parseEntry(chunk);
      if (parsed.headword.isNotEmpty) {
        final content = [
          if (leading.isNotEmpty) leading.join('\u3000'),
          if (parsed.content.isNotEmpty) parsed.content,
        ].join('\u3000');
        results.add(ParsedEntry(headword: parsed.headword, content: content));
        leading.clear();
      } else if (results.isNotEmpty) {
        results[results.length - 1] = ParsedEntry(
          headword: results.last.headword,
          content: '${results.last.content}\u3000${parsed.content}',
        );
      } else {
        leading.add(chunk);
      }
    }
    if (results.isEmpty) {
      results.add(ParsedEntry(headword: '', content: chunks.join('\u3000')));
    }
    return results;
  }
}
