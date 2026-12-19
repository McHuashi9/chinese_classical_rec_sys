/// 注释文本解析：把 `〔n〕内容` 原文标注串与单条注释释义拆成结构化数据。
///
/// 纯 Dart 解析，不依赖 Flutter；阅读页样式构建见 `widgets/annotated_text_builder.dart`。
class ParsedEntry {
  final String headword;
  final String content;

  const ParsedEntry({required this.headword, required this.content});
}

class AnnotationParser {
  static Map<int, String> parse(String raw) {
    if (raw.isEmpty) return {};
    final re = RegExp(r'〔(\d+)〕(.+?)(?=〔|$)', dotAll: true);
    final matches = re.allMatches(raw);
    return {for (final m in matches) int.parse(m[1]!): m[2]!.trim()};
  }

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

    return ParsedEntry(headword: '', content: entry);
  }

  static List<ParsedEntry> parseEntries(String entry) {
    final chunks = entry
        .split('\u3000')
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList();
    if (chunks.isEmpty) return const [];

    final results = <ParsedEntry>[];
    var pending = '';
    for (final chunk in chunks) {
      final parsed = parseEntry(chunk);
      if (parsed.headword.isNotEmpty) {
        if (pending.isNotEmpty) {
          if (results.isNotEmpty) {
            results[results.length - 1] = ParsedEntry(
              headword: results.last.headword,
              content: '${results.last.content}\u3000$pending',
            );
          } else {
            results.add(ParsedEntry(
              headword: parsed.headword,
              content: '$pending\u3000${parsed.content}',
            ));
          }
          pending = '';
        }
        results.add(parsed);
      } else if (results.isNotEmpty) {
        results[results.length - 1] = ParsedEntry(
          headword: results.last.headword,
          content: '${results.last.content}\u3000${parsed.content}',
        );
      } else {
        pending += '$chunk\u3000';
      }
    }
    if (pending.isNotEmpty && results.isNotEmpty) {
      results[results.length - 1] = ParsedEntry(
        headword: results.last.headword,
        content: '${results.last.content}\u3000$pending',
      );
    }
    if (results.isEmpty) {
      results.add(ParsedEntry(headword: '', content: chunks.join('\u3000')));
    }
    return results;
  }
}
