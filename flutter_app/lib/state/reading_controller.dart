import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:chinese_classical_rec_sys/engine/read_tracker.dart';
import 'package:chinese_classical_rec_sys/engine/translation_builder.dart';
import 'package:chinese_classical_rec_sys/models/text.dart';

/// 一次分页的结果。
///
/// [pageStartsInTranslation] 为 null 表示未重新切页（单页兜底），调用方沿用上次状态；
/// [pages] 为空时状态层把当前页归零并清空页首译文状态。
class ReadingPagination {
  final List<String> pages;
  final List<bool>? pageStartsInTranslation;

  const ReadingPagination({required this.pages, this.pageStartsInTranslation});
}

/// 视图侧分页器：输入页源文本与注释表，返回分页结果。
///
/// 排版度量（TextPainter 与响应式字号）由视图模块实现并注入；
/// 状态层只保存结果，不直接依赖排版引擎与主题。
typedef ReadingPaginator = ReadingPagination Function(
  String content,
  Map<int, String> annotations,
);

class ReadingController extends ChangeNotifier {
  final ReadTracker _readTracker;

  ChineseText? _readingText;
  List<String> _pages = [];
  int _currentPage = 0;
  int _elapsedSeconds = 0;
  Timer? _readingTimer;
  int? _readingTextId;
  Map<int, String> _annotations = {};
  String _interleavedText = '';
  bool _showTranslation = false;
  List<bool> _pageStartsInTranslation = [];

  ReadingController(this._readTracker);

  ChineseText? get readingText => _readingText;
  List<String> get pages => _pages;
  int get currentPage => _currentPage;
  int get totalPages => _pages.isEmpty ? 0 : _pages.length;
  int get elapsedSeconds => _elapsedSeconds;
  bool get isReading => _readingText != null;
  int? get readingTextId => _readingTextId;
  Map<int, String> get annotations => _annotations;
  bool get showTranslation => _showTranslation;
  List<bool> get pageStartsInTranslation => _pageStartsInTranslation;

  /// 阅读器内实时切换译文对照（不持久化，重分页由 ReadingFrame 检测）
  void setShowTranslation(bool value) {
    if (_showTranslation == value) return;
    _showTranslation = value;
    notifyListeners();
  }

  String get formattedReadingTime {
    final m = (_elapsedSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (_elapsedSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  String get currentPageNumberLabel {
    if (_pages.isEmpty) return '';
    return '第 ${_currentPage + 1} / ${_pages.length} 页';
  }

  bool isTextRead(int textId) => _readTracker.isTextRead(textId);

  bool get hasUnrecordedReading =>
      _readTracker.hasUnrecordedReading(_readingTextId);

  bool loadText(ChineseText text,
      {Map<int, String> annotations = const {},
      String translation = '',
      bool showTranslation = false,
      bool autoStart = true}) {
    final textId = text.id;

    if (_readingTextId != null) {
      _readTracker.saveDuration(_readingTextId!, _elapsedSeconds);
    }

    _readingTimer?.cancel();
    _readingTimer = null;

    _readingText = text;
    _readingTextId = textId;
    _currentPage = 0;
    _pages = [];
    _annotations = annotations;
    _interleavedText = translation.isEmpty
        ? text.content
        : TranslationBuilder.toInterleavedText(
            TranslationBuilder.buildInterleaved(text.content, translation));
    _showTranslation = showTranslation;
    _pageStartsInTranslation = [];

    _readTracker.ensureState(textId);
    _elapsedSeconds = 0;

    if (autoStart) startTimer();
    notifyListeners();
    return true;
  }

  /// 用视图侧 [paginator] 重新分页当前页源文本（原文或译文交错文本）。
  ///
  /// 页源文本为空时只清空页列表，不改变当前页与页首译文状态。分页器返回空页时
  /// 当前页归零、页首译文状态清空（不沿用旧值）；返回非空页时当前页收敛到新页范围，
  /// [ReadingPagination.pageStartsInTranslation] 为 null 则沿用旧值。
  void paginate(ReadingPaginator paginator) {
    final text = _readingText;
    if (text == null) return;
    final content = _showTranslation ? _interleavedText : text.content;
    if (content.isEmpty) {
      _pages = [];
      return;
    }

    final result = paginator(content, _annotations);
    _pages = result.pages;
    if (_pages.isEmpty) {
      _currentPage = 0;
      _pageStartsInTranslation = const [];
      notifyListeners();
      return;
    }
    final starts = result.pageStartsInTranslation;
    if (starts != null) _pageStartsInTranslation = starts;
    _currentPage = _currentPage.clamp(0, _pages.length - 1);
    notifyListeners();
  }

  void nextPage() {
    if (_currentPage < _pages.length - 1) {
      _currentPage++;
      notifyListeners();
    }
  }

  void prevPage() {
    if (_currentPage > 0) {
      _currentPage--;
      notifyListeners();
    }
  }

  void startTimer() {
    if (_readingTimer != null) return;
    _readingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _elapsedSeconds++;
      notifyListeners();
    });
  }

  void stopTimer() {
    _readingTimer?.cancel();
    _readingTimer = null;

    if (_readingTextId == null) return;

    _readTracker.saveDuration(_readingTextId!, _elapsedSeconds);
  }

  void pauseTimer() {
    _readingTimer?.cancel();
    _readingTimer = null;
  }

  void resumeTimer() {
    if (_readingTimer != null || _readingText == null) return;
    _readingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _elapsedSeconds++;
      notifyListeners();
    });
  }

  void discardReading() {
    _readingText = null;
    _readingTextId = null;
    _pages = [];
    _currentPage = 0;
    _elapsedSeconds = 0;
    _annotations = {};
    _interleavedText = '';
    _showTranslation = false;
    _pageStartsInTranslation = [];
    _readingTimer?.cancel();
    _readingTimer = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _readingTimer?.cancel();
    super.dispose();
  }
}
