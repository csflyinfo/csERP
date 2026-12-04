import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/visit_record.dart';
import '../../services/api_service.dart';
import '../../services/visit_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 拜访记录（原型屏 33）：期间筛选、统计卡与明细。
///
/// 期间只取服务端枚举 THIS_WEEK/LAST_WEEK/THIS_MONTH；仅打卡未完成
/// （VISITING）记录由服务端标记 validVisit=false 并单独统计，页面只
/// 提示「仅打卡」，不提供伪完成入口。点任意行进入真实结果详情
/// （/visit/record/:recordId，本人隔离由服务端校验）。
class VisitRecordsPage extends StatefulWidget {
  final VisitService? service;

  const VisitRecordsPage({super.key, this.service});

  @override
  State<VisitRecordsPage> createState() => _VisitRecordsPageState();
}

class _VisitRecordsPageState extends State<VisitRecordsPage> {
  static const _periods = [
    ('THIS_WEEK', '本周'),
    ('LAST_WEEK', '上周'),
    ('THIS_MONTH', '本月'),
  ];

  late final VisitService _service = widget.service ?? VisitService.instance;
  String _period = 'THIS_WEEK';
  VisitRecordsData? _data;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _service.records(period: _period);
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = ApiService.friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: '拜访记录',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            SizedBox(
              height: 47,
              child: ListView.separated(
                key: const Key('visit-records-period-tabs'),
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                itemCount: _periods.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final period = _periods[index];
                  return ChoiceChip(
                    key: Key('visit-records-period-${period.$1}'),
                    label: Text(period.$2),
                    selected: _period == period.$1,
                    onSelected: (_) {
                      if (_period == period.$1) return;
                      setState(() => _period = period.$1);
                      _load();
                    },
                  );
                },
              ),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const SizedBox(height: 300, child: AppLoadingView());
    }
    if (_error != null) {
      return SizedBox(
        height: 400,
        child: AppErrorView(message: _error!, onRetry: _load),
      );
    }
    final data = _data;
    if (data == null) {
      return const SizedBox(
        height: 400,
        child: AppEmptyView('暂无拜访记录', icon: Icons.history_outlined),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      color: SalesColors.brand,
      child: ListView(
        key: const Key('visit-records-scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          _buildStats(data.stats),
          const SizedBox(height: 12),
          if (data.records.isEmpty)
            const SizedBox(
              height: 220,
              child: AppEmptyView('该期间暂无拜访记录', icon: Icons.history_outlined),
            )
          else
            AppCard(
              margin: EdgeInsets.zero,
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (var i = 0; i < data.records.length; i++)
                    _RecordRow(
                      record: data.records[i],
                      showDivider: i < data.records.length - 1,
                      onTap: () => context.push(
                        '/visit/record/${Uri.encodeComponent(data.records[i].recordId)}',
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStats(VisitRecordsStats stats) {
    final rateText = stats.completionRate == null
        ? '—'
        : '${stats.completionRate}%';
    return AppCard(
      margin: EdgeInsets.zero,
      child: Row(
        children: [
          _stat('有效拜访', '${stats.validCount}', SalesColors.green),
          _divider(),
          _stat('仅打卡', '${stats.checkinOnlyCount}', SalesColors.red),
          _divider(),
          _stat('计划完成率', rateText, SalesColors.brand),
        ],
      ),
    );
  }

  Widget _stat(String label, String value, Color color) => Expanded(
    child: Column(
      children: [
        Text(
          value,
          style: SalesText.t1.copyWith(
            color: color,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(label, style: SalesText.t4),
      ],
    ),
  );

  Widget _divider() => Container(width: 1, height: 30, color: SalesColors.line);
}

class _RecordRow extends StatelessWidget {
  final VisitRecordItem record;
  final bool showDivider;
  final VoidCallback onTap;

  const _RecordRow({
    required this.record,
    required this.showDivider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final checkinOnly = record.status == 'VISITING';
    return Container(
      key: Key('visit-record-row-${record.recordId}'),
      decoration: BoxDecoration(
        border: showDivider
            ? const Border(bottom: BorderSide(color: SalesColors.line2))
            : null,
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: checkinOnly
                      ? SalesColors.redSoft
                      : record.validVisit
                      ? SalesColors.greenSoft
                      : SalesColors.amberSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  checkinOnly
                      ? '卡'
                      : record.validVisit
                      ? '✓'
                      : '访',
                  style: TextStyle(
                    color: checkinOnly
                        ? SalesColors.red
                        : record.validVisit
                        ? SalesColors.green
                        : SalesColors.amber,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            record.customerName,
                            overflow: TextOverflow.ellipsis,
                            style: SalesText.t2,
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (checkinOnly)
                          const AppBadge.red('仅打卡')
                        else if (record.validVisit)
                          const AppBadge.green('有效拜访')
                        else
                          const AppBadge.amber('不计有效'),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        record.checkinTime,
                        if (record.leaveTime.isNotEmpty)
                          '~ ${record.leaveTime}',
                      ].join(' '),
                      style: SalesText.t4,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (record.resultLabels.isNotEmpty)
                          record.resultLabels.join('、'),
                        if (record.planSource == 'SELF') '自建计划',
                        if (record.planSource == 'ADMIN') '后台计划',
                        if (record.photoCount > 0) '${record.photoCount} 张照片',
                      ].join(' · '),
                      style: SalesText.t3,
                    ),
                    if (checkinOnly) ...[
                      const SizedBox(height: 2),
                      const Text(
                        '仅打卡未完成：需回到该客户完成离店结果后才计有效拜访。',
                        style: SalesText.t4,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
