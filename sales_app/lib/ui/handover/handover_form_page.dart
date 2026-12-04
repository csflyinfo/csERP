import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/handover.dart';
import '../../models/handover_draft.dart';
import '../../services/api_service.dart';
import '../../services/handover_draft_store.dart';
import '../../services/handover_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/date_text.dart';
import '../../utils/money.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';

/// 提交交账（原型 19）：实时选择现金收款，金额以整数分计算，失败保留原幂等草稿。
class HandoverFormPage extends StatefulWidget {
  final HandoverService? service;
  final HandoverDraftStore? draftStore;
  final ValueChanged<HandoverRecord>? onSuccess;

  const HandoverFormPage({
    super.key,
    this.service,
    this.draftStore,
    this.onSuccess,
  });

  @override
  State<HandoverFormPage> createState() => _HandoverFormPageState();
}

class _HandoverFormPageState extends State<HandoverFormPage> {
  late final HandoverService _service =
      widget.service ?? HandoverService.instance;
  late final HandoverDraftStore _store =
      widget.draftStore ?? HandoverDraftStore();
  late HandoverDraft _draft;
  late final TextEditingController _amountCtrl;
  late final TextEditingController _remarkCtrl;

  List<HandoverReceipt> _records = const [];
  bool _loading = true;
  bool _loaded = false;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _draft = HandoverDraft.start();
    _amountCtrl = TextEditingController();
    _remarkCtrl = TextEditingController();
    _load();
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _remarkCtrl.dispose();
    super.dispose();
  }

  int get _expectedCents => _records
      .where((row) => _draft.receiptIds.contains(row.receiptId))
      .fold(0, (sum, row) => sum + (row.amountCents ?? 0));

  int? get _actualCents => parseMoneyCents(_amountCtrl.text);

  bool get _hasMissingReceipts {
    final available = _records.map((row) => row.receiptId).toSet();
    return _draft.receiptIds.any((id) => !available.contains(id));
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final restored = _loaded ? null : await _store.load();
      final result = await _service.candidates();
      if (!mounted) return;
      setState(() {
        _records = result.records;
        if (!_loaded && restored != null) {
          _draft = restored;
        } else if (!_loaded) {
          _draft.receiptIds = _records.map((row) => row.receiptId).toList();
          _draft.actualAmountCents = _expectedCents;
          unawaited(_store.save(_draft));
        }
        _amountCtrl.text = moneyCentsText(_draft.actualAmountCents);
        _remarkCtrl.text = _draft.remark;
        _loaded = true;
        if (_hasMissingReceipts) {
          _error = '原交账草稿中的收款单已不在待交账列表。请先到交账记录核对真实单据，再决定是否清空草稿重新选择。';
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _saveDraft() => unawaited(_store.save(_draft));

  void _toggle(HandoverReceipt row, bool selected) {
    if (_submitting) return;
    setState(() {
      final ids = _draft.receiptIds.toSet();
      if (selected) {
        ids.add(row.receiptId);
      } else {
        ids.remove(row.receiptId);
      }
      _draft.receiptIds = _records
          .where((item) => ids.contains(item.receiptId))
          .map((item) => item.receiptId)
          .toList();
      _error = null;
      _saveDraft();
    });
  }

  void _amountChanged(String value) {
    final cents = parseMoneyCents(value);
    setState(() {
      _error = null;
      if (cents != null && cents >= 0) {
        _draft.actualAmountCents = cents;
        _saveDraft();
      }
    });
  }

  void _fillFullAmount() {
    setState(() {
      _draft.actualAmountCents = _expectedCents;
      _amountCtrl.text = moneyCentsText(_expectedCents);
      _error = null;
      _saveDraft();
    });
  }

  void _resetChangedDraft() {
    setState(() {
      _draft = HandoverDraft.start();
      _draft.receiptIds = _records.map((row) => row.receiptId).toList();
      _draft.actualAmountCents = _expectedCents;
      _draft.remark = '';
      _amountCtrl.text = moneyCentsText(_draft.actualAmountCents);
      _remarkCtrl.clear();
      _error = null;
      _saveDraft();
    });
  }

  String? _validate() {
    if (_hasMissingReceipts) return '草稿中的收款单已变化，不能沿用原幂等键提交不同内容';
    if (_draft.receiptIds.isEmpty) return '请选择至少一笔待交账现金收款单';
    if (_draft.receiptIds.length > 200) return '单次交账最多选择 200 笔收款';
    final actual = _actualCents;
    if (actual == null || actual < 0) return '实缴金额不能小于 0，最多保留两位小数';
    if (_remarkCtrl.text.trim().length > 500) return '交账备注不能超过 500 字';
    return null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    FocusScope.of(context).unfocus();
    final invalid = _validate();
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }
    _draft.actualAmountCents = _actualCents!;
    _draft.remark = _remarkCtrl.text.trim();
    setState(() {
      _submitting = true;
      _error = null;
    });
    await _store.save(_draft);
    try {
      final result = await _service.create(
        clientRequestId: _draft.clientRequestId,
        receiptIds: List.unmodifiable(_draft.receiptIds),
        actualAmountCents: _draft.actualAmountCents,
        remark: _draft.remark,
      );
      await _store.clear(_draft.clientRequestId);
      if (!mounted) return;
      if (widget.onSuccess != null) {
        widget.onSuccess!(result);
      } else {
        context.pushReplacement(
          '/handover/${Uri.encodeComponent(result.handoverNo)}',
          extra: result,
        );
      }
    } catch (e) {
      if (!mounted) return;
      final message = ApiService.friendlyError(e);
      setState(() {
        _error = message.contains('请求内容不一致')
            ? '该交账草稿的幂等键已用于不同请求内容，不代表交账成功。请先到「交账记录」核对真实单据，不要改键重复提交。'
            : message;
      });
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final actual = _actualCents;
    return Scaffold(
      backgroundColor: SalesColors.bg,
      bottomNavigationBar: SafeArea(
        child: Container(
          color: SalesColors.surface,
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('实缴', style: SalesText.t4),
                    Text(
                      actual == null ? '¥—' : formatMoneySymbol(actual / 100),
                      key: const Key('handover-actual-summary'),
                      style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              AppButton(
                '提交交账',
                key: const Key('handover-submit'),
                busy: _submitting,
                onPressed: _loading || _records.isEmpty ? null : _submit,
              ),
            ],
          ),
        ),
      ),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: '提交交账',
              onBack: () => Navigator.of(context).maybePop(),
              trailing: TextButton(
                key: const Key('handover-records'),
                onPressed: () => context.push('/handovers'),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('记录', maxLines: 1),
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _load,
                color: SalesColors.brand,
                child: ListView(
                  key: const Key('handover-form-scroll'),
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  children: [
                    _buildExpectedCard(),
                    if (_loading && _records.isEmpty)
                      const SizedBox(height: 300, child: AppLoadingView())
                    else if (_error != null && _records.isEmpty && !_loaded)
                      SizedBox(
                        height: 300,
                        child: AppErrorView(message: _error!, onRetry: _load),
                      )
                    else if (_records.isEmpty)
                      const SizedBox(
                        height: 280,
                        child: AppEmptyView(
                          '当前没有待交账现金收款\n微信、支付宝和转账无需交账',
                          icon: Icons.account_balance_wallet_outlined,
                        ),
                      )
                    else ...[
                      const AppSectionTitle('待交账明细'),
                      _buildReceiptList(),
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          '未勾选的收款单可留到下次交账，但对应应收会一直保持【结算中】，无法被后台结算。',
                          style: SalesText.t4,
                        ),
                      ),
                      const AppSectionTitle('实缴金额'),
                      _buildAmountCard(),
                      const AppSectionTitle('交账备注'),
                      TextField(
                        key: const Key('handover-remark'),
                        controller: _remarkCtrl,
                        maxLength: 500,
                        maxLines: 2,
                        onChanged: (value) {
                          _draft.remark = value;
                          _saveDraft();
                        },
                        decoration: const InputDecoration(
                          hintText: '如：其中 200 元为客户抹零（选填）',
                          counterText: '',
                        ),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          key: const Key('handover-form-error'),
                          style: SalesText.t3.copyWith(color: SalesColors.red),
                        ),
                        if (_hasMissingReceipts)
                          TextButton(
                            key: const Key('handover-reset-draft'),
                            onPressed: _resetChangedDraft,
                            child: const Text('已核对记录，清空草稿重新选择'),
                          ),
                      ],
                      AppCard.p12(
                        backgroundColor: const Color(0xFFF2F7FF),
                        borderColor: const Color(0xFFDCE8FD),
                        child: Text(
                          '财务确认交账后，这 ${_draft.receiptIds.length} 张收款单会自动审核、按应收单定向核销，并更新客户账户与资金流水，无需你再操作。差异单不会自动核销。',
                          style: const TextStyle(
                            fontSize: 12.5,
                            height: 1.55,
                            color: Color(0xFF2C5DA8),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExpectedCard() {
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: SalesTheme.blueCardGradient,
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '应交现金 · ${_draft.receiptIds.length} 笔',
            key: const Key('handover-selected-count'),
            style: const TextStyle(fontSize: 12, color: Color(0xB3FFFFFF)),
          ),
          const SizedBox(height: 6),
          Text(
            formatMoneySymbol(_expectedCents / 100),
            key: const Key('handover-expected-amount'),
            style: const TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            '仅现金需要交账，微信/支付宝/转账由财务直接确认到账',
            style: TextStyle(fontSize: 12, color: Color(0xB3FFFFFF)),
          ),
        ],
      ),
    );
  }

  Widget _buildReceiptList() {
    return AppCard(
      margin: EdgeInsets.zero,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < _records.length; i++)
            InkWell(
              key: Key('handover-receipt-${_records[i].receiptId}'),
              onTap: () => _toggle(
                _records[i],
                !_draft.receiptIds.contains(_records[i].receiptId),
              ),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  border: i < _records.length - 1
                      ? const Border(
                          bottom: BorderSide(color: SalesColors.line2),
                        )
                      : null,
                ),
                child: Row(
                  children: [
                    Checkbox(
                      value: _draft.receiptIds.contains(_records[i].receiptId),
                      onChanged: (value) =>
                          _toggle(_records[i], value ?? false),
                      visualDensity: VisualDensity.compact,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _records[i].receiptNo,
                                  overflow: TextOverflow.ellipsis,
                                  style: SalesText.t2,
                                ),
                              ),
                              Text(
                                _records[i].amountCents == null
                                    ? '—'
                                    : formatMoney(
                                        _records[i].amountCents! / 100,
                                      ),
                                style: SalesText.t2.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${_records[i].customerName.isEmpty ? _records[i].customerCode : _records[i].customerName} · '
                            '${formatOrderSubmittedAt(_records[i].createdAt)}',
                            style: SalesText.t4,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAmountCard() {
    final actual = _actualCents;
    final difference = actual == null ? null : actual - _expectedCents;
    return AppCard.p12(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '¥',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: SalesColors.ink3,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  key: const Key('handover-actual-amount'),
                  controller: _amountCtrl,
                  onChanged: _amountChanged,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  style: const TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                  ),
                  decoration: const InputDecoration(
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ),
              AppButton(
                '全额',
                key: const Key('handover-full-amount'),
                kind: AppButtonKind.ghost,
                height: 32,
                fontSize: 12,
                onPressed: _fillFullAmount,
              ),
            ],
          ),
          const Divider(height: 24, color: SalesColors.line2),
          Row(
            children: [
              const Text('差异', style: SalesText.t3),
              const Spacer(),
              Text(
                difference == null
                    ? '¥—'
                    : '${difference < 0 ? '− ' : ''}${formatMoneySymbol(difference.abs() / 100)}',
                key: const Key('handover-difference'),
                style: SalesText.t2.copyWith(
                  color: difference == 0 ? SalesColors.green : SalesColors.red,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            difference == 0
                ? '金额一致，财务确认后自动审核并核销。'
                : '存在差异，财务不能自动确认核销；需核对并驳回后重新交账。',
            key: const Key('handover-difference-note'),
            style: SalesText.t4,
          ),
        ],
      ),
    );
  }
}
