import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:chinese_classical_rec_sys/pages/review_list_page.dart';
import 'package:chinese_classical_rec_sys/state/coordinator.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';
import 'package:chinese_classical_rec_sys/widgets/dimension_bar.dart';
import 'package:chinese_classical_rec_sys/widgets/radar_chart.dart';
import 'package:chinese_classical_rec_sys/widgets/stats_card.dart';
import 'package:chinese_classical_rec_sys/widgets/recent_reading_list.dart';
import 'package:chinese_classical_rec_sys/widgets/empty_state.dart';
import 'package:chinese_classical_rec_sys/widgets/profile_avatar.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';

class MyPage extends StatelessWidget {
  const MyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final user = context.select((UserController u) => u.user);
    final reviewCount = context.select((UserController u) => u.reviewCount);
    final totalReviewCount =
        context.select((UserController u) => u.totalReviewCount);
    final profileName =
        context.select((UserController u) => u.activeProfileName);
    final activeUserId = context.select((UserController u) => u.activeUserId);

    return user != null
        ? _MyContent(
            user: user,
            reviewCount: reviewCount,
            totalReviewCount: totalReviewCount,
            profileName: profileName,
            activeUserId: activeUserId,
          )
        : const Center(child: CircularProgressIndicator());
  }
}

class _MyContent extends StatelessWidget {
  final User user;
  final int reviewCount;
  final int totalReviewCount;
  final String? profileName;
  final int? activeUserId;

  const _MyContent({
    required this.user,
    required this.reviewCount,
    required this.totalReviewCount,
    required this.profileName,
    required this.activeUserId,
  });

  double get _average {
    double sum = 0;
    for (int i = 0; i < 10; i++) {
      sum += user.getAbility(i);
    }
    return sum / 10;
  }

  @override
  Widget build(BuildContext context) {
    final coord = context.read<AppCoordinator>();

    if (_average <= 0.001 && coord.getTotalReadCount() == 0) {
      return SingleChildScrollView(
        padding: EdgeInsets.all(context.pagePadding),
        child: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            EmptyState(
              title: '去读一篇文章开始吧',
              subtitle: '阅读达到本文最低阅读时间后，这里会展示你的能力画像与阅读统计',
            ),
          ],
        ),
      );
    }

    return SingleChildScrollView(
      padding: EdgeInsets.all(context.pagePadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // header
          _buildHeader(context),
          SizedBox(height: context.gapLg),
          Divider(color: context.appColors.border, height: 1),
          SizedBox(height: context.gapXl),

          // radar
          _buildRadar(context),
          SizedBox(height: context.gapXxl),

          // 2x2 stats
          _buildStats(context, coord),

          // 错题复习入口：有错题总数即显示（含未到期），到期数并列展示。
          if (totalReviewCount > 0) ...[
            SizedBox(height: context.gapLg),
            _buildReviewCard(context, reviewCount, totalReviewCount),
          ],

          // dimension bars
          ...List.generate(
            10,
            (i) => Padding(
              padding: EdgeInsets.only(bottom: context.cardPaddingV),
              child: DimensionBar(
                label: abilityLabels[i],
                value: user.getAbility(i).toDouble(),
                color: context.accent,
                labelWidth: 76,
              ),
            ),
          ),
          SizedBox(height: context.gapXxl),

          // recent reading list
          _buildRecentList(context, coord),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        if (constraints.maxWidth < AppTheme.breakSmall) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '我的',
                style: Theme.of(context).textTheme.headlineLarge,
                overflow: TextOverflow.ellipsis,
              ),
              SizedBox(height: context.gapSmall),
              Text('综合: ${(_average * 100).toStringAsFixed(1)}%',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: context.appColors.inkSecondary,
                      )),
              if (profileName != null) ...[
                SizedBox(height: context.gapSmall),
                Row(
                  children: [
                    ProfileAvatar(
                        name: profileName!, id: activeUserId ?? 0, radius: 10),
                    SizedBox(width: context.gapSmall),
                    Flexible(
                      child: Text('当前用户 · $profileName',
                          style:
                              Theme.of(context).textTheme.labelLarge?.copyWith(
                                    color: context.accent,
                                  )),
                    ),
                  ],
                ),
              ],
            ],
          );
        }
        return Row(
          children: [
            Text(
              '我的',
              style: Theme.of(context).textTheme.headlineLarge,
              overflow: TextOverflow.ellipsis,
            ),
            if (profileName != null) ...[
              SizedBox(width: context.gapMedium),
              ProfileAvatar(
                  name: profileName!, id: activeUserId ?? 0, radius: 12),
              SizedBox(width: context.gapSmall),
              Expanded(
                child: Text('当前用户 · $profileName',
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: context.accent,
                        ),
                    overflow: TextOverflow.ellipsis),
              ),
            ] else
              const Spacer(),
            Text('综合: ${(_average * 100).toStringAsFixed(1)}%',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      color: context.appColors.inkSecondary,
                    )),
          ],
        );
      },
    );
  }

  Widget _buildRadar(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final sz = constraints.maxWidth.clamp(0.0, 400.0);
        return Center(
          child: SizedBox(
            width: sz,
            height: sz,
            child: RadarChart(
                targetValues:
                    List.generate(10, (i) => user.getAbility(i).toDouble())),
          ),
        );
      },
    );
  }

  Widget _buildStats(BuildContext context, AppCoordinator coord) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('阅读统计', style: Theme.of(context).textTheme.titleLarge),
        SizedBox(height: context.gapMedium),
        StatsCard(stats: coord.getReadingStats()),
        SizedBox(height: context.gapXxl),
      ],
    );
  }

  Widget _buildReviewCard(BuildContext context, int count, int total) {
    // 入口卡形状取自 CardTheme：仅描边改用强调色以标识可进入的复习入口。
    final shape = _cardShapeWithBorder(context, context.accent);
    return Padding(
      padding: EdgeInsets.only(bottom: context.gapXxl),
      child: Card(
        margin: EdgeInsets.zero,
        shape: shape,
        child: InkWell(
          borderRadius: shape.borderRadius.resolve(Directionality.of(context)),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const ReviewListPage()),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Icon(Icons.assignment_late, size: 20, color: context.accent),
                SizedBox(width: context.gapMedium),
                Expanded(
                  child: Text(
                    '错题复习 · 共 $total 题 · $count 道到期',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: context.accent,
                        ),
                  ),
                ),
                Icon(Icons.chevron_right,
                    size: 20, color: context.appColors.inkSecondary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecentList(BuildContext context, AppCoordinator coord) {
    final records = coord.getRecentHistory();
    return RecentReadingList(
      records: records,
      onTap: (textId) {
        final ok = coord.loadTextForReading(textId);
        if (ok && context.mounted) {
          coord.navCtrl.switchPage(0);
        }
      },
    );
  }
}

/// 以 [CardThemeData.shape] 为基底的圆角矩形，仅替换描边颜色；
/// 主题未提供圆角矩形形状时回退到 4px 圆角。
RoundedRectangleBorder _cardShapeWithBorder(
    BuildContext context, Color borderColor) {
  final base = Theme.of(context).cardTheme.shape;
  if (base is RoundedRectangleBorder) {
    return base.copyWith(side: base.side.copyWith(color: borderColor));
  }
  return RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(4),
    side: BorderSide(color: borderColor),
  );
}
