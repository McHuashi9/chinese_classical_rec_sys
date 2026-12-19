import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/engine/annotation_parser.dart';

void main() {
  group('AnnotationParser.parse', () {
    test('空字符串返回空 map', () {
      expect(AnnotationParser.parse(''), {});
    });

    test('单条注解', () {
      expect(AnnotationParser.parse('〔1〕hello'), {1: 'hello'});
    });

    test('多条注解', () {
      final result = AnnotationParser.parse('〔1〕hello〔2〕world');
      expect(result, {1: 'hello', 2: 'world'});
    });

    test('带换行', () {
      const raw = '〔1〕第一行内容\n〔2〕第二行内容';
      expect(AnnotationParser.parse(raw), {
        1: '第一行内容',
        2: '第二行内容',
      });
    });

    test('注解后有尾部文本', () {
      final result = AnnotationParser.parse('〔1〕内容 后续补充');
      expect(result, {1: '内容 后续补充'});
    });

    test('数字编号正确解析', () {
      final result = AnnotationParser.parse('〔12〕十二〔123〕一百二十三');
      expect(result, {12: '十二', 123: '一百二十三'});
    });
  });

  group('AnnotationParser.parseEntry', () {
    test('语文课本格式 [word]内容', () {
      final entry = AnnotationParser.parseEntry('[字]释义内容');
      expect(entry.headword, '字');
      expect(entry.content, '释义内容');
    });

    test('古文观止格式 word：内容', () {
      final entry = AnnotationParser.parseEntry('字：释义内容');
      expect(entry.headword, '字');
      expect(entry.content, '释义内容');
    });

    test('fallback — 无匹配格式', () {
      final entry = AnnotationParser.parseEntry('无格式内容');
      expect(entry.headword, '');
      expect(entry.content, '无格式内容');
    });

    test('空方括号回退到 anthology 格式', () {
      final entry = AnnotationParser.parseEntry('[]内容');
      expect(entry.headword, '');
      expect(entry.content, '[]内容');
    });

    test('纯冒号开头回退', () {
      final entry = AnnotationParser.parseEntry('：内容');
      expect(entry.headword, '');
      expect(entry.content, '：内容');
    });

    test('空字符串', () {
      final entry = AnnotationParser.parseEntry('');
      expect(entry.headword, '');
      expect(entry.content, '');
    });
  });

  group('AnnotationParser.parseEntries', () {
    test('单条（无全角空格）— 与 parseEntry 一致', () {
      final result = AnnotationParser.parseEntries('字：释义内容');
      expect(result.length, 1);
      expect(result.single.headword, '字');
      expect(result.single.content, '释义内容');
    });

    test('语文课本格式多段', () {
      final result = AnnotationParser.parseEntries('[屠]屠户。\u3000[狼]狼犬。');
      expect(result.length, 2);
      expect(result[0].headword, '屠');
      expect(result[1].headword, '狼');
      expect(result[1].content, '狼犬。');
    });

    test('古文观止格式多词条', () {
      final result = AnnotationParser.parseEntries(
          '王：周襄王。\u3000宰孔：名孔，宰是官名。\u3000齐侯：齐桓公。');
      expect(result.length, 3);
      expect(result[0].headword, '王');
      expect(result[1].headword, '宰孔');
      expect(result[2].headword, '齐侯');
    });

    test('词头含注音括号', () {
      final result = AnnotationParser.parseEntries('乘堙（yīn因）：登上土堆。');
      expect(result.length, 1);
      expect(result[0].headword, '乘堙（yīn因）');
    });

    test('词头含顿号', () {
      final result =
          AnnotationParser.parseEntries('文、武：周文王与周武王。');
      expect(result.single.headword, '文、武');
    });

    test('无词头续段并入前一条', () {
      final result = AnnotationParser.parseEntries(
          '申：国名\u3000姜姓\u3000国土在今河南南阳市。');
      expect(result.length, 1);
      expect(result.single.headword, '申');
      expect(result.single.content, '国名　姜姓　国土在今河南南阳市。');
    });

    test('逗号式词头段并入前一条', () {
      final result = AnnotationParser.parseEntries(
          '贰于虢：指偏信虢公。\u3000虢，指西虢公，仕于周。');
      expect(result.length, 1);
      expect(result.single.headword, '贰于虢');
      expect(result.single.content, '指偏信虢公。　虢，指西虢公，仕于周。');
    });

    test('空字符串', () {
      expect(AnnotationParser.parseEntries(''), isEmpty);
    });

    test('整段无格式', () {
      final result = AnnotationParser.parseEntries('无格式内容');
      expect(result.length, 1);
      expect(result.single.headword, '');
      expect(result.single.content, '无格式内容');
    });
  });
}
