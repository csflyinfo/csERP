import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/receipt_draft.dart';
import '../../models/receivable.dart';
import '../../services/api_service.dart';
import '../../services/barcode_input_controller.dart';
import '../../services/receipt_draft_store.dart';
import '../../services/receivable_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 待收应收（原型 15）：真实查询、锁状态展示和本地预选。
/// 预选不会修改 AR；登记提交时仍须由服务端原子锁最终裁决。
class ReceivablesPage extends StatefulWidget {
  final String customerCode;
  final String? customerName;
  final ReceivableService? service;

  const ReceivablesPage({
    super.key,
    required this.customerCode,
    this.customerName,
    this.service,
  });

  @override
  State<ReceivablesPage> createState() => _ReceivablesPageState();
}

class _ReceivablesPageState extends State<ReceivablesPage> {
  final _scrollCtrl = ScrollController();
  final _keywordCtrl = TextEditingController();
  late final ReceivableService _service =
      widget.service ?? ReceivableService.instance;

  List<ReceivableItem> _records = const [];
  ReceivableSummary _summary = const ReceivableSummary();
  final Set<String> _selected = <String>{};
  int _pageNo = 0;
  int _total = 0;
  int _generation = 0;
  bool _loading = false;
  bool _loadingMore = false;
  bool _overdueOnly = false;
  bool _preparing = false;
  String? _error;
  String? _loadMoreError;

  @override
  void initState() {
    super.initState();
    _summary = ReceivableSummary(
      customerCode: widget.customerCode,
      customerName: widget.customerName ?? '',
    );
    _scrollCtrl.addListener(_onScroll);
    _loadFirst();
  }

  @override
  void dispose() {
    _scrollCtrl
      ..removeListener(_onScroll)
      ..dispose();
    _keywordCtrl.dispose();
    super.dispose();
  }

  bool get _hasMore => _records.length < _total;

  void _onScroll() {
    if (!_scrollCtrl.hasClients ||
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
      // 刷新后锁状态和余额可能已变化，不保留看不见的旧选择。
      _selected.clear();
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
        customerCode: widget.customerCode,
        pageNo: pageNo,
        keyword: _keywordCtrl.text,
        overdueOnly: _overdueOnly,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _records = append
            ? (List<ReceivableItem>.of(_records)..addAll(result.records))
            : result.records;
        _summary = result.summary;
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

  String _keyOf(ReceivableItem item) =>
      item.arId.isEmpty ? item.arNo : item.arId;

  void _toggle(ReceivableItem item) {
    if (!item.selectable) return;
    final key = _keyOf(item);
    setState(() {
      if (!_selected.add(key)) _selected.remove(key);
    });
  }

  void _selectAllLoaded() {
    final selectable = _records.where((row) => row.selectable).toList();
    if (selectable.isEmpty) return;
    final allSelected = selectable.every(
      (row) => _selected.contains(_keyOf(row)),
    );
    setState(() {
      if (allSelected) {
        for (final row in selectable) {
          _selected.remove(_keyOf(row));
        }
      } else {
        _selected.addAll(selectable.map(_keyOf));
      }
    });
  }

  double? get _selectedAmount {
    if (_selected.isEmpty) return 0;
    var total = 0.0;
    for (final row in _records) {
      if (!_selected.contains(_keyOf(row))) continue;
      final amount = row.unreceivedAmount;
      if (amount == null) return null;
      total += amount;
    }
    return total;
  }

  Future<void> _next() async {
    final amount = _selectedAmount;
    if (_preparing || amount == null || amount <= 0) return;
    final selected = _records
        .where(
          (row) =>
              _selected.contains(_keyOf(row)) &&
              row.selectable &&
              row.unreceivedAmount != null,
        )
        .toList(growable: false);
    if (selected.length != _selected.length || selected.isEmpty) return;
    if (selected.length > 100) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('单笔收款最多选择 100 笔应收')));
      return;
    }
    setState(() => _preparing = true);
    try {
      final store = ReceiptDraftStore();
      final existing = await store.load();
      var draft = existing;
      if (draft != null && !draft.matches(widget.customerCode, selected)) {
        if (!mounted) return;
        final replace = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('替换未完成的收款草稿？'),
            content: const Text('另一笔收款尚未确认提交。继续将替换本地草稿，但不会作废已生成的真实收款单。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('保留草稿'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('替换'),
              ),
            ],
          ),
        );
        if (replace != true) return;
        draft = null;
      }
      draft ??= ReceiptDraft.start(
        widget.customerCode,
        _summary.customerName.isEmpty
            ? widget.customerName ?? widget.customerCode
            : _summary.customerName,
        selected,
      );
      await store.save(draft);
      if (!mounted) return;
      await context.push('/receipt/register', extra: draft);
      if (mounted) await _loadFirst();
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  void _back() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      context.go('/home');
    }
  }

  Future<void> _scanCustomer() async {
    final resolved = await showModalBottomSheet<ReceivablePageData>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _CustomerCodeScanSheet(
        onResolve: (code) => _service.page(customerCode: code, pageNo: 1),
      ),
    );
    if (resolved == null || !mounted) return;
    final code = resolved.summary.customerCode;
    if (code.isNotEmpty && code != widget.customerCode) {
      context.pushReplacement(
        '/receivables/${Uri.encodeComponent(code)}',
        extra: resolved.summary.customerName,
      );
      return;
    }
    // 扫码结果已经在服务端重新校验归属和锁状态；当前客户直接采用该真实分页。
    setState(() {
      _records = resolved.records;
      _summary = resolved.summary;
      _pageNo = resolved.pageNo;
      _total = resolved.total;
      _selected.clear();
      _error = null;
      _loadMoreError = null;
    });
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
              title: '收款 · 选应收',
              onBack: _back,
              trailing: IconButton(
                key: const Key('receivables-scan-customer'),
                tooltip: '扫码枪或手工输入客户码',
                onPressed: _scanCustomer,
                icon: const Icon(Icons.qr_code_scanner, size: 20),
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _loadFirst,
                color: SalesColors.brand,
                child: ListView(
                  key: const Key('receivables-scroll'),
                  controller: _scrollCtrl,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                  children: [
                    _buildCustomerHeader(),
                    const SizedBox(height: 12),
                    _buildFilters(),
                    _buildListHeader(),
                    _buildContent(),
                    _buildLockNote(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCustomerHeader() {
    final name = _summary.customerName.isEmpty
        ? widget.customerName ?? widget.customerCode
        : _summary.customerName;
    final avatar = name.isEmpty
        ? '客户'
        : String.fromCharCodes(name.runes.take(2));
    return AppCard.p12(
      margin: EdgeInsets.zero,
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: SalesColors.brandSoft,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Text(
              avatar,
              style: const TextStyle(
                color: SalesColors.brand,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.lg,
                ),
                const SizedBox(height: 4),
                Text(
                  '${_summary.customerCode} · ${_summary.warehouseName.isEmpty ? '当前仓' : _summary.warehouseName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text('应收合计', style: SalesText.t4),
              const SizedBox(height: 4),
              Text(
                _summary.totalUnreceived == null
                    ? '¥—'
                    : formatMoneySymbol(_summary.totalUnreceived!),
                style: const TextStyle(
                  color: SalesColors.red,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFilters() {
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 40,
            child: TextField(
              key: const Key('receivables-keyword'),
              controller: _keywordCtrl,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _loadFirst(),
              decoration: InputDecoration(
                hintText: '应收单号 / 来源发货单号',
                prefixIcon: const Icon(Icons.search, size: 19),
                suffixIcon: IconButton(
                  key: const Key('receivables-search'),
                  tooltip: '查询',
                  onPressed: _loadFirst,
                  icon: const Icon(Icons.arrow_forward, size: 18),
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 9),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor: SalesColors.surface,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        FilterChip(
          key: const Key('receivables-overdue-only'),
          label: const Text('仅逾期'),
          selected: _overdueOnly,
          onSelected: (value) {
            setState(() => _overdueOnly = value);
            _loadFirst();
          },
        ),
      ],
    );
  }

  Widget _buildListHeader() {
    final selectable = _records.where((row) => row.selectable);
    final allSelected =
        selectable.isNotEmpty &&
        selectable.every((row) => _selected.contains(_keyOf(row)));
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '选择要核销的应收单（已加载 ${_records.length}/$_total）',
              style: SalesText.t4,
            ),
          ),
          TextButton(
            key: const Key('receivables-select-all'),
            onPressed: selectable.isEmpty ? null : _selectAllLoaded,
            child: Text(allSelected ? '取消全选' : '全选已加载'),
          ),
        ],
      ),
    );
  }

  Widget _buildContent() {
    if (_loading && _records.isEmpty) {
      return const SizedBox(height: 260, child: AppLoadingView());
    }
    if (_error != null && _records.isEmpty) {
      return SizedBox(
        height: 260,
        child: AppErrorView(message: _error!, onRetry: _loadFirst),
      );
    }
    if (_records.isEmpty) {
      return const SizedBox(
        height: 220,
        child: AppEmptyView('该客户没有符合条件的未收应收', icon: Icons.payments_outlined),
      );
    }
    return Column(
      children: [
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('刷新失败：$_error', style: SalesText.t4),
          ),
        AppCard.p12(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < _records.length; i++)
                _ReceivableRow(
                  item: _records[i],
                  selected: _selected.contains(_keyOf(_records[i])),
                  showDivider: i < _records.length - 1,
                  onTap: () => _toggle(_records[i]),
                ),
            ],
          ),
        ),
        _buildPaginationFooter(),
      ],
    );
  }

  Widget _buildPaginationFooter() {
    if (_loadMoreError != null) {
      return Column(
        children: [
          const SizedBox(height: 8),
          Text(_loadMoreError!, style: SalesText.t4),
          TextButton(onPressed: _loadMore, child: const Text('重试加载下一页')),
        ],
      );
    }
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }
    if (!_hasMore) return const SizedBox(height: 8);
    return Center(
      child: TextButton(
        key: const Key('receivables-load-more'),
        onPressed: _loadMore,
        child: Text('加载更多（$_total 笔中的 ${_records.length} 笔）'),
      ),
    );
  }

  Widget _buildLockNote() {
    return const AppCard.p12(
      backgroundColor: Color(0xFFF2F7FF),
      borderColor: Color(0xFFDCE8FD),
      child: Text(
        '提交收款后，所选应收才会标记为【结算中】；财务确认前后台与其他人都不能重复结算。'
        '当前页面只做真实查询和本地预选，不会修改应收状态。',
        style: TextStyle(fontSize: 12, height: 1.55, color: Color(0xFF2C5DA8)),
      ),
    );
  }

  Widget _buildActionBar() {
    final amount = _selectedAmount;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        decoration: const BoxDecoration(
          color: SalesColors.surface,
          border: Border(top: BorderSide(color: SalesColors.line)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('下一步核对金额与凭证；提交时由服务端重新验余额并原子锁单', style: SalesText.t4),
            const SizedBox(height: 7),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '已选 ${_selected.length} 笔 · 未收',
                        style: SalesText.t4,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        amount == null ? '¥—' : formatMoneySymbol(amount),
                        key: const Key('receivables-selected-amount'),
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          color: SalesColors.ink,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 112,
                  child: AppButton(
                    '下一步',
                    key: const Key('receivables-next'),
                    busy: _preparing,
                    onPressed:
                        amount != null && amount > 0 && _selected.length <= 100
                        ? _next
                        : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomerCodeScanSheet extends StatefulWidget {
  final Future<ReceivablePageData> Function(String customerCode) onResolve;

  const _CustomerCodeScanSheet({required this.onResolve});

  @override
  State<_CustomerCodeScanSheet> createState() => _CustomerCodeScanSheetState();
}

class _CustomerCodeScanSheetState extends State<_CustomerCodeScanSheet> {
  late final BarcodeInputController _barcode = BarcodeInputController(
    buffer: BarcodeScanBuffer(onBarcode: _resolve),
  );
  bool _resolving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _barcode.arm();
    });
  }

  @override
  void dispose() {
    _barcode.dispose();
    super.dispose();
  }

  Future<void> _resolve(String rawCode) async {
    final code = rawCode.trim();
    if (code.isEmpty || _resolving) return;
    setState(() {
      _resolving = true;
      _error = null;
    });
    try {
      final result = await widget.onResolve(code);
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } catch (e) {
      if (mounted) {
        setState(() {
          _resolving = false;
          _error = ApiService.friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          20,
          16,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('扫描客户码', style: SalesText.lg),
            const SizedBox(height: 6),
            Text('支持 USB/蓝牙扫码枪或手工输入客户编码；当前版本不调用相机。', style: SalesText.t3),
            const SizedBox(height: 14),
            BarcodeInputField(
              key: const Key('customer-code-scan-input'),
              controller: _barcode,
              hintText: '扫描或输入客户编码后回车',
              enabled: !_resolving,
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: SalesText.t3.copyWith(color: SalesColors.red),
              ),
            ],
            const SizedBox(height: 16),
            AppButton(
              _resolving ? '正在核验客户…' : '定位客户应收',
              key: const Key('customer-code-scan-submit'),
              block: true,
              busy: _resolving,
              onPressed: _resolving ? null : _barcode.submit,
            ),
          ],
        ),
      ),
    );
  }
}

class _ReceivableRow extends StatelessWidget {
  final ReceivableItem item;
  final bool selected;
  final bool showDivider;
  final VoidCallback onTap;

  const _ReceivableRow({
    required this.item,
    required this.selected,
    required this.showDivider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = item.selectable;
    final color = enabled ? SalesColors.ink : SalesColors.ink3;
    return InkWell(
      key: Key('ar-row-${item.arNo}'),
      onTap: enabled ? onTap : null,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: BoxDecoration(
          border: showDivider
              ? const Border(bottom: BorderSide(color: SalesColors.line2))
              : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                selected
                    ? Icons.check_box
                    : enabled
                    ? Icons.check_box_outline_blank
                    : Icons.lock_outline,
                key: Key('ar-check-${item.arNo}'),
                size: 20,
                color: selected
                    ? SalesColors.brand
                    : enabled
                    ? SalesColors.ink3
                    : SalesColors.amber,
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
                          item.arNo,
                          overflow: TextOverflow.ellipsis,
                          style: SalesText.t2.copyWith(
                            color: color,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (item.settling)
                        const AppBadge.amber('结算中')
                      else if (item.overdue)
                        AppBadge.red('逾期 ${item.overdueDays} 天')
                      else
                        const AppBadge.gray('未逾期'),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${_shortDate(item.billDate)} 出库 · 未收 '
                    '${item.unreceivedAmount == null ? '¥—' : formatMoneySymbol(item.unreceivedAmount!)}',
                    style: SalesText.t4.copyWith(
                      color: enabled ? SalesColors.ink2 : SalesColors.ink3,
                    ),
                  ),
                  if (item.disabledReason.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      item.disabledReason,
                      key: Key('ar-disabled-${item.arNo}'),
                      style: SalesText.t4.copyWith(color: SalesColors.amber),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _shortDate(String? value) {
    if (value == null || value.length < 10) return '—';
    return value.substring(5, 10);
  }
}
