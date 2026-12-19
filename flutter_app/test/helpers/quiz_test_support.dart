import 'dart:convert';
import 'dart:ffi' hide Size;

import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:chinese_classical_rec_sys/bridge/c_types.dart';
import 'package:chinese_classical_rec_sys/engine/one_shot_guide.dart';
import 'package:chinese_classical_rec_sys/engine/read_tracker.dart';
import 'package:chinese_classical_rec_sys/engine/ffi_call.dart';
import 'package:chinese_classical_rec_sys/engine/tracker.dart';
import 'package:chinese_classical_rec_sys/models/question.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';
import 'package:chinese_classical_rec_sys/pages/quiz_page.dart';
import 'package:chinese_classical_rec_sys/state/coordinator.dart';
import 'package:chinese_classical_rec_sys/state/navigation_controller.dart';
import 'package:chinese_classical_rec_sys/state/reading_controller.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';

/// 答题相关 widget 测试的公共脚手架。
///
/// 只收模板化、与断言语义无关的部分：视口尺寸、伪题目内存块、
/// provider/主题包装、页面挂载与初始化模式包装，以及模拟成功判分的共享
/// [FakeQuizTracker]。业务 fake（coordinator 子类、失败轨迹 tracker 等）留在各自
/// 用例文件，避免把测试语义藏进共享文件。

/// 固定答题页测试视口（逻辑尺寸 [width]×[height]），退出时自动复位。
///
/// 用 `addTearDown` 而非 try/finally：用例失败时同样复位，不污染后续用例。
void setQuizViewport(WidgetTester tester,
    {double width = 800, double height = 1000}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

/// 构造 [n] 道伪题目的 FFI 内存块，并登记 [Question] 列表。
///
/// 调用方拿到列表后**无需**自己 `calloc.free`：owner 的释放已挂到
/// `addTearDown`（题目内存所有权恰好释放一次是用例断言点，故必须自动收尾）。
List<Question> fakeQuestions(int n, {int textId = 1}) {
  final block = calloc<QuestionData>(n);
  for (int i = 0; i < n; i++) {
    final q = (block + i).ref;
    q.id = 100 + i;
    q.textId = textId;
    writeQuestionStr(q.qType, 'shici');
    writeQuestionStr(q.stem, '第${i + 1}题题干：加点词解释');
    for (int k = 0; k < 4; k++) {
      // options 为扁平 2048 字节（与 C++ char[4][512] 布局一致），按 512 偏移写
      writeQuestionStr(q.options, '选项${k + 1}释义', offset: k * 512);
    }
    writeQuestionStr(q.dims, '3,4,9');
    writeQuestionStr(q.explanation, '第${i + 1}题解析');
    q.difficulty = 0.5;
  }
  final questions = [
    for (int i = 0; i < n; i++) Question(block + i, owner: block),
  ];
  addTearDown(() => calloc.free(block));
  return questions;
}

/// 向 FFI 定长 `char[512]` 字段写入 UTF-8 字符串（超出即截断，末尾补 0）。
void writeQuestionStr(Array<Uint8> arr, String s, {int offset = 0}) {
  final bytes = utf8.encode(s);
  for (int i = 0; i < bytes.length && i < 512; i++) {
    arr[offset + i] = bytes[i];
  }
  arr[offset + bytes.length] = 0;
}

/// 在 TextSpan 树里找带下划线样式的目标词 span。
TextStyle? findUnderlinedMark(InlineSpan span, String word) {
  if (span is TextSpan) {
    if (span.text == word &&
        span.style?.decoration == TextDecoration.underline) {
      return span.style;
    }
    for (final child in span.children ?? const <InlineSpan>[]) {
      final hit = findUnderlinedMark(child, word);
      if (hit != null) return hit;
    }
  }
  return null;
}

/// 用答题页所需的 provider/主题包装 [child]，未传入的控制器就地新建。
///
/// `AppCoordinator` 必须显式提供：`QuizPage._submit` 读取 `syncing` 同步闸门。
Widget wrapQuizPage(
  Widget child, {
  AppCoordinator? coord,
  SettingsController? settingsCtrl,
  UserController? userCtrl,
}) {
  final sCtrl = settingsCtrl ?? SettingsController();
  final uCtrl = userCtrl ?? UserController();
  final appCoord = coord ??
      AppCoordinator(
        navCtrl: NavigationController(),
        settingsCtrl: sCtrl,
        readingCtrl: ReadingController(ReadTracker()),
        userCtrl: uCtrl,
        readTracker: ReadTracker(),
      );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: sCtrl),
      ChangeNotifierProvider.value(value: uCtrl),
      Provider.value(value: appCoord),
    ],
    child: MaterialApp(
      theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
          accentColor: AppTheme.vermilion),
      darkTheme: AppTheme.darkTheme(ScreenSize.medium, 1.0,
          accentColor: AppTheme.vermilion),
      themeMode: sCtrl.darkMode ? ThemeMode.dark : ThemeMode.light,
      home: child,
    ),
  );
}

/// 把答题页挂在宿主页里推入导航栈：退出轻确认用例需要验证 pop 后回到宿主。
Widget pushQuizHost(Widget Function() buildQuiz) {
  return Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: FilledButton(
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => buildQuiz()),
          ),
          child: const Text('打开答题'),
        ),
      ),
    ),
  );
}

/// 答题页 widget 测试的公共挂载：视口 + 伪题目 + provider 包装 + 首帧 settle。
///
/// [questions] 省略时按 [n] 新建；需在挂载前改写题目字段（原句/题型）的用例
/// 自行构造后传入。返回实际挂载的题目列表，供内存所有权断言复用。
/// [inHost] 时经 [pushQuizHost] 推入导航栈并点开，用于验证 pop 回宿主。
/// 只读原文对照等需要自定义 coordinator 的用例由用例文件装配后经 [coord] /
/// [settingsCtrl] / [userCtrl] 传入；本函数不构造业务 fake。
Future<List<Question>> pumpQuiz(
  WidgetTester tester, {
  int n = 1,
  List<Question>? questions,
  String articleTitle = '岳阳楼记',
  double height = 1000,
  bool isReview = false,
  bool isInitPart = false,
  Map<int, int?>? initAnswers,
  bool showQuizGuide = false,
  bool inHost = false,
  AppCoordinator? coord,
  SettingsController? settingsCtrl,
  UserController? userCtrl,
  ReadingController? readingController,
}) async {
  final quizQuestions = questions ?? fakeQuestions(n);
  setQuizViewport(tester, height: height);
  final page = QuizPage(
    articleTitle: articleTitle,
    questions: quizQuestions,
    isReview: isReview,
    isInitPart: isInitPart,
    initAnswers: initAnswers,
    showQuizGuide: showQuizGuide,
    readingController: readingController,
  );
  await tester.pumpWidget(wrapQuizPage(
    inHost ? pushQuizHost(() => page) : page,
    coord: coord,
    settingsCtrl: settingsCtrl,
    userCtrl: userCtrl,
  ));
  await tester.pumpAndSettle();
  if (inHost) {
    await tester.tap(find.text('打开答题'));
    await tester.pumpAndSettle();
  }
  return quizQuestions;
}

/// 初始化按篇答题页的公共挂载：在 [pumpQuiz] 上叠加 seen 标记与引导开关。
///
/// [seen] 写入 [kInitQuizGuideSeenKey] 模拟“引导已读”；[showGuide] 透传
/// `QuizPage.showQuizGuide`（阅读教程第 4 步进入 → 强制展示第 5 步）。
/// [answers] 为按篇模式的共享答案表，省略时用空表（初始化模式必须提供共享答案表）；
/// [inHost] 见 [pumpQuiz]。
/// 返回持有 owner 的 [UserController]（用完自动 dispose），供 `isInitialized` 断言。
Future<UserController> pumpInitQuiz(
  WidgetTester tester, {
  int n = 1,
  bool seen = false,
  bool showGuide = false,
  bool inHost = false,
  Map<int, int?>? answers,
}) async {
  final userCtrl = UserController()..setUser(User.allocate(calloc));
  addTearDown(userCtrl.dispose);
  SharedPreferences.setMockInitialValues(
      seen ? const {kInitQuizGuideSeenKey: true} : const {});
  await pumpQuiz(
    tester,
    n: n,
    articleTitle: '严先生祠堂记',
    height: 1200,
    isInitPart: true,
    initAnswers: answers ?? <int, int?>{},
    showQuizGuide: showGuide,
    inHost: inHost,
    userCtrl: userCtrl,
  );
  return userCtrl;
}

/// 模拟成功判分的 tracker：走真实 [UserController.submitQuiz]，只替换 C++ 判题。
///
/// 默认第 1 题判对、其余判错（覆盖“答错入复习队列”一类断言）；`failFrom > 0`
/// 时批量提交抛 FFI 失败。需要其他判分序列时子类化并覆写 [applyQuizBatch]。
class FakeQuizTracker implements QuizTracker {
  FakeQuizTracker();

  /// 非 0 时批量提交抛 FFI 失败（0 表示成功）。批量事务语义下不存在部分成功。
  int failFrom = 0;

  /// 批量 FFI 调用次数。
  int batchCalls = 0;

  /// [disposeQuestions] 调用次数（验证题目内存恰好释放一次）。
  int disposeCount = 0;

  @override
  User applyRead(User user, int textId, double readTime) => user;

  @override
  User prune(User user) => user;

  @override
  QuizBatch getQuestionsForText(int textId) => QuizBatch([]);

  @override
  List<ReviewItem> getDueReviews(int textId) => [];

  @override
  int getDueReviewCount(int textId) => 0;

  @override
  int getTotalReviewCount(int textId) => 0;

  @override
  List<Question> getQuestionsByIds(List<int> ids) => [];

  @override
  QuizAttemptSummary? getAttemptSummary(int textId) => null;

  @override
  QuizBatchResult applyQuizBatch(
      User user, List<int> questionIds, List<int> choices,
      {bool isReview = false}) {
    batchCalls++;
    if (failFrom > 0) {
      throw const FfiException(
          operation: 'tracker_apply_quiz_batch', code: BridgeError.errGeneric);
    }
    final out = User.allocate(calloc);
    final correct = <bool>[
      for (int i = 0; i < questionIds.length; i++) i == 0,
    ];
    final before = <List<double>>[
      for (int i = 0; i < questionIds.length; i++)
        [for (int d = 0; d < 10; d++) user.getAbility(d)],
    ];
    return QuizBatchResult(user: out, correct: correct, abilityBefore: before);
  }

  @override
  void disposeQuestions(List<Question> questions) {
    disposeCount++;
  }
}
