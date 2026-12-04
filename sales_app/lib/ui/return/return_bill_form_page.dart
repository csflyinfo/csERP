import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../models/return.dart';
import '../../models/return_bill_draft.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/return_bill_draft_store.dart';
import '../../services/return_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../utils/uuid.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 按单退货（原型 23 退货表单）。
///
/// 真实来源明细（/sales/app/return/outbound/detail），每行 0..可退量
/// 步进/输入；整单原因 + 补充说明；预计退款按整数分累加（脱敏价 → —）；
/// 稳定 clientRequestId 草稿（ReturnBillDraftStore 单槽，与本单绑定），
/// 提交只在在线状态进行，成功才清同键草稿并进真实详情，失败保留可重试。
class ReturnBillFormPage extends StatefulWidget {
  final String outboundNo;
  final ReturnService? service;

  const ReturnBillFormPage({super.key, required this.outboundNo, this.service});

  @override
  State<ReturnBillFormPage> createState() => _ReturnBillFormPageState();
}

class _ReturnBillFormPageState extends State<ReturnBillFormPage> {
  static const _reasonOptions = ['临期', '破损', '滞销', '错发'];

  late final ReturnService _service = widget.service ?? ReturnService.instance;
  final ReturnBillDraftStore _store = ReturnBillDraftStore.instance;

  ReturnOutboundDetail? _detail;
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  String _clientRequestId = '';
  String _reason = '';
  final _remarkCtrl = TextEditingController();
  final Map<String, TextEditingController> _qtyCtrls = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _remarkCtrl.dispose();
    for (final c in _qtyCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _store.loadFromDisk();
      final detail = await _service.outboundDetail(widget.outboundNo);
      if (!mounted) return;
      setState(() => _detail = detail);
      _resolveDraft(detail);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 恢复本单草稿（同 outboundNo 才续用原幂等键，避免迟到响应误清新草稿）；
  /// 无草稿则新开幂等键。
  void _resolveDraft(ReturnOutboundDetail detail) {
    final draft = _store.current;
    final lines = detail.items;
    if (draft != null &&
        draft.outboundNo == detail.outboundNo &&
        draft.customerCode == detail.customerCode) {
      _clientRequestId = draft.clientRequestId;
      _reason = draft.returnReason;
      _remarkCtrl.text = draft.remark;
    } else {
      _clientRequestId = uuidV4();
    }
    for (final item in lines) {
      final qty = draft?.qtyOf(item.sourceDetailId) ?? 0;
      _qtyCtrls[item.sourceDetailId] = TextEditingController(
        text: qty == 0 ? '' : _qtyText(qty),
      );
    }
    _saveDraft(
      detail: detail,
      persist: draft == null || draft.outboundNo != detail.outboundNo,
    );
  }

  static String _qtyText(double qty) {
    if (qty == qty.roundToDouble()) return qty.round().toString();
    return qty
        .toStringAsFixed(2)
        .replaceAll(RegExp(r'0+$'), '')
        .replaceAll(RegExp(r'\.$'), '');
  }

  // ---------- 数量 ----------

  double _effectiveQty(ReturnOutboundItem item) {
    final ctrl = _qtyCtrls[item.sourceDetailId];
    if (ctrl == null) return 0;
    final parsed = double.tryParse(ctrl.text.trim());
    if (parsed == null || !parsed.isFinite || parsed <= 0) return 0;
    return parsed > item.returnableQty ? item.returnableQty : parsed;
  }

  double get _totalQty {
    final detail = _detail;
    if (detail == null) return 0;
    var sum = 0.0;
    for (final item in detail.items) {
      sum += _effectiveQty(item);
    }
    return sum;
  }

  int get _totalQtyCount =>
      _detail?.items.where((i) => _effectiveQty(i) > 0).length ?? 0;

  /// 预计退款（整数分累加）：任一行价格脱敏/非法 → null（显示 —）。
  int? get _refundCents {
    final detail = _detail;
    if (detail == null) return null;
    var total = 0;
    var qtySum = 0.0;
    for (final item in detail.items) {
      final qty = _effectiveQty(item);
      if (qty <= 0) continue;
      qtySum += qty;
      final cents = centsOf(item.price);
      if (cents == null) return null;
      total += (cents * qty).round();
    }
    if (qtySum <= 0) return null;
    return total;
  }

  void _setQty(ReturnOutboundItem item, double qty) {
    _qtyCtrls[item.sourceDetailId]?.text = qty <= 0 ? '' : _qtyText(qty);
    _saveDraft();
    setState(() {});
  }

  void _onQtyChanged(ReturnOutboundItem item, String value) {
    _saveDraft();
    setState(() {});
  }

  void _toggleReason(String reason) {
    _reason = _reason == reason ? '' : reason;
    _saveDraft();
    setState(() {});
  }

  void _saveDraft({ReturnOutboundDetail? detail, bool persist = true}) {
    if (!persist) return;
    final d = detail ?? _detail;
    if (d == null) return;
    _store.save(
      ReturnBillDraft(
        clientRequestId: _clientRequestId,
        outboundNo: d.outboundNo,
        customerCode: d.customerCode,
        customerName: d.customerName,
        returnReason: _reason,
        remark: _remarkCtrl.text.trim(),
        lines: [
          for (final item in d.items)
            if (_effectiveQty(item) > 0)
              ReturnBillDraftLine(
                sourceDetailId: item.sourceDetailId,
                goodsCode: item.goodsCode,
                unitLevel: item.unitLevel,
                qty: _effectiveQty(item),
              ),
        ],
        updatedAt: DateTime.now().toIso8601String(),
      ),
    );
  }

  // ---------- 提交 ----------

  Future<void> _submit() async {
    final detail = _detail;
    if (detail == null || _submitting) return;
    final reason = _reason.trim();
    if (reason.isEmpty) {
      toast(context, '请选择退货原因');
      return;
    }
    final items = [
      for (final item in detail.items)
        if (_effectiveQty(item) > 0)
          {
            'sourceDetailId': item.sourceDetailId,
            'goodsCode': item.goodsCode,
            'unitLevel': item.unitLevel,
            'qty': _effectiveQty(item),
          },
    ];
    if (items.isEmpty) {
      toast(context, '请先填写退货数量');
      return;
    }
    setState(() => _submitting = true);
    try {
      final result = await _service.create(
        clientRequestId: _clientRequestId,
        returnMode: 'BY_BILL',
        customerCode: detail.customerCode,
        sourceOutboundNo: detail.outboundNo,
        returnReason: reason,
        remark: _remarkCtrl.text.trim(),
        items: items,
      );
      // 只有本次提交成功才清同键草稿；失败保留，同键重试不会双单。
      await _store.clear(_clientRequestId);
      if (!mounted) return;
      context.pushReplacement('/return/${Uri.encodeComponent(result.applyNo)}');
    } catch (e) {
      if (!mounted) return;
      toast(context, ApiService.friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(title: '退货申请', onBack: () => context.pop()),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const AppLoadingView(message: '加载来源发货单…');
    }
    final detail = _detail;
    if (_error != null && detail == null) {
      return AppErrorView(message: _error!, onRetry: _load);
    }
    if (detail == null) {
      return const AppEmptyView('没有找到发货单', icon: Icons.inbox_outlined);
    }
    final items = detail.items;
    return Column(
      children: [
        Expanded(
          child: ListView(
            key: const Key('return-bill-scroll'),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
            children: [
              _buildHeadCard(detail),
              if (items.isEmpty)
                const AppCard.p12(
                  child: AppEmptyView(
                    '该发货单已无可退数量',
                    icon: Icons.check_circle_outline,
                  ),
                )
              else ...[
                _buildItemsCard(detail),
                _buildReasonCard(),
                _buildRemarkCard(),
                _buildAmountCard(),
              ],
            ],
          ),
        ),
        if (items.isNotEmpty) _buildBottomBar(),
      ],
    );
  }

  Widget _buildHeadCard(ReturnOutboundDetail detail) {
    final loginWarehouse = AuthService.instance.warehouseName;
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(detail.outboundNo, style: SalesText.t2)),
              AppBadge(
                detail.sourceAgeDays > 30 ? '超30天' : '可退',
                kind: detail.sourceAgeDays > 30
                    ? BadgeKind.amber
                    : BadgeKind.green,
              ),
            ],
          ),
          const SizedBox(height: 8),
          _kv(
            '客户',
            detail.customerName.isEmpty
                ? detail.customerCode
                : '${detail.customerName}（${detail.customerCode}）',
          ),
          _kv('出库日期', detail.billDate),
          _kv('登录仓', loginWarehouse.isEmpty ? '—' : loginWarehouse),
          if (detail.warehouse.isNotEmpty) _kv('自提到仓', detail.warehouse),
          if (detail.totalAmount != null)
            _kv('原单金额', '¥${formatMoneyCompact(detail.totalAmount!)}'),
        ],
      ),
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 72, child: Text(label, style: SalesText.t4)),
          Expanded(child: Text(value, style: SalesText.t3)),
        ],
      ),
    );
  }

  Widget _buildItemsCard(ReturnOutboundDetail detail) {
    return AppCard(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 2),
            child: Row(
              children: [
                const Expanded(child: AppSectionTitle('退货明细')),
                TextButton(
                  key: const Key('return-bill-fill-all'),
                  onPressed: () {
                    for (final item in detail.items) {
                      if (item.returnableQty > 0) {
                        _setQty(item, item.returnableQty);
                      }
                    }
                  },
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: SalesColors.brand,
                  ),
                  child: const Text('全部退货'),
                ),
              ],
            ),
          ),
          for (var i = 0; i < detail.items.length; i++)
            _itemRow(detail.items[i], i < detail.items.length - 1),
        ],
      ),
    );
  }

  Widget _itemRow(ReturnOutboundItem item, bool showDivider) {
    final qty = _effectiveQty(item);
    final amount = item.price == null
        ? null
        : (centsOf(item.price)! * qty).round();
    return Container(
      key: Key('return-bill-item-${item.sourceDetailId}'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        border: showDivider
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
                  item.goodsName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t2,
                ),
              ),
              Text(
                '可退 ${_qtyText(item.returnableQty)}${item.unitName}',
                style: SalesText.t4,
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            [
              item.goodsCode,
              if (item.spec.isNotEmpty) item.spec,
              if (item.unitName.isNotEmpty) item.unitName,
            ].join(' · '),
            style: SalesText.t4,
          ),
          if (item.batchNo.isNotEmpty || item.productionDate.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '批次 ${item.batchNo}${item.productionDate.isEmpty ? '' : ' · ${item.productionDate}'}',
                style: SalesText.t4,
              ),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  item.price == null
                      ? '单价 —'
                      : '单价 ¥${formatMoneyCompact(item.price!)}',
                  style: SalesText.t4,
                ),
              ),
              Text(
                key: Key('return-bill-amount-${item.sourceDetailId}'),
                amount == null
                    ? '小计 —'
                    : '小计 ¥${formatMoneyCentsCompact(amount)}',
                style: SalesText.t4,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _stepButton(
                key: Key('return-bill-minus-${item.sourceDetailId}'),
                icon: Icons.remove,
                onTap: qty > 0 ? () => _setQty(item, qty - 1) : null,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 40,
                  child: TextField(
                    key: Key('return-bill-qty-${item.sourceDetailId}'),
                    controller: _qtyCtrls[item.sourceDetailId],
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                        RegExp(r'^\d{0,5}(\.\d{0,2})?'),
                      ),
                    ],
                    onChanged: (v) => _onQtyChanged(item, v),
                    textAlign: TextAlign.center,
                    style: SalesText.t2,
                    decoration: InputDecoration(
                      hintText: '0',
                      hintStyle: SalesText.t4,
                      contentPadding: EdgeInsets.zero,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: SalesColors.line2),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: SalesColors.line2),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: SalesColors.brand),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              _stepButton(
                key: Key('return-bill-plus-${item.sourceDetailId}'),
                icon: Icons.add,
                onTap: qty < item.returnableQty
                    ? () => _setQty(item, qty + 1)
                    : null,
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 40,
                child: OutlinedButton(
                  key: Key('return-bill-fill-${item.sourceDetailId}'),
                  onPressed: item.returnableQty > 0
                      ? () => _setQty(item, item.returnableQty)
                      : null,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: SalesColors.brand,
                    side: const BorderSide(color: SalesColors.btnLineBorder),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: const Text('全退', style: TextStyle(fontSize: 13)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stepButton({
    required Key key,
    required IconData icon,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: onTap == null
              ? const Color(0xFFF1F3F7)
              : SalesColors.brandSoft,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: onTap == null ? SalesColors.line2 : const Color(0xFFDCE8FD),
          ),
        ),
        child: Icon(
          icon,
          size: 18,
          color: onTap == null ? SalesColors.ink3 : SalesColors.brand,
        ),
      ),
    );
  }

  Widget _buildReasonCard() {
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSectionTitle('整单退货原因'),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final reason in _reasonOptions) _reasonChip(reason),
            ],
          ),
        ],
      ),
    );
  }

  Widget _reasonChip(String reason) {
    final selected = _reason == reason;
    return InkWell(
      key: Key('return-bill-reason-$reason'),
      onTap: () => _toggleReason(reason),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? SalesColors.brand : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? SalesColors.brand : SalesColors.line2,
          ),
        ),
        child: Text(
          reason,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: selected ? Colors.white : SalesColors.ink2,
          ),
        ),
      ),
    );
  }

  Widget _buildRemarkCard() {
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSectionTitle('补充说明'),
          const SizedBox(height: 8),
          TextField(
            key: const Key('return-bill-remark'),
            controller: _remarkCtrl,
            maxLines: 3,
            maxLength: 200,
            onChanged: (_) => _saveDraft(),
            style: const TextStyle(fontSize: 14, color: SalesColors.ink),
            decoration: InputDecoration(
              hintText: '选填，如破损数量、临期批次等',
              hintStyle: const TextStyle(
                fontSize: 14,
                color: SalesColors.placeholder,
              ),
              filled: true,
              fillColor: const Color(0xFFF7F8FA),
              counterText: '',
              contentPadding: const EdgeInsets.all(12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAmountCard() {
    final refund = _refundCents;
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text('预计退款', style: SalesText.t3),
          Text(
            key: const Key('return-bill-refund'),
            refund == null ? '—' : formatMoneyCentsSymbol(refund),
            style: SalesText.t1.copyWith(
              color: SalesColors.ink,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomBar() {
    final refund = _refundCents;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: const BoxDecoration(
        color: SalesColors.surface,
        border: Border(top: BorderSide(color: SalesColors.line2)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '共 $_totalQtyCount 项 · 合计 ${_qtyText(_totalQty)}',
                  style: SalesText.t4,
                ),
                const SizedBox(height: 2),
                Text(
                  '预计退款 ${refund == null ? '—' : formatMoneyCentsSymbol(refund)}',
                  style: SalesText.t2,
                ),
              ],
            ),
          ),
          AppButton(
            key: const Key('return-bill-submit'),
            '提交退货申请',
            block: false,
            busy: _submitting,
            onPressed: _totalQty > 0 ? _submit : null,
          ),
        ],
      ),
    );
  }
}
