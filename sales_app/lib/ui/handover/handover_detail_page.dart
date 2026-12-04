import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/handover.dart';
import '../../services/api_service.dart';
import '../../services/handover_service.dart';
import '../../services/native_device_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/document_share_text.dart';
import '../../utils/money.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';
import 'handovers_page.dart';

/// 交账详情（原型 21）：只展示服务端交账、收款、定向分配和状态历史事实。
class HandoverDetailPage extends StatefulWidget {
  final String handoverNo;
  final HandoverRecord? initial;
  final HandoverService? service;
  final NativeDeviceService? deviceService;

  const HandoverDetailPage({
    super.key,
    required this.handoverNo,
    this.initial,
    this.service,
    this.deviceService,
  });

  @override
  State<HandoverDetailPage> createState() => _HandoverDetailPageState();
}

class _HandoverDetailPageState extends State<HandoverDetailPage> {
  late final HandoverService _service =
      widget.service ?? HandoverService.instance;
  late final NativeDeviceService _device =
      widget.deviceService ?? NativeDeviceService.instance;
  HandoverRecord? _record;
  String? _error;

  @override
  void initState() {
    super.initState();
    _record = widget.initial;
    if (_record == null) _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final result = await _service.detail(widget.handoverNo);
      if (mounted) setState(() => _record = result);
    } catch (e) {
      if (mounted) setState(() => _error = ApiService.friendlyError(e));
    }
  }

  void _back() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      context.go('/handovers');
    }
  }

  Future<void> _share(HandoverRecord record) async {
    try {
      await _device.shareText(
        text: handoverShareText(record),
        subject: '现金交账单 ${record.handoverNo}',
      );
    } catch (e) {
      if (mounted) {
        toast(context, ApiService.friendlyError(e), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final record = _record;
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: record?.handoverNo ?? widget.handoverNo,
              onBack: _back,
              trailing: record == null
                  ? null
                  : IconButton(
                      key: const Key('handover-detail-share'),
                      tooltip: '分享交账明细',
                      onPressed: () => _share(record),
                      icon: const Icon(Icons.ios_share, size: 19),
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                    ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _load,
                color: SalesColors.brand,
                child: record == null
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          SizedBox(
                            height: 520,
                            child: _error == null
                                ? const AppLoadingView()
                                : AppErrorView(
                                    message: _error!,
                                    onRetry: _load,
                                  ),
                          ),
                        ],
                      )
                    : ListView(
                        key: const Key('handover-detail-scroll'),
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                        children: [
                          _buildStatusCard(record),
                          const AppSectionTitle('进度'),
                          _buildTimeline(record),
                          AppSectionTitle('交账明细 · ${record.receiptCount} 笔'),
                          _buildReceipts(record),
                          _buildAmounts(record),
                          _buildStatusNote(record),
                        ],
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusCard(HandoverRecord record) {
    final title = switch (record.status) {
      'PENDING_CONFIRM' when record.hasDifference => '等待财务核对金额差异',
      'PENDING_CONFIRM' => '等待财务核对现金',
      'APPROVED' => '财务已确认，收款已定向核销',
      'REJECTED' => '交账已驳回，请核对后重新交账',
      _ => record.statusText,
    };
    return AppCard(
      key: const Key('handover-detail-status'),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                handoverStatusBadge(record),
                const SizedBox(height: 8),
                Text(title, style: SalesText.t2.copyWith(fontSize: 15)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text('实缴', style: SalesText.t4),
              const SizedBox(height: 4),
              Text(
                _money(record.actualAmountCents),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTimeline(HandoverRecord record) {
    final items = <_ProgressItem>[];
    if (record.status == 'PENDING_CONFIRM') {
      items.add(
        _ProgressItem(
          title: record.hasDifference ? '等待财务核对差异' : '财务核对中',
          subtitle: record.hasDifference
              ? '差异单不能自动核销，财务核对后可驳回重交'
              : '已提交，等待财务点钞并确认',
          current: true,
        ),
      );
    }
    for (final history in record.history.reversed) {
      items.add(
        _ProgressItem(
          title: switch (history.action) {
            'SUBMIT' => '已提交交账',
            'CONFIRM' => '财务已确认并定向核销',
            'REJECT' => '财务已驳回交账',
            _ => history.action,
          },
          subtitle: [
            _dateTime(history.createdAt),
            history.operatorName,
            history.remark,
          ].where((value) => value.isNotEmpty).join(' · '),
        ),
      );
    }
    if (items.isEmpty) {
      items.add(
        _ProgressItem(
          title: '已提交交账',
          subtitle: '${_dateTime(record.submittedAt)} · ${record.salesmanName}',
        ),
      );
    }
    return AppCard(
      margin: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i == items.length - 1 ? 0 : 16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    margin: const EdgeInsets.only(top: 4),
                    decoration: BoxDecoration(
                      color: items[i].current
                          ? SalesColors.brand
                          : SalesColors.green,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(items[i].title, style: SalesText.t2),
                        if (items[i].subtitle.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(items[i].subtitle, style: SalesText.t4),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildReceipts(HandoverRecord record) {
    return AppCard(
      margin: EdgeInsets.zero,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < record.receipts.length; i++)
            Container(
              key: Key(
                'handover-detail-receipt-${record.receipts[i].receiptNo}',
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                border: i < record.receipts.length - 1
                    ? const Border(bottom: BorderSide(color: SalesColors.line2))
                    : null,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          record.receipts[i].receiptNo,
                          overflow: TextOverflow.ellipsis,
                          style: SalesText.t2,
                        ),
                      ),
                      Text(
                        _money(record.receipts[i].amountCents),
                        style: SalesText.t2.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${record.receipts[i].customerName.isEmpty ? record.receipts[i].customerCode : record.receipts[i].customerName} · '
                    '${record.receipts[i].statusText}',
                    style: SalesText.t4,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _allocationText(record, record.receipts[i]),
                    style: SalesText.t4,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _allocationText(HandoverRecord record, HandoverReceipt receipt) {
    final arNos = receipt.arNos.isNotEmpty
        ? receipt.arNos
        : receipt.allocations.map((row) => row.arNo).toList();
    if (arNos.isEmpty) return '暂无应收分配快照';
    return switch (record.status) {
      'APPROVED' => '已定向核销 ${arNos.join('、')}',
      'REJECTED' when receipt.status == 'RECONCILED' =>
        '原分配 ${arNos.join('、')}；后续交账 ${receipt.currentHandoverNo} 已核销',
      'REJECTED' when receipt.status == 'PENDING_HANDOVER_CONFIRM' =>
        '原分配 ${arNos.join('、')}；后续交账 ${receipt.currentHandoverNo} 待财务确认',
      'REJECTED' when receipt.status == 'VOID' =>
        '原分配 ${arNos.join('、')}；收款已作废',
      'REJECTED' when receipt.status != 'PENDING_HANDOVER' =>
        '原分配 ${arNos.join('、')}；当前${receipt.statusText}',
      'REJECTED' => '原分配 ${arNos.join('、')}；应收仍锁定',
      _ => '确认后定向核销 ${arNos.join('、')}',
    };
  }

  Widget _buildAmounts(HandoverRecord record) {
    final accounts = record.receipts
        .map((row) => row.fundAccountName)
        .where((name) => name.isNotEmpty)
        .toSet()
        .join('、');
    return AppCard.p12(
      child: Column(
        children: [
          _kv('应交金额', _money(record.expectedAmountCents)),
          _kv('实缴金额', _money(record.actualAmountCents)),
          _kv(
            '差异',
            _money(record.differenceAmountCents),
            valueColor: record.hasDifference
                ? SalesColors.red
                : SalesColors.green,
          ),
          const Divider(height: 18, color: SalesColors.line2),
          _kv('收款账户', accounts.isEmpty ? '业务员现金（本人）' : accounts),
          _kv('提交时间', _dateTime(record.submittedAt)),
          if (record.confirmedAt.isNotEmpty)
            _kv('确认时间', _dateTime(record.confirmedAt)),
          if (record.confirmedBy.isNotEmpty) _kv('确认人', record.confirmedBy),
          if (record.remark.isNotEmpty) _kv('交账备注', record.remark),
          if (record.rejectReason.isNotEmpty)
            _kv('驳回原因', record.rejectReason, valueColor: SalesColors.red),
        ],
      ),
    );
  }

  Widget _buildStatusNote(HandoverRecord record) {
    final allReconciled =
        record.receipts.isNotEmpty &&
        record.receipts.every((row) => row.status == 'RECONCILED');
    final allPendingHandover =
        record.receipts.isNotEmpty &&
        record.receipts.every((row) => row.status == 'PENDING_HANDOVER');
    final (text, warning) = switch (record.status) {
      'APPROVED' => ('财务已确认交账，现金收款已自动审核并严格按应收分配快照定向核销，应收锁已解除。', false),
      'REJECTED' when allReconciled => (
        '本次交账的驳回历史保持不变；收款已随后续交账完成核销，应收锁已解除。',
        false,
      ),
      'REJECTED' when allPendingHandover => (
        '本次交账已驳回，收款单退回待交账；对应应收仍保持【结算中】，不能转为后台手工结算。',
        true,
      ),
      'REJECTED' => (
        '本次交账已驳回，不再执行核销；各收款的后续交账、审核和应收锁状态以本页逐笔回读为准。',
        true,
      ),
      _ when record.hasDifference => (
        '实缴与应交存在差异，本单不能自动确认核销。请与财务核对，驳回后重新选择收款单交账。',
        true,
      ),
      _ => ('财务确认后，这些现金收款单将自动审核并定向核销对应应收，同时解除【结算中】锁定。', true),
    };
    return AppCard.p12(
      backgroundColor: warning
          ? const Color(0xFFFFFBF2)
          : SalesColors.greenSoft,
      borderColor: warning ? const Color(0xFFF7E3C0) : SalesColors.greenSoft,
      child: Text(
        text,
        key: const Key('handover-detail-note'),
        style: TextStyle(
          fontSize: 12.5,
          height: 1.55,
          color: warning ? const Color(0xFF8A5D0C) : SalesColors.green,
        ),
      ),
    );
  }

  static String _money(int? cents) =>
      cents == null ? '¥—' : formatMoneySymbol(cents / 100);

  static String _dateTime(String value) {
    final text = value.replaceAll('T', ' ');
    return text.length >= 16 ? text.substring(0, 16) : text;
  }

  Widget _kv(String key, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 82, child: Text(key, style: SalesText.t4)),
          Expanded(
            child: Text(
              value.isEmpty ? '—' : value,
              textAlign: TextAlign.right,
              style: SalesText.t3.copyWith(
                color: valueColor ?? SalesColors.ink2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProgressItem {
  final String title;
  final String subtitle;
  final bool current;

  const _ProgressItem({
    required this.title,
    required this.subtitle,
    this.current = false,
  });
}
