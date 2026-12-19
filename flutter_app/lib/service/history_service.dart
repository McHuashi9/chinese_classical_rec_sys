import 'dart:ffi';
import 'package:ffi/ffi.dart';
import 'package:chinese_classical_rec_sys/bridge/ffi_bindings.dart';
import 'package:chinese_classical_rec_sys/bridge/c_types.dart';
import 'package:chinese_classical_rec_sys/engine/text_repository.dart';
import 'package:chinese_classical_rec_sys/models/text.dart';
import 'package:chinese_classical_rec_sys/engine/ffi_call.dart';

/// 单条阅读历史记录。
///
/// [readTime] 与 [timestamp] 的单位均为秒；[timestamp] 为 Unix 秒，[date] 按本地时区换算。
/// 标题、作者、朝代来自 [TextRepository] 的文本缓存，缓存未命中时由
/// [HistoryService.getRecent] 降级为 `(未知)` 与空串。
class ReadingRecord {
  /// 文章 id。
  final int textId;

  /// 文章标题；元数据缺失时为 `(未知)`。
  final String title;

  /// 作者；元数据缺失时为空串。
  final String author;

  /// 朝代；元数据缺失时为空串。
  final String dynasty;

  /// 阅读时长（秒）。
  final double readTime;

  /// 阅读时间（Unix 秒）。
  final int timestamp;

  /// 按本地时区换算的阅读时间。
  DateTime get date => DateTime.fromMillisecondsSinceEpoch(timestamp * 1000);

  const ReadingRecord({
    required this.textId,
    required this.title,
    required this.author,
    required this.dynasty,
    required this.readTime,
    required this.timestamp,
  });
}

/// 阅读统计汇总，由 [HistoryService.computeStats] 从阅读记录计算。
class ReadingStats {
  /// 累计阅读秒数（各记录 [ReadingRecord.readTime] 取整后累加）。
  final int totalSeconds;

  /// 有阅读记录的不同文章数。
  final int totalTexts;

  /// 累计秒数 ÷ 有记录的自然日数；无记录时为 0。
  final double dailyAvgSeconds;

  /// 最长连续阅读自然日数（按本地日历日）；无记录时为 0。
  final int longestStreak;

  const ReadingStats({
    required this.totalSeconds,
    required this.totalTexts,
    required this.dailyAvgSeconds,
    required this.longestStreak,
  });
}

/// 阅读历史查询与统计入口。
///
/// 持有桥与 [TextRepository] 引用但不接管其生命周期；调用前引擎须已完成 `db_open`。
/// 参数校验失败抛 [ArgumentError]；桥返回负错误码时统一抛 [FfiException]，0 与空列表是成功结果。
class HistoryService {
  final NativeBridge _bridge;
  final TextRepository _textRepo;

  /// 绑定已打开的桥与文本仓储；不负责二者的释放。
  HistoryService(this._bridge, this._textRepo);

  /// 返回最近 [limit] 条阅读记录，按阅读时间倒序。
  ///
  /// 文章元数据取自 [TextRepository.texts] 缓存：调用前未加载缓存或缓存未命中时，
  /// 记录照常返回，标题降级为 `(未知)`，作者与朝代为空串。
  /// [limit] 必须为正数，否则在访问桥之前抛 [ArgumentError]；查询失败抛 [FfiException]。
  /// 0 条记录（空列表）是合法成功结果；返回记录不共享原生内存。
  List<ReadingRecord> getRecent(int limit) {
    if (limit <= 0) {
      throw ArgumentError.value(limit, 'limit', 'limit 必须大于 0');
    }
    final ptr = calloc<ReadingRecordData>(limit);
    final count = _bridge.historyGetRecent(limit, ptr, limit);
    if (count < 0) {
      calloc.free(ptr);
      requireBridgeCount(count, 'history_get_recent');
    }
    final records = <ReadingRecord>[];
    for (int i = 0; i < count; i++) {
      final r = ptr[i];
      final text = _textRepo.texts.cast<ChineseText?>().firstWhere(
            (t) => t?.id == r.textId,
            orElse: () => null,
          );
      records.add(ReadingRecord(
        textId: r.textId,
        title: text?.title ?? '(未知)',
        author: text?.author ?? '',
        dynasty: text?.dynasty ?? '',
        readTime: r.readTime,
        timestamp: r.timestamp,
      ));
    }
    calloc.free(ptr);
    return records;
  }

  /// 返回当前档案累计阅读记录条数（`reading_history` 行数，非去重文章数）。
  ///
  /// 引擎未初始化或查询失败时抛 [FfiException]。
  int getTotalCount() {
    final count = _bridge.historyGetTotalCount();
    if (count < 0) requireBridgeCount(count, 'history_get_total_count');
    return count;
  }

  /// 由阅读记录计算汇总统计；纯函数，不访问桥、不修改入参。
  ///
  /// 记录按本地日历日归并：[ReadingStats.dailyAvgSeconds] 的分母是有记录的自然日数，
  /// [ReadingStats.longestStreak] 取连续自然日的最大长度。空列表返回全零。
  static ReadingStats computeStats(List<ReadingRecord> records) {
    int totalSeconds = 0;
    final dateSet = <int>{};
    for (final r in records) {
      totalSeconds += r.readTime.toInt();
      dateSet.add(DateTime(r.date.year, r.date.month, r.date.day)
          .millisecondsSinceEpoch);
    }
    final totalTexts =
        records.isEmpty ? 0 : records.map((r) => r.textId).toSet().length;

    final dailyAvgSeconds =
        dateSet.isEmpty ? 0.0 : totalSeconds / dateSet.length;

    final sorted = dateSet.toList()..sort();
    int streak = 0, maxStreak = 0;
    DateTime? prev;
    for (final ms in sorted) {
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      if (prev != null && d.difference(prev).inDays == 1) {
        streak++;
      } else {
        streak = 1;
      }
      maxStreak = maxStreak > streak ? maxStreak : streak;
      prev = d;
    }

    return ReadingStats(
      totalSeconds: totalSeconds,
      totalTexts: totalTexts,
      dailyAvgSeconds: dailyAvgSeconds,
      longestStreak: maxStreak,
    );
  }
}
