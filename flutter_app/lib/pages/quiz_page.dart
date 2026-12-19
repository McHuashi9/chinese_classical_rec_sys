import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:chinese_classical_rec_sys/engine/one_shot_guide.dart';
import 'package:chinese_classical_rec_sys/models/question.dart';
import 'package:chinese_classical_rec_sys/pages/quiz_result_page.dart';
import 'package:chinese_classical_rec_sys/state/coordinator.dart';
import 'package:chinese_classical_rec_sys/state/reading_controller.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';
import 'package:chinese_classical_rec_sys/engine/ffi_call.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/marked_sentence.dart';
import 'package:chinese_classical_rec_sys/widgets/init_quiz_guide_overlay.dart';
import 'package:chinese_classical_rec_sys/widgets/original_text_view.dart';
import 'package:chinese_classical_rec_sys/widgets/spotlight_overlay.dart';

/// 文章题组答题页：一屏一题，末题提交（题组后统一判分，提交前可回改）。
///
/// 三种模式互斥：普通练习（默认）、错题复习（[isReview]）、初始化按篇
/// （[isInitPart]）。初始化按篇只记录答案并返回，不调用 user_init_apply，
/// 且必须传入共享答案表 [initAnswers]；[showQuizGuide] 只用于初始化按篇。
/// [readingController] 从活动阅读进入时传入同一 ReadingController，供“原文”复用。
class QuizPage extends StatefulWidget {
  final String articleTitle;
  final List<Question> questions;
  final bool isReview;
  final bool isInitPart;

  /// 从阅读教程第 4 步进入时置为 true，答题页继续展示“第 5 步”回看原文引导。
  final bool showQuizGuide;

  /// 初始化按篇模式共享的答案表（questionId -> choice），选择时直接写入；
  /// 普通/复习答题为 null（页内私有状态）。
  final Map<int, int?>? initAnswers;

  /// 活动阅读会话（普通阅读为全局 ReadingController，初始化阅读为页内局部
  /// ReadingController）；null 表示独立答题，原文走只读预览。
  final ReadingController? readingController;

  const QuizPage({
    super.key,
    required this.articleTitle,
    required this.questions,
    this.isReview = false,
    this.isInitPart = false,
    this.showQuizGuide = false,
    this.initAnswers,
    this.readingController,
  })  : assert(!(isReview && isInitPart), '错题复习与初始化按篇模式互斥'),
        assert(!isInitPart || initAnswers != null, '初始化按篇模式必须提供共享答案表'),
        assert(initAnswers == null || isInitPart, '共享答案表只用于初始化按篇模式'),
        assert(!showQuizGuide || isInitPart, '第 5 步回看原文引导只用于初始化按篇模式');

  @override
  State<QuizPage> createState() => _QuizPageState();
}

class _QuizPageState extends State<QuizPage> {
  /// 每题作答（定长，与 questions 等长；前进后退只移动指针，答案保留）
  late final List<int?> _choices;
  int _index = 0;

  /// 题目内存所有权：默认在本页 dispose 时释放；
  /// 提交成功转移给结果页后置位，本页不再释放（结果页销毁时统一释放）
  bool _ownershipTransferred = false;

  /// 初始化答题页“回看原文”引导浮层。
  final GlobalKey _originalButtonKey = GlobalKey();
  final OneShotGuide _quizGuide = OneShotGuide.initQuiz();

  /// 当前视图：0 = 题目，1 = 原文（应用栏单图标互切，不产生新路由）。
  int _viewIndex = 0;

  /// 原文视图懒挂载标记：首次切过去才建（只读快照要读库，启动时不必付这成本）。
  bool _originalViewOpened = false;

  UserController? _userCtrl;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // dispose 中不可做 ancestor lookup，提前缓存
    _userCtrl ??= context.read<UserController>();
  }

  @override
  void dispose() {
    // 离开页面只移除浮层、不写 seen：只有“跳过引导”“知道了”或点中被高亮入口
    // 才算已读；未回应就退出时下次进入仍会展示，避免误触返回永久丢引导。
    _quizGuide.dismiss();
    // 初始化按篇模式使用共享答案表和共享题组内存，不由本页释放。
    if (!widget.isInitPart && !_ownershipTransferred) {
      _userCtrl?.disposeQuizQuestions(widget.questions);
    }
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // 定长作答数组：前进后退只移动指针，回改不丢后续答案
    _choices = List<int?>.filled(widget.questions.length, null);
    final initAnswers = widget.initAnswers;
    if (initAnswers != null) {
      for (var i = 0; i < widget.questions.length; i++) {
        _choices[i] = initAnswers[widget.questions[i].id];
      }
    }
    if (widget.isInitPart) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _maybeShowQuizGuide());
    }
  }

  Future<void> _maybeShowQuizGuide() async {
    if (!mounted || !widget.isInitPart) return;
    // 教程第 4 步进入时强制展示第 5 步（不读 seen）；否则按一次性引导处理。
    await _quizGuide.maybeShow(
      context,
      force: widget.showQuizGuide,
      builder: (_) => InitQuizGuideOverlay(
        targetRect: rectOfKey(_originalButtonKey),
        isStep5: widget.showQuizGuide,
        onSkip: _finishQuizGuide,
      ),
    );
  }

  /// 完成/跳过引导：写 seen 标记并移除浮层。
  Future<void> _finishQuizGuide() => _quizGuide.finish();

  bool get _isLast => _index == widget.questions.length - 1;
  bool get _allowSubmit => _isLast && _choices.every((c) => c != null);

  int get _unansweredCount =>
      widget.questions.length - _choices.where((c) => c != null).length;

  void _selectOption(int opt) {
    setState(() => _choices[_index] = opt);
    final initAnswers = widget.initAnswers;
    if (initAnswers != null) {
      initAnswers[widget.questions[_index].id] = opt;
    }
  }

  void _next() {
    if (_isLast) return;
    setState(() => _index++);
  }

  void _prev() {
    if (_index <= 0) return;
    setState(() => _index--);
  }

  Future<void> _submit() async {
    // 初始化按篇模式：只记录答案并返回，不调用 user_init_apply。
    if (widget.isInitPart) {
      _finishPart();
      return;
    }

    final coord = context.read<AppCoordinator>();
    // 数据库替换窗口（引擎关闭重开）内提交会静默 NOT_INIT：短路并提示重试
    if (coord.syncing.value) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('数据同步中，请稍后重试')),
      );
      return;
    }
    final userCtrl = context.read<UserController>();
    final choices = List.generate(widget.questions.length, (i) => _choices[i]!);

    // 从活动阅读进入的普通答题：提交时统一结算阅读效应并丢弃阅读状态。
    _settleActiveReadingIfNeeded();

    try {
      final answers = userCtrl.submitQuiz(
        widget.questions,
        choices,
        isReview: widget.isReview,
      );
      if (!mounted) return;
      if (answers == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('提交失败，请重试')),
        );
        return;
      }
      // 批量事务成功才返回 answers；题目内存所有权转移给结果页。
      _ownershipTransferred = true;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => QuizResultPage(
            articleTitle: widget.articleTitle,
            answers: answers,
            questions: widget.questions,
            isReview: widget.isReview,
          ),
        ),
      );
    } on FfiException {
      if (!mounted) return;
      // C++ 已整批回滚；留在答题页重试不会重复计分。
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('提交失败，本次作答未保存，请重试')),
      );
    }
  }

  void _finishPart() {
    Navigator.of(context).pop();
  }

  void _settleActiveReadingIfNeeded() {
    final controller = widget.readingController;
    if (controller == null || !controller.isReading) return;
    final coord = context.read<AppCoordinator>();
    // 只有全局阅读会话才由 coordinator 统一结算；初始化局部阅读不走这里。
    if (identical(controller, coord.readingCtrl)) {
      coord.finishReadingSession();
    }
  }

  /// 用户点被引导高亮的切换按钮即视为已了解该入口，先结束引导再切视图。
  void _onToggleTap() {
    if (_quizGuide.isShowing) _finishQuizGuide();
    _toggleView();
  }

  void _toggleView() {
    final target = _viewIndex == 0 ? 1 : 0;
    // 原文视图按需挂载：没有文章信息时保持不可进入（与旧“原文”按钮同提示）。
    if (target == 1 && _textId <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('无法打开原文：缺少文章信息')),
      );
      return;
    }
    setState(() {
      _viewIndex = target;
      if (target == 1) _originalViewOpened = true;
    });
  }

  /// 待展示文章 id；题组为空时视为缺失。
  int get _textId =>
      widget.questions.isEmpty ? 0 : widget.questions.first.textId;

  /// 有未提交作答时按返回键先轻确认，避免误触丢进度。
  ///
  /// 初始化按篇模式例外：它使用共享答案表，退出后进度仍保留，不需要确认。
  Future<bool> _confirmExitIfNeeded() async {
    if (widget.isInitPart) return true;
    if (!_choices.any((c) => c != null)) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('放弃本次作答？'),
        content: const Text('已选的答案不会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('继续作答'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('放弃'),
          ),
        ],
      ),
    );
    return leave ?? false;
  }

  Future<void> _onExitTap() async {
    if (await _confirmExitIfNeeded() && mounted) {
      Navigator.of(context).pop();
    }
  }

  /// 返回入口：AppBar 返回箭头与系统返回（手势/导航键）共用。
  ///
  /// 正在看只读原文（[_viewIndex] == 1）时先回题目视图、不弹确认；
  /// 其余情况与 AppBar 一致，走 [_confirmExitIfNeeded] 轻确认。
  Future<void> _onBack() async {
    if (_viewIndex == 1) {
      _toggleView();
      return;
    }
    await _onExitTap();
  }

  /// 答题页正文（栏 1）：题干 + 选项 + 底栏导航区。
  ///
  /// 保留为独立方法以利 IndexedStack 双保活：切到原文再切回时，
  /// 这里的状态（选项、滚动位置）都还在。
  Widget _buildQuizView(BuildContext context) {
    final q = widget.questions[_index];
    final progress = (_index + 1) / widget.questions.length;

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.all(context.pagePadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '第 ${_index + 1}/${widget.questions.length} 题',
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: context.appColors.inkSecondary,
                    ),
              ),
              SizedBox(
                height: context.gapSmall,
              ),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  backgroundColor: context.appColors.border,
                  valueColor: AlwaysStoppedAnimation(context.accent),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(context.pagePadding, 0,
                context.pagePadding, context.pagePadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _typeBadge(q),
                SizedBox(height: context.gapMedium),
                Text(
                  q.stem,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        height: 1.5,
                      ),
                ),
                if (q.context.isNotEmpty) ...[
                  SizedBox(height: context.gapSmall),
                  MarkedSentence(
                    text: q.context,
                    markStart: q.markStart,
                    markLen: q.markLen,
                    style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                          height: 1.5,
                        ),
                  ),
                ],
                SizedBox(height: context.gapLg),
                ...List.generate(4, (i) => _optionTile(q, i)),
              ],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.all(context.pagePadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_isLast && _unansweredCount > 0) ...[
                Padding(
                  padding: EdgeInsets.only(bottom: context.gapMedium),
                  child: Text(
                    widget.isInitPart
                        ? '还有 $_unansweredCount 题未作答，可返回补充后再完成本篇'
                        : '还有 $_unansweredCount 题未作答，可返回补充后再提交',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: context.accent,
                        ),
                  ),
                ),
              ],
              Row(
                children: [
                  if (_index > 0)
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _prev,
                        child: const Text('上一题'),
                      ),
                    ),
                  if (_index > 0) SizedBox(width: context.gapMedium),
                  Expanded(
                    flex: 2,
                    child: !_isLast && _choices[_index] == null
                        // P3：未作答时“下一题”降级为次按钮样式（仍可跳过，行为不变）；
                        // 选中后恢复主按钮，避免"满血样式但点了才提示"的误导。
                        ? OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: context.accent,
                              side: BorderSide(color: context.accent),
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                            onPressed: _next,
                            child: Text(
                              '下一题',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(
                                    color: context.accent,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          )
                        : FilledButton(
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                            ),
                            onPressed: _isLast
                                ? (_allowSubmit ? _submit : null)
                                : _next,
                            child: Text(
                              _isLast
                                  ? (widget.isInitPart ? '完成本篇' : '提交')
                                  : '下一题',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(
                                    color: context.appColors.onAccent,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // canPop: false + 共用 _onBack：系统返回与 AppBar 返回箭头等价；
    // 直接 pop 会丢掉未提交答案。
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _onBack();
      },
      child: Scaffold(
        backgroundColor: context.appColors.paper,
        appBar: AppBar(
          // 合法例外：AppBar 透明背景以露出 Scaffold 纸色。
          backgroundColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            tooltip: '返回',
            icon: Icon(Icons.arrow_back, color: context.appColors.ink),
            onPressed: _onBack,
          ),
          title: Text(
            widget.isInitPart
                ? '初始化答题 · ${widget.articleTitle}'
                : widget.isReview
                    ? '错题复习 · ${widget.articleTitle}'
                    : '随堂练习 · ${widget.articleTitle}',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontFamily: AppTheme.fontTitle,
                ),
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            // 甲形态：单图标互切，tooltip 显示“将要去”的视图；无新路由，双视图保活。
            IconButton(
              key: _originalButtonKey,
              tooltip: _viewIndex == 0 ? '查看原文' : '返回题目',
              icon: Icon(
                // 成对的方向图标（文章 ⇄ 答题），不与导航栏的“阅读”撞车
                _viewIndex == 0 ? Icons.article_outlined : Icons.quiz_outlined,
                color: context.appColors.ink,
              ),
              onPressed: _onToggleTap,
            ),
          ],
        ),
        body: SafeArea(
          child: IndexedStack(
            index: _viewIndex,
            children: [
              _buildQuizView(context),
              // 首次切换后才挂载：只读快照要读库取全文，启动时不付这笔成本。
              if (_originalViewOpened)
                OriginalTextView(
                  textId: _textId,
                  activeController: widget.readingController,
                  onExit: _toggleView,
                )
              else
                const SizedBox.shrink(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _typeBadge(Question q) {
    final isDark = context.select((SettingsController s) => s.darkMode);
    final String label;
    switch (q.qType) {
      case 'shici':
        label = '诗句理解';
        break;
      case 'tongjia':
        label = '通假字';
        break;
      case 'fanyi':
        label = '翻译';
        break;
      case 'xuci':
        label = '虚词';
        break;
      case 'duanju':
        label = '断句';
        break;
      default:
        label = q.qType;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: context.accent.withAlpha(isDark ? 40 : 20),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: context.accent),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: context.accent,
            ),
      ),
    );
  }

  Widget _optionTile(Question q, int i) {
    final isDark = context.select((SettingsController s) => s.darkMode);
    final selected = _choices[_index] == i;
    final optionText = q.option(i);
    // 选中态必须进语义树：否则读屏读不出当前选项，自动化也无法断言选中状态。
    return Semantics(
      button: true,
      selected: selected,
      label: '选项 ${String.fromCharCode(0x41 + i)}：$optionText',
      child: Padding(
        padding: EdgeInsets.only(bottom: context.gapMedium),
        child: Material(
          color: selected
              ? context.accent.withAlpha(isDark ? 60 : 24)
              : context.appColors.cardBg,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: () => _selectOption(i),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: selected ? context.accent : context.appColors.border,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 圆形里的字母与选项正文已并入外层 Semantics.label，
                  // 排除掉可避免读屏把“A / 选项文本”再念一遍。
                  ExcludeSemantics(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      curve: Curves.easeOut,
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: selected
                              ? context.accent
                              : context.appColors.inkSecondary,
                        ),
                        // 合法例外：透明用于未选中选项的圆形占位。
                        color: selected ? context.accent : Colors.transparent,
                      ),
                      // 字母徽章与固定 22×22 圆形绑定，字号不随 fontScale 缩放。
                      child: Text(
                        String.fromCharCode(0x41 + i),
                        style: TextStyle(
                          fontSize: 12,
                          color: selected
                              ? context.appColors.onAccent
                              : context.appColors.inkSecondary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: context.gapMedium),
                  Expanded(
                    child: Text(
                      optionText,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            height: 1.4,
                          ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
