import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/visit_plan.dart';
import '../../services/api_service.dart';
import '../../services/visit_plan_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 拜访计划（原型屏 25 / 方案 A3）：未来 7 天、今天统计与签到入口。
///
/// 计划状态只展示服务端定义（PENDING 待拜访 / VISITING 拜访中 /
/// COMPLETED 已完成）。后台代建（ADMIN）只锁编辑（整次保存/快速加入），
/// 本人签到不受影响；已执行明细凭服务端返回的 visit_record_id 提供
/// 真实入口：拜访中 → 继续离店，已完成 → 查看结果详情，本地不猜测单号。
///
/// 从签到/离店/详情流程返回本页时等待 push 结束并静默刷新，保证列表与
/// 服务端状态一致（签到后显示拜访中、离店后显示已完成）。
class VisitPlanPage extends StatefulWidget {
  final VisitPlanService? service;
  final void Function(VisitPlanItem item)? onCheckin;

  /// 消息深链携带的服务端计划号；仅在首次成功加载时定位一次。
  final String? initialPlanId;

  const VisitPlanPage({
    super.key,
    this.service,
    this.onCheckin,
    this.initialPlanId,
  });

  @override
  State<VisitPlanPage> createState() => _VisitPlanPageState();
}

class _VisitPlanPageState extends State<VisitPlanPage> {
  late final VisitPlanService _service =
      widget.service ?? VisitPlanService.instance;
  VisitPlansData? _data;
  bool _loading = true;
  String? _error;
  int _selectedDay = 0;
  bool _initialPlanHandled = false;
  String? _deepLinkError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final data = await _service.list();
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
        _error = null;
        if (!_initialPlanHandled) {
          _initialPlanHandled = true;
          final planId = widget.initialPlanId?.trim() ?? '';
          if (planId.isNotEmpty) {
            final index = data.days.indexWhere((day) => day.planId == planId);
            if (index >= 0) {
              _selectedDay = index;
            } else {
              _deepLinkError = '未找到关联的拜访计划，可能已超出未来 7 天范围';
            }
          }
        }
      });
    } catch (e) {
      if (mounted && !silent) {
        setState(() {
          _loading = false;
          _error = ApiService.friendlyError(e);
        });
      }
      // 静默刷新失败保留旧数据，不打断用户浏览。
    }
  }

  Future<void> _checkin(VisitPlanItem item) async {
    if (widget.onCheckin != null) {
      widget.onCheckin!(item);
      return;
    }
    await context.push(
      '/visit/checkin'
      '?customerCode=${Uri.encodeComponent(item.customerCode)}'
      '&customerName=${Uri.encodeComponent(item.customerName)}',
    );
    if (mounted) await _load(silent: true);
  }

  /// 继续离店：拜访中明细凭服务端真实 recordId 打开离店结果页。
  Future<void> _continueVisit(VisitPlanItem item) async {
    await context.push(
      '/visit/result'
      '?recordId=${Uri.encodeComponent(item.recordId)}'
      '&customerCode=${Uri.encodeComponent(item.customerCode)}'
      '&customerName=${Uri.encodeComponent(item.customerName)}',
    );
    if (mounted) await _load(silent: true);
  }

  /// 查看结果详情：已完成明细凭服务端真实 recordId 打开只读详情页。
  Future<void> _openDetail(VisitPlanItem item) async {
    await context.push('/visit/record/${Uri.encodeComponent(item.recordId)}');
    if (mounted) await _load(silent: true);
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
              title: '拜访计划',
              onBack: () {
                if (context.canPop()) {
                  context.pop();
                } else {
                  context.go('/home');
                }
              },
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
    final days = _data?.days ?? const <VisitPlanDay>[];
    if (days.isEmpty) {
      return const SizedBox(
        height: 400,
        child: AppEmptyView('暂无计划数据', icon: Icons.event_note_outlined),
      );
    }
    return Column(
      children: [
        if (_deepLinkError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: AppCard(
              margin: EdgeInsets.zero,
              child: Row(
                children: [
                  const Icon(
                    Icons.info_outline,
                    size: 18,
                    color: SalesColors.amber,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_deepLinkError!, style: SalesText.t4)),
                ],
              ),
            ),
          ),
        SizedBox(
          height: 52,
          child: ListView.separated(
            key: const Key('visit-plan-day-strip'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            itemCount: days.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, index) {
              final day = days[index];
              final pendingCount = day.items.where((i) => i.pending).length;
              final executing = day.items.where((i) => i.visiting).length;
              return ChoiceChip(
                key: Key('visit-plan-day-$index'),
                label: Text(
                  dayLabel(index) +
                      (day.items.isEmpty
                          ? ''
                          : ' ${day.items.length}家'
                                '${executing > 0 ? '·$executing进行' : ''}'
                                '${pendingCount > 0 ? '·$pendingCount待' : ''}'),
                ),
                selected: _selectedDay == index,
                onSelected: (_) {
                  setState(() => _selectedDay = index);
                },
              );
            },
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            color: SalesColors.brand,
            child: ListView(
              key: const Key('visit-plan-scroll'),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                if (_selectedDay == 0) _buildTodayStats(days[0]),
                _buildDaySection(days[_selectedDay]),
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: AppButton(
              '安排拜访计划',
              block: true,
              onPressed: () async {
                final date = _data?.days[_selectedDay].date;
                final saved = await context.push<bool>(
                  '/visit/plan/add${date == null ? '' : '?date=$date'}',
                );
                if (saved == true) await _load();
              },
            ),
          ),
        ),
      ],
    );
  }

  String dayLabel(int index) {
    final day = _data!.days[index];
    final date = DateTime.tryParse(day.date);
    if (date == null) return day.date;
    final weekday = switch (date.weekday) {
      DateTime.monday => '周一',
      DateTime.tuesday => '周二',
      DateTime.wednesday => '周三',
      DateTime.thursday => '周四',
      DateTime.friday => '周五',
      DateTime.saturday => '周六',
      _ => '周日',
    };
    if (index == 0) return '今天 $weekday';
    if (index == 1) return '明天 $weekday';
    return '${date.month}月${date.day}日 $weekday';
  }

  Widget _buildTodayStats(VisitPlanDay today) {
    final items = today.items;
    final total = items.length;
    final completed = items.where((i) => i.completed).length;
    final visiting = items.where((i) => i.visiting).length;
    final pending = items.where((i) => i.pending).length;
    final rate = total == 0 ? 0 : (completed * 100 / total).round();
    return AppCard(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '今日计划 $total 家 · 已完成 $completed 家 · 待拜访 $pending 家'
                  '${visiting > 0 ? ' · $visiting 家在拜访中' : ''}',
                  style: SalesText.t2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              key: const Key('visit-plan-today-progress'),
              value: total == 0 ? 0 : completed / total,
              minHeight: 6,
              backgroundColor: SalesColors.brandSoft,
              color: SalesColors.brand,
            ),
          ),
          const SizedBox(height: 4),
          Text('完成率 $rate%', style: SalesText.t4),
        ],
      ),
    );
  }

  Widget _buildDaySection(VisitPlanDay day) {
    if (day.items.isEmpty) {
      return const SizedBox(
        height: 220,
        child: AppEmptyView('当天暂无拜访计划', icon: Icons.event_note_outlined),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (day.adminCreated) ...[
          const SizedBox(height: 12),
          AppCard(
            margin: EdgeInsets.zero,
            backgroundColor: SalesColors.amberSoft,
            child: Row(
              children: [
                const Icon(
                  Icons.lock_outline,
                  size: 15,
                  color: SalesColors.amber,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '该日计划由后台代建，如需调整请联系后台',
                    style: SalesText.t3.copyWith(color: SalesColors.amber),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (day.remark.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('备注：${day.remark}', style: SalesText.t3),
        ],
        const SizedBox(height: 12),
        AppCard(
          margin: EdgeInsets.zero,
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < day.items.length; i++)
                _PlanItemRow(
                  index: i,
                  item: day.items[i],
                  showDivider: i < day.items.length - 1,
                  allowCheckin: _selectedDay == 0,
                  onCheckin: () => _checkin(day.items[i]),
                  onContinue: () => _continueVisit(day.items[i]),
                  onDetail: () => _openDetail(day.items[i]),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PlanItemRow extends StatelessWidget {
  final int index;
  final VisitPlanItem item;
  final bool showDivider;
  final bool allowCheckin;
  final VoidCallback onCheckin;
  final VoidCallback onContinue;
  final VoidCallback onDetail;

  const _PlanItemRow({
    required this.index,
    required this.item,
    required this.showDivider,
    required this.allowCheckin,
    required this.onCheckin,
    required this.onContinue,
    required this.onDetail,
  });

  @override
  Widget build(BuildContext context) {
    final order = Container(
      width: 26,
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: SalesColors.brandSoft,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '${index + 1}',
        style: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: SalesColors.brand,
        ),
      ),
    );
    return Container(
      key: Key('visit-plan-item-${item.itemId}'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        border: showDivider
            ? const Border(bottom: BorderSide(color: SalesColors.line2))
            : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          order,
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.customerName,
                        overflow: TextOverflow.ellipsis,
                        style: SalesText.t2,
                      ),
                    ),
                    const SizedBox(width: 6),
                    visitPlanStatusBadge(item),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (item.address.isNotEmpty) item.address,
                    if (item.plannedAt.isNotEmpty) '计划 ${item.plannedAt}',
                    if (item.remark.isNotEmpty) item.remark,
                  ].join(' · '),
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
          if (item.pending && allowCheckin) ...[
            // ADMIN 只锁编辑；签到始终写入当天计划，未来日期不提供入口。
            const SizedBox(width: 8),
            AppButton(
              '签到',
              kind: AppButtonKind.ghost,
              height: 32,
              fontSize: 13,
              onPressed: onCheckin,
            ),
          ] else if (item.visiting) ...[
            if (item.recordId.isNotEmpty) ...[
              const SizedBox(width: 8),
              AppButton(
                '继续离店',
                kind: AppButtonKind.ghost,
                height: 32,
                fontSize: 13,
                onPressed: onContinue,
              ),
            ] else ...[
              const SizedBox(width: 8),
              const Text('已签到，等待完成离店', style: SalesText.t4),
            ],
          ] else if (item.completed && item.recordId.isNotEmpty) ...[
            const SizedBox(width: 8),
            AppButton(
              '查看详情',
              kind: AppButtonKind.ghost,
              height: 32,
              fontSize: 13,
              onPressed: onDetail,
            ),
          ],
        ],
      ),
    );
  }
}

AppBadge visitPlanStatusBadge(VisitPlanItem item) {
  if (item.completed) return const AppBadge.green('已完成');
  if (item.visiting) return const AppBadge.amber('拜访中');
  return const AppBadge.blue('待拜访');
}
