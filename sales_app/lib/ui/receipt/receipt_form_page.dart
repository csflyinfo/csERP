import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/receipt.dart';
import '../../models/receipt_draft.dart';
import '../../services/api_service.dart';
import '../../services/receipt_draft_store.dart';
import '../../services/receipt_proof_picker.dart';
import '../../services/receipt_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../utils/server_url.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';

/// 收款登记（原型 16）：账户/二维码来自实时配置，金额分配到每笔应收，
/// 成功后只表示已登记并锁定，绝不把二维码或截图当成已到账。
class ReceiptFormPage extends StatefulWidget {
  final ReceiptDraft draft;
  final ReceiptService? service;
  final ReceiptProofPicker? proofPicker;
  final ReceiptDraftStore? draftStore;
  final ValueChanged<ReceiptRecord>? onSuccess;

  const ReceiptFormPage({
    super.key,
    required this.draft,
    this.service,
    this.proofPicker,
    this.draftStore,
    this.onSuccess,
  });

  @override
  State<ReceiptFormPage> createState() => _ReceiptFormPageState();
}

class _ReceiptFormPageState extends State<ReceiptFormPage> {
  late final ReceiptDraft _draft = widget.draft;
  late final ReceiptService _service =
      widget.service ?? ReceiptService.instance;
  late final ReceiptProofPicker _picker =
      widget.proofPicker ?? const MethodChannelReceiptProofPicker();
  late final ReceiptDraftStore _store =
      widget.draftStore ?? ReceiptDraftStore();

  late final TextEditingController _amountCtrl;
  late final TextEditingController _remarkCtrl;
  late final List<TextEditingController> _allocationCtrls;

  List<ReceiptAccount> _accounts = const [];
  bool _loadingAccounts = true;
  bool _uploading = false;
  bool _submitting = false;
  String? _accountError;
  String? _error;

  @override
  void initState() {
    super.initState();
    _amountCtrl = TextEditingController(text: _centsText(_draft.totalCents));
    _remarkCtrl = TextEditingController(text: _draft.remark);
    _allocationCtrls = [
      for (final cents in _draft.allocationCents)
        TextEditingController(text: _centsText(cents)),
    ];
    _loadAccounts();
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _remarkCtrl.dispose();
    for (final ctrl in _allocationCtrls) {
      ctrl.dispose();
    }
    super.dispose();
  }

  ReceiptAccount? get _account {
    for (final account in _accounts) {
      if (account.fundAccountId == _draft.fundAccountId) return account;
    }
    return null;
  }

  Future<void> _loadAccounts() async {
    setState(() {
      _loadingAccounts = true;
      _accountError = null;
    });
    try {
      final accounts = await _service.accounts();
      if (!mounted) return;
      setState(() {
        _accounts = accounts;
        if (_draft.fundAccountId.isEmpty && accounts.isNotEmpty) {
          _draft.fundAccountId = accounts.first.fundAccountId;
          unawaited(_store.save(_draft));
        } else if (_draft.fundAccountId.isNotEmpty &&
            accounts.every(
              (row) => row.fundAccountId != _draft.fundAccountId,
            )) {
          _accountError = '原收款账户已停用或解绑，请重新选择';
        }
      });
    } catch (e) {
      if (mounted) setState(() => _accountError = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _loadingAccounts = false);
    }
  }

  void _saveDraft() => unawaited(_store.save(_draft));

  void _onTotalChanged(String value) {
    final cents = _parseCents(value);
    setState(() {
      _error = null;
      if (cents == null || cents <= 0 || cents > _draft.limitCents) return;
      var remaining = cents;
      for (var i = 0; i < _draft.receivables.length; i++) {
        final allocated = remaining < _draft.receivables[i].unreceivedCents
            ? remaining
            : _draft.receivables[i].unreceivedCents;
        _draft.allocationCents[i] = allocated;
        remaining -= allocated;
        final text = _centsText(allocated);
        if (_allocationCtrls[i].text != text) _allocationCtrls[i].text = text;
      }
      _saveDraft();
    });
  }

  void _onAllocationChanged(int index, String value) {
    final cents = _parseCents(value);
    setState(() {
      _error = null;
      if (cents == null ||
          cents <= 0 ||
          cents > _draft.receivables[index].unreceivedCents) {
        return;
      }
      _draft.allocationCents[index] = cents;
      _amountCtrl.text = _centsText(_draft.totalCents);
      _saveDraft();
    });
  }

  void _fillAll() {
    setState(() {
      for (var i = 0; i < _draft.receivables.length; i++) {
        _draft.allocationCents[i] = _draft.receivables[i].unreceivedCents;
        _allocationCtrls[i].text = _centsText(_draft.allocationCents[i]);
      }
      _amountCtrl.text = _centsText(_draft.totalCents);
      _error = null;
      _saveDraft();
    });
  }

  Future<void> _pickProof(bool fromCamera) async {
    if (_uploading || _submitting || _draft.proofs.length >= 6) return;
    try {
      final file = await _picker.pick(fromCamera: fromCamera);
      if (file == null || !mounted) return;
      setState(() {
        _uploading = true;
        _error = null;
      });
      final proof = await _service.uploadProof(file);
      if (!mounted) return;
      setState(() {
        _draft.proofs = [..._draft.proofs, proof];
        _saveDraft();
      });
    } catch (e) {
      if (mounted) setState(() => _error = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  String? _validate() {
    if (_account == null) return '请选择后台已绑定当前业务员的收款账户';
    final total = _parseCents(_amountCtrl.text);
    if (total == null || total <= 0) return '收款金额必须大于 0，最多保留两位小数';
    if (total > _draft.limitCents) return '收款金额不能超过所选应收的未收合计';
    for (var i = 0; i < _draft.receivables.length; i++) {
      final cents = _parseCents(_allocationCtrls[i].text);
      if (cents == null || cents <= 0) return '每笔应收的收款金额必须大于 0';
      if (cents > _draft.receivables[i].unreceivedCents) {
        return '应收单 ${_draft.receivables[i].arNo} 的收款金额不能超过未收余额';
      }
    }
    if (total != _draft.totalCents) return '收款总额必须等于各应收分配金额合计';
    if (_account!.proofRequired && _draft.proofs.isEmpty) {
      return '当前收款方式必须上传收款凭证';
    }
    if (_draft.receivables.length > 100) return '单笔收款最多选择 100 笔应收';
    return null;
  }

  Future<void> _submit() async {
    if (_submitting || _uploading) return;
    FocusScope.of(context).unfocus();
    _draft.remark = _remarkCtrl.text.trim();
    final invalid = _validate();
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }
    if (_draft.remark.length > 500) {
      setState(() => _error = '备注长度不能超过 500 字');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    await _store.save(_draft);
    try {
      final result = await _service.create(
        clientRequestId: _draft.clientRequestId,
        customerCode: _draft.customerCode,
        fundAccountId: _draft.fundAccountId,
        amountCents: _draft.totalCents,
        allocations: [
          for (var i = 0; i < _draft.receivables.length; i++)
            ReceiptAllocationInput(
              arNo: _draft.receivables[i].arNo,
              amountCents: _draft.allocationCents[i],
            ),
        ],
        proofs: _draft.proofs,
        remark: _draft.remark,
      );
      await _store.clear(_draft.clientRequestId);
      if (!mounted) return;
      if (widget.onSuccess != null) {
        widget.onSuccess!(result);
      } else {
        context.pushReplacement('/receipt/done', extra: result);
      }
    } catch (e) {
      if (!mounted) return;
      final message = ApiService.friendlyError(e);
      setState(() {
        _error = message.contains('请求内容不一致')
            ? '该草稿的幂等键已用于不同请求内容，不代表收款成功。请先到「收款记录」核对真实单据，不要改键重复提交。'
            : message;
      });
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      bottomNavigationBar: _buildActionBar(),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: '收款登记',
              onBack: () => Navigator.of(context).maybePop(),
              trailing: TextButton(
                key: const Key('receipt-form-records'),
                onPressed: () => context.push('/receipts'),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('记录', maxLines: 1),
              ),
            ),
            Expanded(
              child: ListView(
                key: const Key('receipt-form-scroll'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                children: [
                  _buildReceivables(),
                  const AppSectionTitle('收款方式'),
                  _buildAccounts(),
                  if (_account != null && !_account!.cash) _buildAccountCard(),
                  const AppSectionTitle('收款金额'),
                  _buildAmount(),
                  if (_draft.receivables.length > 1) ...[
                    const AppSectionTitle('分配到各应收'),
                    _buildAllocations(),
                  ],
                  Row(
                    children: [
                      const Expanded(child: AppSectionTitle('凭证')),
                      if (_account?.proofRequired == true)
                        const Padding(
                          padding: EdgeInsets.only(top: 12),
                          child: AppBadge.red('必传'),
                        ),
                    ],
                  ),
                  _buildProofs(),
                  const AppSectionTitle('备注'),
                  TextField(
                    key: const Key('receipt-remark'),
                    controller: _remarkCtrl,
                    maxLength: 500,
                    maxLines: 2,
                    onChanged: (value) {
                      _draft.remark = value;
                      _saveDraft();
                    },
                    decoration: const InputDecoration(
                      hintText: '如：客户现场付现金（选填）',
                      counterText: '',
                    ),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        _error!,
                        key: const Key('receipt-form-error'),
                        style: SalesText.t3.copyWith(color: SalesColors.red),
                      ),
                    ),
                  AppCard.p12(
                    backgroundColor: const Color(0xFFFFFBF2),
                    borderColor: const Color(0xFFF7E3C0),
                    child: Text(
                      '提交后所选应收会标记【结算中】。'
                      '${_account?.cash == true ? '你交账并由财务确认前' : '财务确认实际到账前'}，后台无法重复结算；当前操作不会直接审核、核销或入资金账。',
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.55,
                        color: Color(0xFF8A5D0C),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReceivables() {
    return AppCard.p12(
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _draft.customerName.isEmpty
                      ? _draft.customerCode
                      : _draft.customerName,
                  style: SalesText.t1,
                ),
              ),
              Text('共 ${_draft.receivables.length} 笔', style: SalesText.t4),
            ],
          ),
          const SizedBox(height: 8),
          for (final row in _draft.receivables)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      row.arNo,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t4.copyWith(color: SalesColors.ink2),
                    ),
                  ),
                  Text(
                    '未收 ${formatMoneySymbol(row.unreceivedCents / 100)}',
                    style: SalesText.t2.copyWith(color: SalesColors.red),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAccounts() {
    if (_loadingAccounts) {
      return const AppCard.p12(
        margin: EdgeInsets.zero,
        child: SizedBox(height: 70, child: AppLoadingView()),
      );
    }
    if (_accountError != null && _accounts.isEmpty) {
      return AppCard.p12(
        margin: EdgeInsets.zero,
        child: AppErrorView(message: _accountError!, onRetry: _loadAccounts),
      );
    }
    if (_accounts.isEmpty) {
      return const AppCard.p12(
        margin: EdgeInsets.zero,
        child: Text('后台尚未给当前业务员配置可用收款账户，请联系管理员', style: SalesText.t3),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final account in _accounts)
              ChoiceChip(
                key: Key('receipt-account-${account.fundAccountId}'),
                label: Text(
                  account.fundAccountName == account.paymentMethodText
                      ? account.paymentMethodText
                      : '${account.paymentMethodText}·${account.fundAccountName}',
                ),
                selected: _draft.fundAccountId == account.fundAccountId,
                onSelected: (_) {
                  setState(() {
                    _draft.fundAccountId = account.fundAccountId;
                    _accountError = null;
                    _error = null;
                    _saveDraft();
                  });
                },
              ),
          ],
        ),
        if (_accountError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _accountError!,
              style: SalesText.t4.copyWith(color: SalesColors.red),
            ),
          ),
      ],
    );
  }

  Widget _buildAccountCard() {
    final account = _account!;
    return AppCard.p12(
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 76,
                height: 76,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: SalesColors.fieldBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: account.qrUrl.isEmpty
                    ? const Icon(
                        Icons.qr_code_2,
                        size: 42,
                        color: SalesColors.ink3,
                      )
                    : Image.network(
                        resolveServerUrl(account.qrUrl),
                        headers: serverImageHeaders(account.qrUrl),
                        key: const Key('receipt-account-qr'),
                        width: 76,
                        height: 76,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => const Icon(
                          Icons.broken_image_outlined,
                          color: SalesColors.ink3,
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '客户付款至公司${account.paymentMethodText}账户',
                      style: SalesText.t4,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      account.accountName.isEmpty
                          ? account.fundAccountName
                          : account.accountName,
                      style: SalesText.t2,
                    ),
                    if (account.accountNo.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(account.accountNo, style: SalesText.t4),
                    ],
                    if (account.instruction.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(account.instruction, style: SalesText.t4),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            '二维码只用于客户付款，不代表已经到账。请登记并上传付款凭证，财务确认到账后才会进入审核核销。',
            style: SalesText.t4,
          ),
        ],
      ),
    );
  }

  Widget _buildAmount() {
    final amount = _parseCents(_amountCtrl.text);
    final error = amount == null || amount <= 0
        ? '请输入大于 0 的金额，最多两位小数'
        : amount > _draft.limitCents
        ? '不能超过所选应收未收合计'
        : null;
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
                  key: const Key('receipt-amount'),
                  controller: _amountCtrl,
                  onChanged: _onTotalChanged,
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
                key: const Key('receipt-fill-all'),
                kind: AppButtonKind.ghost,
                height: 32,
                fontSize: 12,
                onPressed: _fillAll,
              ),
            ],
          ),
          const Divider(height: 20),
          Text(
            error ??
                '可收上限 ${formatMoneySymbol(_draft.limitCents / 100)} · 本次只核销所选应收',
            style: SalesText.t4.copyWith(
              color: error == null ? SalesColors.ink3 : SalesColors.red,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllocations() {
    return AppCard.p12(
      margin: EdgeInsets.zero,
      child: Column(
        children: [
          const Align(
            alignment: Alignment.centerLeft,
            child: Text('修改总额时按列表顺序自动分配；也可逐笔调整', style: SalesText.t4),
          ),
          for (var i = 0; i < _draft.receivables.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _draft.receivables[i].arNo,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t4.copyWith(color: SalesColors.ink2),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 112,
                    height: 40,
                    child: TextField(
                      key: Key('receipt-allocation-$i'),
                      controller: _allocationCtrls[i],
                      onChanged: (value) => _onAllocationChanged(i, value),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      textAlign: TextAlign.right,
                      decoration: const InputDecoration(
                        prefixText: '¥',
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 8,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildProofs() {
    return AppCard.p12(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              AppButton(
                '拍照上传',
                key: const Key('receipt-proof-camera'),
                kind: AppButtonKind.ghost,
                height: 38,
                fontSize: 12,
                busy: _uploading,
                onPressed: _draft.proofs.length >= 6
                    ? null
                    : () => _pickProof(true),
              ),
              AppButton(
                '相册/截图',
                key: const Key('receipt-proof-gallery'),
                kind: AppButtonKind.line,
                height: 38,
                fontSize: 12,
                onPressed: _uploading || _draft.proofs.length >= 6
                    ? null
                    : () => _pickProof(false),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Text(
            _account?.cash == true
                ? '现金收款可不传凭证，交账时以实缴现金为准。'
                : '请上传客户付款截图或银行回单；上传成功不等于财务已确认到账。最多 6 张。',
            style: SalesText.t4,
          ),
          if (_draft.proofs.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (var i = 0; i < _draft.proofs.length; i++)
              ListTile(
                key: Key('receipt-proof-$i'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.image_outlined,
                  color: SalesColors.brand,
                ),
                title: Text(
                  _draft.proofs[i].objectKey.split('/').last,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t4.copyWith(color: SalesColors.ink2),
                ),
                trailing: IconButton(
                  tooltip: '移除凭证',
                  onPressed: _submitting
                      ? null
                      : () {
                          setState(() {
                            _draft.proofs = [..._draft.proofs]..removeAt(i);
                            _saveDraft();
                          });
                        },
                  icon: const Icon(Icons.close, size: 18),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildActionBar() {
    final valid = _validate() == null;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        decoration: const BoxDecoration(
          color: SalesColors.surface,
          border: Border(top: BorderSide(color: SalesColors.line)),
        ),
        child: AppButton(
          '确认收款 ${formatMoneySymbol(_draft.totalCents / 100)}',
          key: const Key('receipt-submit'),
          block: true,
          busy: _submitting,
          onPressed: valid && !_uploading ? _submit : null,
        ),
      ),
    );
  }
}

int? _parseCents(String raw) {
  final text = raw.trim();
  if (!RegExp(r'^\d+(?:\.\d{1,2})?$').hasMatch(text)) return null;
  final parts = text.split('.');
  final whole = int.tryParse(parts[0]);
  if (whole == null) return null;
  final fraction = parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0'));
  return whole * 100 + fraction;
}

String _centsText(int cents) =>
    '${cents ~/ 100}.${(cents % 100).toString().padLeft(2, '0')}';
