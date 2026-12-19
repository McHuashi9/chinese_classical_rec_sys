import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:chinese_classical_rec_sys/models/reading_view_data.dart';
import 'package:chinese_classical_rec_sys/models/text.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/reading_frame.dart';

void main() {
  Widget wrap(ReadingViewData data, SettingsController settings,
      {VoidCallback? onStartQuiz, ThemeData? theme}) {
    return MaterialApp(
      theme: theme,
      home: ChangeNotifierProvider<SettingsController>.value(
        value: settings,
        child: Scaffold(
          body: ReadingFrame(
            viewData: data,
            onStartQuiz: onStartQuiz,
          ),
        ),
      ),
    );
  }

  ReadingViewData buildViewData({
    required bool showTranslation,
    required VoidCallback onToggle,
    required void Function(int, int) onPaginate,
    int charCount = 0,
    int elapsedSeconds = 0,
    List<int> pendingReadTextIds = const [],
    VoidCallback? onComplete,
    List<String> pages = const ['第一页原文内容', '第二页原文内容'],
    Map<int, String> annotations = const {},
  }) {
    return ReadingViewData(
      text: ChineseText(
        id: 1,
        title: '测试',
        author: 'a',
        dynasty: '唐',
        content: '原文内容\n\n第二段原文内容',
        charCount: charCount,
      ),
      pages: pages,
      currentPage: 0,
      totalPages: 2,
      formattedTime: '00:00',
      isDark: false,
      elapsedSeconds: elapsedSeconds,
      alreadyTracked: false,
      annotations: annotations,
      showTranslation: showTranslation,
      pendingReadTextIds: pendingReadTextIds,
      onToggleTranslation: onToggle,
      onPaginate: onPaginate,
      onNextPage: () {},
      onPrevPage: () {},
      onComplete: onComplete ?? () {},
      onAbandon: () {},
      onExit: () {},
    );
  }

  testWidgets('切换 showTranslation 后触发重新分页（pages 非空也要分页）', (tester) async {
    final settings = SettingsController();
    var showTranslation = false;
    var paginateCount = 0;

    Widget rebuild() => wrap(
          buildViewData(
            showTranslation: showTranslation,
            onToggle: () => showTranslation = !showTranslation,
            onPaginate: (w, h) => paginateCount++,
          ),
          settings,
        );

    await tester.pumpWidget(rebuild());
    await tester.pump();
    final before = paginateCount;

    showTranslation = true;
    await tester.pumpWidget(rebuild());
    await tester.pump();
    expect(paginateCount, greaterThan(before));
  });

  testWidgets('未切换时 viewData 重建不重复分页', (tester) async {
    final settings = SettingsController();
    var paginateCount = 0;

    final data = buildViewData(
      showTranslation: false,
      onToggle: () {},
      onPaginate: (w, h) => paginateCount++,
    );

    await tester.pumpWidget(wrap(data, settings));
    await tester.pump();
    final afterFirst = paginateCount;
    expect(afterFirst, greaterThan(0));

    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) => paginateCount++,
      ),
      settings,
    ));
    await tester.pump();
    expect(paginateCount, afterFirst);
  });

  testWidgets('fontScale 变化触发重新分页', (tester) async {
    final settings = SettingsController();
    var paginateCount = 0;

    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) => paginateCount++,
      ),
      settings,
    ));
    await tester.pump();
    final before = paginateCount;

    settings.setFontScale(1.25);
    await tester.pump();
    expect(paginateCount, greaterThan(before));
  });

  testWidgets('短文完成按钮按动态阈值启用和倒计时', (tester) async {
    final settings = SettingsController();
    // charCount=50 -> T_min = 50 / 150 * 60 = 20s
    var completed = false;

    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) {},
        charCount: 50,
        elapsedSeconds: 19,
        onComplete: () => completed = true,
      ),
      settings,
    ));
    await tester.pump();

    expect(find.text('1s'), findsOneWidget);
    expect(find.text('完成'), findsNothing);

    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) {},
        charCount: 50,
        elapsedSeconds: 20,
        onComplete: () => completed = true,
      ),
      settings,
    ));
    await tester.pump();

    expect(find.text('完成'), findsOneWidget);
    await tester.tap(find.text('完成'));
    expect(completed, isTrue);
  });

  testWidgets('长文完成按钮在 30s 时仍按动态阈值禁用', (tester) async {
    final settings = SettingsController();
    // charCount=1000 -> T_min = 1000 / 150 * 60 = 400s
    var completed = false;

    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) {},
        charCount: 1000,
        elapsedSeconds: 30,
        onComplete: () => completed = true,
      ),
      settings,
    ));
    await tester.pump();

    expect(find.text('370s'), findsOneWidget);
    expect(find.text('完成'), findsNothing);

    await tester.tap(find.text('370s'));
    expect(completed, isFalse);
  });

  testWidgets('初始化引导场景：待读篇目非空时倒计时措辞自带说明', (tester) async {
    final settings = SettingsController();
    // charCount=500 -> T_min = 200s；elapsed=150 -> 还需 50s。
    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) {},
        charCount: 500,
        elapsedSeconds: 150,
        pendingReadTextIds: const [41, 166],
      ),
      settings,
    ));
    await tester.pump();

    expect(find.text('还需阅读 50s'), findsOneWidget);
    expect(find.text('完成'), findsNothing);
  });

  testWidgets('宽屏底栏显示页码指示', (tester) async {
    final settings = SettingsController();
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) {},
      ),
      settings,
    ));
    await tester.pump();

    expect(find.text('第 1 / 2 页'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  testWidgets('窄屏底栏两行布局不溢出且显示页码', (tester) async {
    final settings = SettingsController();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) {},
      ),
      settings,
    ));
    await tester.pump();

    expect(find.text('第 1 / 2 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('传入 onStartQuiz 时底部显示做题按钮并可点击', (tester) async {
    final settings = SettingsController();
    var tapped = false;
    tester.view.physicalSize = const Size(800, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) {},
      ),
      settings,
      onStartQuiz: () => tapped = true,
    ));
    await tester.pump();

    expect(find.text('做题'), findsOneWidget);
    await tester.tap(find.text('做题'));
    expect(tapped, isTrue);
  });

  testWidgets('自定义强调色：注释标记与译文按钮跟随 context.accent', (tester) async {
    const customAccent = Color(0xFF3A6B8C);
    final settings = SettingsController();
    final data = buildViewData(
      showTranslation: true,
      onToggle: () {},
      onPaginate: (w, h) {},
      pages: const ['第一页〔1〕原文内容', '第二页原文内容'],
      annotations: const {1: '词：义'},
    );
    await tester.pumpWidget(wrap(
      data,
      settings,
      theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
          accentColor: customAccent),
    ));
    await tester.pump();

    final translateIcon = tester.widget<Icon>(find.byIcon(Icons.translate));
    expect(translateIcon.color, customAccent);
    final body = tester.widget<Text>(find.byWidgetPredicate(
      (w) => w is Text && w.textSpan != null,
    ));
    expect(_findSpan(body.textSpan!, '〔1〕')?.style?.color, customAccent);
  });

  testWidgets('底栏断点按主题 600 判定：560 宽度走紧凑两行布局', (tester) async {
    final settings = SettingsController();
    tester.view.physicalSize = const Size(560, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(
      buildViewData(
        showTranslation: false,
        onToggle: () {},
        onPaginate: (w, h) {},
      ),
      settings,
    ));
    await tester.pump();

    expect(find.text('第 1 / 2 页'), findsOneWidget);
    expect(tester.getSize(find.byType(LinearProgressIndicator)).width,
        greaterThan(400));
    expect(tester.takeException(), isNull);
  });
}

TextSpan? _findSpan(InlineSpan span, String text) {
  if (span is! TextSpan) return null;
  if (span.text == text) return span;
  for (final child in span.children ?? const <InlineSpan>[]) {
    final hit = _findSpan(child, text);
    if (hit != null) return hit;
  }
  return null;
}
