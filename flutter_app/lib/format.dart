/// 把到期时间戳格式化为复习列表的“下次复习”文案。
///
/// [timestamp] 是 Unix 秒（按本地时区解释），须在 [DateTime] 可表示范围内；
/// [now] 由调用方注入，用于判定“今天/明天”，不读系统时钟。
/// 返回 `今天 HH:mm`、`明天 HH:mm` 或 `M月D日 HH:mm`（24 小时制，不显示年份），
/// 日期按本地日历日比较。
String formatNextReviewTime(int timestamp, DateTime now) {
  final dt = DateTime.fromMillisecondsSinceEpoch(timestamp * 1000);
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(dt.year, dt.month, dt.day);
  final hm = '${dt.hour.toString().padLeft(2, '0')}:'
      '${dt.minute.toString().padLeft(2, '0')}';
  if (day == today) return '今天 $hm';
  if (day == today.add(const Duration(days: 1))) return '明天 $hm';
  return '${dt.month}月${dt.day}日 $hm';
}
