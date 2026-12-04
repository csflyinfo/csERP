import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/receipt.dart';
import '../../services/api_service.dart';
import '../../services/receipt_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/date_text.dart';
import '../../utils/money.dart';
import '../../utils/server_url.dart';
import '../../utils/uuid.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 收款记录（原型 18）：本人当前仓真实收款单、状态计数、分页与凭证详情。
class ReceiptsPage extends StatefulWidget {
  final ReceiptService? service;

  const ReceiptsPage({super.key, this.service});

  @override
  State<ReceiptsPage> createState() => _ReceiptsPageState();
}

class _ReceiptsPageState extends State<ReceiptsPage> {
  static const _tabs = [
    ('', '全部'),
    ('PENDING_HANDOVER', '待交账'),
    ('PENDING_CONFIRM', '待确认'),
    ('RECONCILED', '已核销'),
    ('VOID', '已作废'),
  ];

  final _scrollCtrl = ScrollController();
  late final ReceiptService _service =
      widget.service ?? ReceiptService.instance;

  List<ReceiptRecord> _records = const [];
  Map<String, int> _counts = const {};
  String _status = '';
  String _keyword = '';
  int _pageNo = 0;
  int _total = 0;
  int _generation = 0;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  String? _loadMoreError;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _loadFirst();
  }

  @override
  void dispose() {
    _scrollCtrl
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  bool get _hasMore => _records.length < _total;

  void _onScroll() {
    // 下一页失败后只由明确的重试入口恢复，避免布局变化立即再次请求。
    if (_loadMoreError != null ||
        !_scrollCtrl.hasClients ||
        _scrollCtrl.position.pixels <
            _scrollCtrl.position.maxScrollExtent - 180) {
      return;
    }
    _loadMore();
  }

  Future<void> _loadFirst() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _loadMoreError = null;
    });
    await _loadPage(1, generation: generation, append: false);
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final generation = _generation;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    await _loadPage(_pageNo + 1, generation: generation, append: true);
  }

  Future<void> _loadPage(
    int pageNo, {
    required int generation,
    required bool append,
  }) async {
    try {
      final result = await _service.page(
        pageNo: pageNo,
        status: _status,
        keyword: _keyword,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _records = append
            ? (List<ReceiptRecord>.of(_records)..addAll(result.records))
            : result.records;
        _counts = result.statusCounts;
        _pageNo = result.pageNo;
        _total = result.total;
        _error = null;
        _loadMoreError = null;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      final message = ApiService.friendlyError(e);
      setState(() {
        if (append) {
          _loadMoreError = message;
        } else {
          _error = message;
        }
      });
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  Future<void> _openKeywordFilter() async {
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _ReceiptKeywordSheet(initialKeyword: _keyword),
    );
    if (result == null || result == _keyword || !mounted) return;
    setState(() => _keyword = result);
    await _loadFirst();
  }

  Future<void> _openDetail(ReceiptRecord row) async {
    var changed = false;
    ReceiptRecord? recreate;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetContext) => ReceiptDetailSheet(
        receiptNo: row.receiptNo,
        service: _service,
        onChanged: () => changed = true,
        onRecreate: (record) {
          recreate = record;
          Navigator.of(sheetContext).pop();
        },
      ),
    );
    if (!mounted) return;
    if (recreate != null) {
      // 修改采用“撤销原单后重新登记”，不直接覆盖已有财务单据。
      await context.push(
        '/receivables/${Uri.encodeComponent(recreate!.customerCode)}',
        extra: recreate!.customerName,
      );
      if (mounted) await _loadFirst();
    } else if (changed) {
      await _loadFirst();
    }
  }

  void _back() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      context.go('/home');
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
              title: '收款记录',
              onBack: _back,
              trailing: IconButton(
                key: const Key('receipts-filter'),
                tooltip: '按单号、客户或应收查询',
                onPressed: _openKeywordFilter,
                icon: Icon(
                  Icons.filter_list,
                  color: _keyword.isEmpty ? SalesColors.ink : SalesColors.brand,
                ),
              ),
            ),
            SizedBox(
              height: 47,
              child: ListView.separated(
                key: const Key('receipts-status-tabs'),
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                itemCount: _tabs.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final tab = _tabs[index];
                  final count = _counts[tab.$1.isEmpty ? 'all' : tab.$1] ?? 0;
                  return ChoiceChip(
                    key: Key(
                      'receipts-status-${tab.$1.isEmpty ? 'ALL' : tab.$1}',
                    ),
                    label: Text(count == 0 ? tab.$2 : '${tab.$2} $count'),
                    selected: _status == tab.$1,
                    onSelected: (_) {
                      if (_status == tab.$1) return;
                      setState(() => _status = tab.$1);
                      _loadFirst();
                    },
                  );
                },
              ),
            ),
            if (_keyword.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: InputChip(
                    label: Text('查询：$_keyword'),
                    onDeleted: () {
                      setState(() => _keyword = '');
                      _loadFirst();
                    },
                  ),
                ),
              ),
            if (_loading && _records.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _loadFirst,
                color: SalesColors.brand,
                child: ListView(
                  key: const Key('receipts-scroll'),
                  controller: _scrollCtrl,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
                  children: [_buildContent(), _buildNote()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    if (_loading && _records.isEmpty) {
      return const SizedBox(height: 300, child: AppLoadingView());
    }
    if (_error != null && _records.isEmpty) {
      return SizedBox(
        height: 300,
        child: AppErrorView(message: _error!, onRetry: _loadFirst),
      );
    }
    if (_records.isEmpty) {
      return const SizedBox(
        height: 260,
        child: AppEmptyView('没有符合条件的收款记录', icon: Icons.payments_outlined),
      );
    }
    return Column(
      children: [
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('刷新失败：$_error', style: SalesText.t4),
          ),
        AppCard(
          margin: EdgeInsets.zero,
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < _records.length; i++)
                _ReceiptRow(
                  record: _records[i],
                  showDivider: i < _records.length - 1,
                  onTap: () => _openDetail(_records[i]),
                ),
            ],
          ),
        ),
        if (_loadMoreError != null) ...[
          const SizedBox(height: 8),
          Text(_loadMoreError!, style: SalesText.t4),
          TextButton(onPressed: _loadMore, child: const Text('重试加载下一页')),
        ] else if (_loadingMore)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
            ),
          )
        else if (_hasMore)
          Center(
            child: TextButton(
              key: const Key('receipts-load-more'),
              onPressed: _loadMore,
              child: Text('加载更多（$_total 笔中的 ${_records.length} 笔）'),
            ),
          ),
      ],
    );
  }

  Widget _buildNote() {
    return const Padding(
      padding: EdgeInsets.only(top: 12),
      child: Text(
        '待交账和待确认单据在财务处理前持续锁定应收，可在详情中填原因撤销；撤销只释放本单锁。'
        '需要修改时，请先撤销再从原单详情重新登记。现金已交账须先由财务驳回。',
        style: SalesText.t4,
      ),
    );
  }
}

class _ReceiptKeywordSheet extends StatefulWidget {
  final String initialKeyword;

  const _ReceiptKeywordSheet({required this.initialKeyword});

  @override
  State<_ReceiptKeywordSheet> createState() => _ReceiptKeywordSheetState();
}

class _ReceiptKeywordSheetState extends State<_ReceiptKeywordSheet> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialKeyword);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        20,
        20,
        20 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('查询收款记录', style: SalesText.lg),
          const SizedBox(height: 16),
          TextField(
            key: const Key('receipts-keyword-input'),
            controller: _ctrl,
            autofocus: true,
            onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
            decoration: const InputDecoration(
              hintText: '收款单号 / 客户名称 / 应收单号',
              prefixIcon: Icon(Icons.search),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  '清空',
                  kind: AppButtonKind.line,
                  onPressed: () => Navigator.of(context).pop(''),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: AppButton(
                  '查询',
                  key: const Key('receipts-keyword-submit'),
                  onPressed: () => Navigator.of(context).pop(_ctrl.text.trim()),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReceiptCancelDialog extends StatefulWidget {
  final String receiptNo;
  final String initialReason;

  const _ReceiptCancelDialog({
    required this.receiptNo,
    required this.initialReason,
  });

  @override
  State<_ReceiptCancelDialog> createState() => _ReceiptCancelDialogState();
}

class _ReceiptCancelDialogState extends State<_ReceiptCancelDialog> {
  late final TextEditingController _reasonCtrl = TextEditingController(
    text: widget.initialReason,
  );
  bool _showRequired = false;

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final reason = _reasonCtrl.text.trim();
    if (reason.isEmpty) {
      setState(() => _showRequired = true);
      return;
    }
    Navigator.of(context).pop(reason);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('receipt-cancel-dialog'),
      title: const Text('撤销收款'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '确认撤销 ${widget.receiptNo}？撤销后不可恢复，只释放本收款单持有的应收锁。',
            style: SalesText.t3,
          ),
          const SizedBox(height: 16),
          TextField(
            key: const Key('receipt-cancel-reason'),
            controller: _reasonCtrl,
            autofocus: true,
            minLines: 2,
            maxLines: 4,
            maxLength: 500,
            onChanged: (_) {
              if (_showRequired) setState(() => _showRequired = false);
            },
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: '撤销原因（必填）',
              hintText: '例如：金额录错，需要重新登记',
              errorText: _showRequired ? '请填写撤销原因' : null,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('receipt-cancel-dismiss'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('再想想'),
        ),
        FilledButton(
          key: const Key('receipt-cancel-confirm'),
          style: FilledButton.styleFrom(
            backgroundColor: SalesColors.red,
            foregroundColor: SalesColors.surface,
          ),
          onPressed: _submit,
          child: const Text('确认撤销'),
        ),
      ],
    );
  }
}

class _ReceiptRow extends StatelessWidget {
  final ReceiptRecord record;
  final bool showDivider;
  final VoidCallback onTap;

  const _ReceiptRow({
    required this.record,
    required this.showDivider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final meta = record.status == 'VOID'
        ? '已解锁'
        : record.status == 'RECONCILED' && record.handoverNo.isNotEmpty
        ? record.handoverNo
        : record.status == 'PENDING_CONFIRM' && record.proofCount > 0
        ? '已传凭证'
        : record.arNos.isNotEmpty
        ? record.arNos.length == 1
              ? record.arNos.first
              : '${record.arNos.first} 等 ${record.arNos.length} 笔'
        : record.proofCount > 0
        ? '已传 ${record.proofCount} 张凭证'
        : '查看收款详情';
    final timeline = record.status == 'RECONCILED'
        ? formatStatusDate(
            record.confirmedAt,
            record.handoverNo.isNotEmpty ? '已交账' : '已核销',
          )
        : formatOrderSubmittedAt(record.createdAt, includeSubmitSuffix: false);
    final avatar = switch (record.status) {
      'RECONCILED' => ('核', SalesColors.greenSoft, SalesColors.green),
      'VOID' => ('废', SalesColors.badgeGrayBg, SalesColors.badgeGrayFg),
      _ => (
        _methodShort(record),
        record.cash ? SalesColors.amberSoft : SalesColors.violetSoft,
        record.cash ? SalesColors.amber : SalesColors.violet,
      ),
    };
    return InkWell(
      key: Key('receipt-row-${record.receiptNo}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
        decoration: BoxDecoration(
          border: showDivider
              ? const Border(bottom: BorderSide(color: SalesColors.line2))
              : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: avatar.$2,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                avatar.$1,
                style: TextStyle(color: avatar.$3, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          record.receiptNo,
                          overflow: TextOverflow.ellipsis,
                          style: SalesText.t2,
                        ),
                      ),
                      const SizedBox(width: 5),
                      _statusBadge(record),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${record.customerName.isEmpty ? record.customerCode : record.customerName} · '
                    '${record.paymentMethodText.isEmpty ? record.paymentMethod : record.paymentMethodText} · '
                    '$timeline',
                    style: SalesText.t4,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  record.amount == null ? '—' : formatMoney(record.amount!),
                  style: SalesText.t2.copyWith(
                    fontWeight: FontWeight.w700,
                    color: record.status == 'VOID'
                        ? SalesColors.ink3
                        : SalesColors.ink,
                  ),
                ),
                const SizedBox(height: 5),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 100),
                  child: Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SalesText.t4,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _methodShort(ReceiptRecord record) =>
      switch (record.paymentMethod) {
        'CASH' => '现',
        'WECHAT' => '微',
        'ALIPAY' => '支',
        'BANK' => '银',
        _ => '收',
      };
}

Widget _statusBadge(ReceiptRecord record) {
  final (text, kind) = switch (record.status) {
    'PENDING_HANDOVER' => ('待交账', BadgeKind.amber),
    'PENDING_CONFIRM' => ('待确认到账', BadgeKind.blue),
    'RECONCILED' => ('已核销', BadgeKind.green),
    'VOID' => ('已作废', BadgeKind.gray),
    _ => (
      record.statusText.isEmpty ? record.status : record.statusText,
      BadgeKind.gray,
    ),
  };
  return AppBadge(text, kind: kind);
}

class ReceiptDetailSheet extends StatefulWidget {
  final String receiptNo;
  final ReceiptService service;
  final VoidCallback? onChanged;
  final ValueChanged<ReceiptRecord>? onRecreate;

  const ReceiptDetailSheet({
    super.key,
    required this.receiptNo,
    required this.service,
    this.onChanged,
    this.onRecreate,
  });

  @override
  State<ReceiptDetailSheet> createState() => _ReceiptDetailSheetState();
}

class _ReceiptDetailSheetState extends State<ReceiptDetailSheet> {
  ReceiptRecord? _record;
  String? _error;
  String? _cancelError;
  String? _actionMessage;
  String? _cancelReason;
  String? _cancelRequestId;
  bool _cancelling = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final result = await widget.service.detail(widget.receiptNo);
      if (mounted) setState(() => _record = result);
    } catch (e) {
      if (mounted) setState(() => _error = ApiService.friendlyError(e));
    }
  }

  Future<void> _cancelReceipt() async {
    final record = _record;
    if (record == null || !record.cancellable || _cancelling) return;
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => _ReceiptCancelDialog(
        receiptNo: record.receiptNo,
        initialReason: _cancelReason ?? '',
      ),
    );
    if (reason == null || !mounted) return;
    _cancelReason = reason;
    setState(() {
      _cancelling = true;
      _cancelError = null;
      _actionMessage = null;
    });
    try {
      final result = await widget.service.cancel(
        clientRequestId: _cancelRequestId ??= uuidV4(),
        receiptNo: record.receiptNo,
        reason: reason,
      );
      if (!mounted) return;
      _cancelRequestId = null;
      widget.onChanged?.call();
      setState(() {
        _cancelling = false;
        _actionMessage = result.alreadyCancelled
            ? '该收款此前已撤销，本次已回读原处理结果。'
            : '收款已撤销，${result.unlockedCount} 笔应收已解锁。';
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      // 响应丢失时保留原因与同一幂等键，仅由用户明确重试。
      setState(() {
        _cancelling = false;
        _cancelError = ApiService.friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _record;
    return PopScope(
      canPop: !_cancelling,
      child: SafeArea(
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.82,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 8, 8),
                child: Row(
                  children: [
                    const Expanded(child: Text('收款详情', style: SalesText.lg)),
                    if (r != null) _statusBadge(r),
                    IconButton(
                      onPressed: _cancelling
                          ? null
                          : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _error != null
                    ? AppErrorView(message: _error!, onRetry: _load)
                    : r == null
                    ? const AppLoadingView()
                    : ListView(
                        key: const Key('receipt-detail-scroll'),
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                        children: [
                          _kv('收款单号', r.receiptNo),
                          _kv(
                            '客户',
                            r.customerName.isEmpty
                                ? r.customerCode
                                : r.customerName,
                          ),
                          _kv(
                            '收款金额',
                            r.amount == null
                                ? '¥—'
                                : formatMoneySymbol(r.amount!),
                          ),
                          _kv('收款方式', r.paymentMethodText),
                          _kv('收款账户', r.fundAccountName),
                          _kv('收款户名', r.accountName),
                          _kv('收款账号', r.accountNo),
                          _kv('登记时间', formatDetailDateTime(r.createdAt)),
                          _kv('备注', r.remark),
                          if (r.cancelReason.isNotEmpty)
                            _kv('撤销原因', r.cancelReason),
                          const SizedBox(height: 16),
                          const Text('应收分配快照', style: SalesText.t2),
                          const SizedBox(height: 8),
                          if (r.allocations.isEmpty)
                            const Text('暂无分配明细', style: SalesText.t4)
                          else
                            for (final allocation in r.allocations)
                              AppCard.p12(
                                margin: const EdgeInsets.only(bottom: 8),
                                child: Column(
                                  children: [
                                    _kv('应收单号', allocation.arNo),
                                    _kv('来源发货单', allocation.sourceBill),
                                    _kv(
                                      '本次分配',
                                      allocation.allocatedAmount == null
                                          ? '¥—'
                                          : formatMoneySymbol(
                                              allocation.allocatedAmount!,
                                            ),
                                    ),
                                    _kv(
                                      '登记时未收',
                                      allocation.unreceivedSnapshot == null
                                          ? '¥—'
                                          : formatMoneySymbol(
                                              allocation.unreceivedSnapshot!,
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                          const SizedBox(height: 8),
                          Text(
                            '收款凭证（${r.proofs.length} 张）',
                            style: SalesText.t2,
                          ),
                          const SizedBox(height: 8),
                          if (r.proofs.isEmpty)
                            const Text('未上传凭证', style: SalesText.t4)
                          else
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final proof in r.proofs)
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: Image.network(
                                      resolveServerUrl(proof.url),
                                      headers: serverImageHeaders(proof.url),
                                      key: Key(
                                        'receipt-proof-image-${proof.objectKey}',
                                      ),
                                      width: 96,
                                      height: 96,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Container(
                                        width: 96,
                                        height: 96,
                                        color: SalesColors.fieldBg,
                                        alignment: Alignment.center,
                                        child: const Icon(
                                          Icons.broken_image_outlined,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          const SizedBox(height: 16),
                          Text(
                            r.pending
                                ? '本单仍未完成财务确认、审核和核销；关联应收保持结算中。'
                                : '当前状态以服务端返回为准：${r.statusText}',
                            style: SalesText.t4,
                          ),
                          if (_actionMessage != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              _actionMessage!,
                              key: const Key('receipt-cancel-success'),
                              style: SalesText.t3.copyWith(
                                color: SalesColors.green,
                              ),
                            ),
                          ],
                          if (r.cancellable) ...[
                            const SizedBox(height: 12),
                            const Text(
                              '需要修改时，请先撤销原单，再重新选择应收登记；原单会保留作废记录。',
                              style: SalesText.t4,
                            ),
                            if (_cancelError != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                _cancelError!,
                                key: const Key('receipt-cancel-error'),
                                style: SalesText.t3.copyWith(
                                  color: SalesColors.red,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            AppButton(
                              '撤销收款',
                              key: const Key('receipt-detail-cancel'),
                              kind: AppButtonKind.danger,
                              block: true,
                              busy: _cancelling,
                              onPressed: _cancelling ? null : _cancelReceipt,
                            ),
                          ] else if (r.status == 'VOID') ...[
                            const SizedBox(height: 12),
                            const Text(
                              '原收款已作废且关联应收已解锁。重新登记会创建新收款单，金额和分配仍由服务端重新校验。',
                              style: SalesText.t4,
                            ),
                            const SizedBox(height: 12),
                            AppButton(
                              '重新登记收款',
                              key: const Key('receipt-detail-recreate'),
                              kind: AppButtonKind.line,
                              block: true,
                              onPressed: widget.onRecreate == null
                                  ? null
                                  : () => widget.onRecreate!(r),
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

  Widget _kv(String key, String value) {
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
              style: SalesText.t3.copyWith(color: SalesColors.ink2),
            ),
          ),
        ],
      ),
    );
  }
}
