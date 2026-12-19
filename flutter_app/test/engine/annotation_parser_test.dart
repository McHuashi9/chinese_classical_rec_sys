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

    test('行内交叉引用 注〔n〕 不截断释义也不覆盖被引用编号', () {
      final result = AnnotationParser.parse('〔1〕甲。见注〔3〕。〔2〕乙');
      expect(result, {1: '甲。见注〔3〕。', 2: '乙'});
    });

    test('真实注释：与于襄阳书 注1 自引 注〔1〕 不截断', () {
      const raw = '〔1〕将仕郎：官名，唐代的文职散官。　守：唐代品级较低的人担任较高的官叫守。　国子：见前韩愈《进学解》注〔1〕。\n'
          '〔2〕尚书：官名，这里指于襄阳。　阁下：对人的尊称，常用于书信中。';
      final result = AnnotationParser.parse(raw);
      expect(result.keys, unorderedEquals([1, 2]));
      expect(
        result[1],
        '将仕郎：官名，唐代的文职散官。　守：唐代品级较低的人担任较高的官叫守。　国子：见前韩愈《进学解》注〔1〕。',
      );
      expect(result[2], '尚书：官名，这里指于襄阳。　阁下：对人的尊称，常用于书信中。');
    });

    test('真实注释：展禽论祀爰居 注22 行内引用 注〔3〕 不覆盖注3', () {
      const raw = '〔1〕“海鸟”二句：据《左传》。\n'
          '〔3〕展禽：名获，字禽，谥惠，因居柳下，又称柳下惠、柳下季。鲁大夫。\n'
          '〔22〕稷：即弃，见注〔3〕。　山死：死于山野。\n'
          '〔23〕文王：周文王姬昌，武王之父。';
      final result = AnnotationParser.parse(raw);
      expect(result.keys, unorderedEquals([1, 3, 22, 23]));
      expect(result[3], '展禽：名获，字禽，谥惠，因居柳下，又称柳下惠、柳下季。鲁大夫。');
      expect(result[22], '稷：即弃，见注〔3〕。　山死：死于山野。');
      expect(result[23], '文王：周文王姬昌，武王之父。');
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

    test('fallback 去除首尾空白', () {
      final entry = AnnotationParser.parseEntry('  无格式内容  ');
      expect(entry.headword, '');
      expect(entry.content, '无格式内容');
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

    test('首段无词头后接带词头：只产生一条且无双全角空格', () {
      final result = AnnotationParser.parseEntries('前言　[词]释义');
      expect(result.length, 1);
      expect(result.single.headword, '词');
      expect(result.single.content, '前言　释义');
      expect(result.single.content.contains('　　'), isFalse);
    });

    test('首段无词头后接多条：leading 只并入首条', () {
      final result =
          AnnotationParser.parseEntries('前言　[甲]甲义　续段　[乙]乙义　尾段');
      expect(result.map((e) => e.headword), ['甲', '乙']);
      expect(result[0].content, '前言　甲义　续段');
      expect(result[1].content, '乙义　尾段');
      for (final e in result) {
        expect(e.content.contains('　　'), isFalse);
      }
    });

    test('多段 leading 以单个全角空格拼接后并入首条', () {
      final result = AnnotationParser.parseEntries('前甲　前乙　[词]释义');
      expect(result.length, 1);
      expect(result.single.headword, '词');
      expect(result.single.content, '前甲　前乙　释义');
      expect(result.single.content.contains('　　'), isFalse);
    });

    test('真实注释：周郑交质 注17 首段无词头不重复条目', () {
      const raw = '：浅水中长的植物，即浮萍。　蘩：白蒿。　蕴藻：聚集而生的水草。　菜：此指野菜。';
      final result = AnnotationParser.parseEntries(raw);
      expect(result.map((e) => e.headword), ['蘩', '蕴藻', '菜']);
      expect(result[0].content, '：浅水中长的植物，即浮萍。　白蒿。');
      expect(result[1].content, '聚集而生的水草。');
      expect(result[2].content, '此指野菜。');
      for (final e in result) {
        expect(e.content.contains('　　'), isFalse);
      }
    });

    test('真实注释：庄辛论幸臣 注16 首段无词头不重复条目', () {
      const raw = '：同“菱”。　衡：荇，一种水草。';
      final result = AnnotationParser.parseEntries(raw);
      expect(result.length, 1);
      expect(result.single.headword, '衡');
      expect(result.single.content, '：同“菱”。　荇，一种水草。');
      expect(result.single.content.contains('　　'), isFalse);
    });

    test('全无词头多段保留单条与单个全角空格', () {
      final result = AnnotationParser.parseEntries('前段一　前段二');
      expect(result.length, 1);
      expect(result.single.headword, '');
      expect(result.single.content, '前段一　前段二');
    });
  });
}
