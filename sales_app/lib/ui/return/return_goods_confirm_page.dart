import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/return_service.dart';
import '../../state/return_session.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 按品退货确认（原型 38）。
///
/// 客户/登录仓/自提到仓/行数量/默认退货价；改价必须真实输入且
/// 调整原因必填（ReturnSession.setPrice 拒绝非法值）；行原因与整单
/// 原因真实进入请求；独立退货草稿 + 稳定幂等键，提交成功才
/// complete() 清同键草稿并进真实详情，失败保留可重试。
/// 金额用整数分累加，脱敏/非法价格为 null 显示 —，绝不伪 0。
class ReturnGoodsConfirmPage extends StatefulWidget {
  final ReturnService? service;

  const ReturnGoodsConfirmPage({super.key, this.service});

  @override
  State<ReturnGoodsConfirmPage> createState() => _ReturnGoodsConfirmPageState();
}

class _ReturnGoodsConfirmPageState extends State<ReturnGoodsConfirmPage> {
  static const _reasonOptions = ['质量问题', '临期', '破损', '多订/错订', '其他'];

  late final ReturnService _service = widget.service ?? ReturnService.instance;
  final ReturnSession _session = ReturnSession.instance;

  bool _submitting = false;

  String get _orderReason => _session.returnReason;

  // ---------- 改价 ----------

  Future<void> _openPriceDialog(ReturnCartLine line) async {
    final priceCtrl = TextEditingController(
      text: line.price == null ? '' : formatMoneyCents(centsOf(line.price!)!),
    );
    final reasonCtrl = TextEditingController(
      text: line.priceAdjustReason ?? '',
    );
    var error = '';
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('调整退货价'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${line.goodsName} · ${line.unitName}', style: SalesText.t3),
              const SizedBox(height: 12),
              TextField(
                key: const Key('return-goods-confirm-price-input'),
                controller: priceCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(
                    RegExp(r'^\d{0,6}(\.\d{0,2})?'),
                  ),
                ],
                style: const TextStyle(fontSize: 15, color: SalesColors.ink),
                decoration: InputDecoration(
                  labelText: '调整后单价（元）',
                  hintText: line.price == null ? '原价不可见，请如实填写' : '如 12.50',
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
              const SizedBox(height: 10),
              TextField(
                key: const Key('return-goods-confirm-price-reason'),
                controller: reasonCtrl,
                maxLength: 50,
                style: const TextStyle(fontSize: 15, color: SalesColors.ink),
                decoration: InputDecoration(
                  labelText: '调整原因（必填）',
                  counterText: '',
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
              if (error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    error,
                    style: SalesText.t4.copyWith(color: SalesColors.red),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              key: const Key('return-goods-confirm-price-ok'),
              onPressed: () {
                final price = double.tryParse(priceCtrl.text.trim());
                final reason = reasonCtrl.text.trim();
                if (price == null || !price.isFinite || price <= 0) {
                  setDialogState(() => error = '请输入有效单价（大于 0）');
                  return;
                }
                if (reason.isEmpty) {
                  setDialogState(() => error = '调整原因必填');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('确认'),
            ),
          ],
        ),
      ),
    );
    if (result == true && mounted) {
      final price = double.tryParse(priceCtrl.text.trim());
      final reason = reasonCtrl.text.trim();
      if (price == null ||
          !_session.setPrice(
            line.goodsCode,
            line.unitLevel,
            price: price,
            adjustReason: reason,
          )) {
        toast(context, '价格无效或原因缺失', error: true);
      } else {
        toast(context, '已调整退货价');
      }
      setState(() {});
    }
  }

  // ---------- 提交 ----------

  Future<void> _submit() async {
    if (_submitting) return;
    if (_session.lines.isEmpty) return;
    if (_orderReason.isEmpty) {
      toast(context, '请选择整单退货原因');
      return;
    }
    final rid = _session.clientRequestId;
    final code = _session.customerCode;
    if (rid == null || code == null) return;
    setState(() => _submitting = true);
    try {
      final result = await _service.create(
        clientRequestId: rid,
        returnMode: 'BY_GOODS',
        customerCode: code,
        returnReason: _orderReason,
        items: _session.createItems,
      );
      // 成功才清同键草稿并结束会话；失败保留，同键重试不双单。
      await _session.complete();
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
            AppNavBar(title: '确认退货', onBack: () => context.pop()),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (!_session.active) {
      return AppErrorView(
        message: '退货会话已结束\n请从「按品退货」重新选品',
        onRetry: () => context.pop(),
      );
    }
    return Column(
      children: [
        Expanded(
          child: ListView(
            key: const Key('return-goods-confirm-scroll'),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
            children: [
              _buildHeadCard(),
              _buildLinesCard(),
              _buildOrderReasonCard(),
              _buildAmountCard(),
            ],
          ),
        ),
        _buildBottomBar(),
      ],
    );
  }

  Widget _buildHeadCard() {
    final loginWarehouse = AuthService.instance.warehouseName;
    final pickWarehouse = _session.warehouse ?? '';
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _kv(
            '客户',
            '${_session.customerName ?? ''}（${_session.customerCode ?? ''}）',
          ),
          _kv('登录仓', loginWarehouse.isEmpty ? '—' : loginWarehouse),
          _kv('自提到仓', pickWarehouse.isEmpty ? '—' : pickWarehouse),
        ],
      ),
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 72, child: Text(label, style: SalesText.t4)),
          Expanded(child: Text(value, style: SalesText.t3)),
        ],
      ),
    );
  }

  Widget _buildLinesCard() {
    final lines = _session.lines;
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSectionTitle('退货明细'),
          const SizedBox(height: 4),
          for (var i = 0; i < lines.length; i++)
            _lineCard(lines[i], i < lines.length - 1),
        ],
      ),
    );
  }

  Widget _lineCard(ReturnCartLine line, bool showDivider) {
    final amount = line.amountCents;
    final adjusted = line.priceAdjusted;
    return Container(
      key: Key('return-goods-confirm-line-${line.goodsCode}-${line.unitLevel}'),
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: showDivider
            ? const Border(bottom: BorderSide(color: SalesColors.line2))
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(line.goodsName, style: SalesText.t3),
                    const SizedBox(height: 3),
                    Text(
                      [
                        line.goodsCode,
                        if (line.spec != null && line.spec!.isNotEmpty)
                          line.spec!,
                        line.unitName,
                      ].join(' · '),
                      style: SalesText.t4,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '× ${formatQty(line.qty)}',
                    style: SalesText.t3.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    key: Key(
                      'return-goods-confirm-line-amount-${line.goodsCode}-${line.unitLevel}',
                    ),
                    amount == null ? '—' : formatMoneyCentsCompact(amount),
                    style: SalesText.t4,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  adjusted
                      ? '调整价 ¥${formatMoneyCompact(line.price!)}'
                      : line.price == null
                      ? '默认价 —'
                      : '默认价 ¥${formatMoneyCompact(line.price!)}',
                  style: SalesText.t4,
                ),
              ),
              TextButton(
                key: Key(
                  'return-goods-confirm-price-${line.goodsCode}-${line.unitLevel}',
                ),
                onPressed: () => _openPriceDialog(line),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: SalesColors.brand,
                ),
                child: Text(adjusted ? '修改价格' : '改价'),
              ),
            ],
          ),
          if (adjusted)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '调整原因：${line.priceAdjustReason}',
                style: SalesText.t4.copyWith(color: SalesColors.amber),
              ),
            ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final reason in _reasonOptions)
                _lineReasonChip(line, reason),
            ],
          ),
        ],
      ),
    );
  }

  Widget _lineReasonChip(ReturnCartLine line, String reason) {
    final selected = line.lineReason == reason;
    return InkWell(
      key: Key(
        'return-goods-confirm-line-reason-${line.goodsCode}-${line.unitLevel}-$reason',
      ),
      onTap: () {
        _session.setLineReason(
          line.goodsCode,
          line.unitLevel,
          selected ? null : reason,
        );
        setState(() {});
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? SalesColors.brandSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? SalesColors.brand : SalesColors.line2,
          ),
        ),
        child: Text(
          reason,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? SalesColors.brand : SalesColors.ink2,
          ),
        ),
      ),
    );
  }

  Widget _buildOrderReasonCard() {
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(child: AppSectionTitle('整单退货原因')),
              Text('必填', style: SalesText.t4.copyWith(color: SalesColors.red)),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final reason in _reasonOptions) _orderReasonChip(reason),
            ],
          ),
        ],
      ),
    );
  }

  Widget _orderReasonChip(String reason) {
    final selected = _orderReason == reason;
    return InkWell(
      key: Key('return-goods-confirm-order-reason-$reason'),
      onTap: () {
        _session.setReturnReason(selected ? '' : reason);
        setState(() {});
      },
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

  Widget _buildAmountCard() {
    final amount = _session.totalAmountCents;
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            '共 ${_session.lineCount} 种 · ${formatQty(_session.totalPieces)} 件',
            style: SalesText.t4,
          ),
          Text(
            key: const Key('return-goods-confirm-amount'),
            amount == null ? '—' : formatMoneyCentsSymbol(amount),
            style: SalesText.t1.copyWith(
              fontWeight: FontWeight.w700,
              color: SalesColors.ink,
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
      child: Row(
        children: [
          Expanded(
            child: AppButton(
              key: const Key('return-goods-confirm-back'),
              '继续选品',
              kind: AppButtonKind.line,
              onPressed: () => context.pop(),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: AppButton(
              key: const Key('return-goods-confirm-submit'),
              '提交退货申请',
              block: false,
              busy: _submitting,
              onPressed: _session.lines.isEmpty ? null : _submit,
            ),
          ),
        ],
      ),
    );
  }
}
