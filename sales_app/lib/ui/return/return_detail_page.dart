import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/return.dart';
import '../../services/api_service.dart';
import '../../services/return_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 退货详情（原型 24）。
///
/// 全部数据来自真实 /sales/app/return/detail：状态/金额/时间线/明细/
/// 来源单/提交人/异常原因。撤回仅当 status==PENDING 且 allowedActions
/// 允许时展示；确认后 await 真实 /sales/app/return/cancel 并刷新，
/// 绝不本地伪改。金额脱敏 null 一律显示 —。
class ReturnDetailPage extends StatefulWidget {
  final String applyNo;
  final ReturnService? service;

  const ReturnDetailPage({super.key, required this.applyNo, this.service});

  @override
  State<ReturnDetailPage> createState() => _ReturnDetailPageState();
}

class _ReturnDetailPageState extends State<ReturnDetailPage> {
  late final ReturnService _service = widget.service ?? ReturnService.instance;

  ReturnDetail? _detail;
  bool _loading = true;
  bool _cancelling = false;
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
      final detail = await _service.detail(widget.applyNo);
      if (!mounted) return;
      setState(() => _detail = detail);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  BadgeKind _badgeKind(String status) => switch (status) {
    'PENDING' => BadgeKind.amber,
    'APPROVED' || 'INBOUND' => BadgeKind.green,
    'CONFIRMED' => BadgeKind.blue,
    'REJECTED' => BadgeKind.red,
    'CANCELLED' => BadgeKind.gray,
    'REVERSED' => BadgeKind.violet,
    _ => BadgeKind.gray,
  };

  bool get _canCancel {
    final detail = _detail;
    if (detail == null || detail.status != 'PENDING') return false;
    final action = detail.action('CANCEL');
    return action?.enabled == true;
  }

  Future<void> _cancel() async {
    final detail = _detail;
    if (detail == null || _cancelling) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('撤回退货申请'),
        content: const Text('撤回后本次申请作废，可重新发起退货。确认撤回？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('再想想'),
          ),
          TextButton(
            key: const Key('return-cancel-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认撤回', style: TextStyle(color: SalesColors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _cancelling = true);
    try {
      final result = await _service.cancel(detail.applyNo);
      if (!mounted) return;
      setState(() => _detail = result);
      toast(context, '已撤回');
    } catch (e) {
      if (!mounted) return;
      toast(context, ApiService.friendlyError(e), error: true);
      await _load();
    } finally {
      if (mounted) setState(() => _cancelling = false);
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
            AppNavBar(title: '退货详情', onBack: () => context.pop()),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _detail == null) {
      return const AppLoadingView(message: '加载退货详情…');
    }
    final detail = _detail;
    if (_error != null && detail == null) {
      return AppErrorView(message: _error!, onRetry: _load);
    }
    if (detail == null) {
      return const AppEmptyView('没有找到退货单', icon: Icons.inbox_outlined);
    }
    return Column(
      children: [
        Expanded(
          child: ListView(
            key: const Key('return-detail-scroll'),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            children: [
              _buildHeadCard(detail),
              _buildAmountCard(detail),
              _buildTimelineCard(detail),
              _buildItemsCard(detail),
              _buildReasonCard(detail),
              _buildNoteCard(detail),
            ],
          ),
        ),
        if (_canCancel) _buildBottomBar(),
      ],
    );
  }

  Widget _buildHeadCard(ReturnDetail detail) {
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AppBadge(detail.statusText, kind: _badgeKind(detail.status)),
              const SizedBox(width: 8),
              AppBadge(detail.modeText, kind: BadgeKind.violet),
              const Spacer(),
              Text(
                detail.createdAt.length >= 16
                    ? detail.createdAt.substring(5, 16)
                    : detail.createdAt,
                style: SalesText.t4,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            detail.applyNo,
            style: SalesText.t2.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            detail.customerName.isEmpty
                ? detail.customerCode
                : '${detail.customerName}（${detail.customerCode}）',
            style: SalesText.t3,
          ),
          const SizedBox(height: 4),
          Text(
            [
              if (detail.warehouse.isNotEmpty) detail.warehouse,
              if (detail.returnReason.isNotEmpty) '原因：${detail.returnReason}',
            ].join(' · '),
            style: SalesText.t4,
          ),
          if (detail.creatorName.isNotEmpty || detail.creatorCode.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '提交人：${detail.creatorName.isNotEmpty ? detail.creatorName : detail.creatorCode}${detail.creatorCode.isNotEmpty && detail.creatorName.isNotEmpty ? '（${detail.creatorCode}）' : ''}',
                style: SalesText.t4,
              ),
            ),
          if (detail.exceptionFlag && detail.exceptionReason.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: SalesColors.redSoft,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '异常审批：${detail.exceptionReason}',
                style: SalesText.t4.copyWith(color: SalesColors.red),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAmountCard(ReturnDetail detail) {
    final rows = <(String, double?)>[
      ('申请数量', detail.qty),
      ('申请金额', detail.amount),
      ('应退数量', detail.returnQty),
      ('应退金额', detail.returnAmount),
      ('实收数量', detail.inboundQty),
      ('实收金额', detail.inboundAmount),
    ];
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        children: [
          for (final (label, value) in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(label, style: SalesText.t4),
                  Text(
                    value == null ? '—' : formatMoneyCompact(value),
                    style: SalesText.t3,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTimelineCard(ReturnDetail detail) {
    if (detail.timeline.isEmpty) return const SizedBox.shrink();
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSectionTitle('流转记录'),
          const SizedBox(height: 10),
          for (var i = 0; i < detail.timeline.length; i++)
            _timelineRow(
              detail.timeline[i],
              isLast: i == detail.timeline.length - 1,
            ),
        ],
      ),
    );
  }

  Widget _timelineRow(ReturnTimelineEvent event, {required bool isLast}) {
    final done = event.state == 'done' || event.state == 'current';
    final current = event.state == 'current';
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 22,
            child: Column(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: current
                        ? SalesColors.brand
                        : done
                        ? SalesColors.green
                        : const Color(0xFFD8DDE5),
                  ),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(width: 2, color: const Color(0xFFE4E8EF)),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          event.title,
                          style: event.state == 'pending'
                              ? SalesText.t4
                              : SalesText.t3.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                        ),
                      ),
                      if (event.time.isNotEmpty)
                        Text(event.time, style: SalesText.t4),
                    ],
                  ),
                  if (event.subtitle.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(event.subtitle, style: SalesText.t4),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItemsCard(ReturnDetail detail) {
    if (detail.items.isEmpty) return const SizedBox.shrink();
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSectionTitle('退货明细'),
          const SizedBox(height: 4),
          for (var i = 0; i < detail.items.length; i++)
            _itemRow(detail.items[i], i < detail.items.length - 1),
        ],
      ),
    );
  }

  Widget _itemRow(ReturnDetailItem item, bool showDivider) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: showDivider
            ? const Border(bottom: BorderSide(color: SalesColors.line2))
            : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.goodsName, style: SalesText.t3),
                const SizedBox(height: 3),
                Text(
                  [
                    item.goodsCode,
                    if (item.spec.isNotEmpty) item.spec,
                    if (item.unitName.isNotEmpty) item.unitName,
                    if (item.batchNo.isNotEmpty) '批次${item.batchNo}',
                  ].join(' · '),
                  style: SalesText.t4,
                ),
                if (item.lineReason.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      '行原因：${item.lineReason}',
                      style: SalesText.t4.copyWith(color: SalesColors.ink2),
                    ),
                  ),
                if (item.priceAdjustReason.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      '改价原因：${item.priceAdjustReason}',
                      style: SalesText.t4.copyWith(color: SalesColors.amber),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                item.price == null ? '—' : formatMoneyCompact(item.price!),
                style: SalesText.t4,
              ),
              const SizedBox(height: 3),
              Text(
                item.qty == 0
                    ? '× —'
                    : '× ${formatQty(item.qty)}${item.unitName}',
                style: SalesText.t4,
              ),
              const SizedBox(height: 3),
              Text(
                item.amount == null ? '—' : formatMoneyCompact(item.amount!),
                style: SalesText.t3,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildReasonCard(ReturnDetail detail) {
    if (detail.remark.isEmpty && detail.sourceOutboundNo.isEmpty) {
      return const SizedBox.shrink();
    }
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (detail.sourceOutboundNo.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _kv('来源发货单', detail.sourceOutboundNo, isNo: true),
            ),
          if (detail.remark.isNotEmpty) _kv('补充说明', detail.remark),
        ],
      ),
    );
  }

  Widget _kv(String label, String value, {bool isNo = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 72, child: Text(label, style: SalesText.t4)),
          Expanded(
            child: Text(
              value,
              style: isNo
                  ? SalesText.t3.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    )
                  : SalesText.t3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoteCard(ReturnDetail detail) {
    final notes = <String>['实际入库后才冲减对应销售/应收，撤回或驳回不影响销售。', '超退与价格调整由服务端最终裁决。'];
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSectionTitle('说明'),
          const SizedBox(height: 8),
          for (final note in notes)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 5),
                    child: Icon(
                      Icons.info_outline,
                      size: 13,
                      color: SalesColors.ink3,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(child: Text(note, style: SalesText.t4)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBottomBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: const BoxDecoration(
        color: SalesColors.surface,
        border: Border(top: BorderSide(color: SalesColors.line2)),
      ),
      child: AppButton(
        key: const Key('return-cancel-button'),
        '撤回退货申请',
        kind: AppButtonKind.danger,
        block: true,
        busy: _cancelling,
        onPressed: _cancel,
      ),
    );
  }
}
