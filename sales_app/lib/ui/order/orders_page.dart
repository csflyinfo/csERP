import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/order.dart';
import '../../services/api_service.dart';
import '../../services/order_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/date_text.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 我的单据（原型 13）：本人当前仓真实订单、状态计数与筛选。
class OrdersPage extends StatefulWidget {
  final OrderService? service;

  const OrdersPage({super.key, this.service});

  @override
  State<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends State<OrdersPage> {
  static const _quickTabs = [
    ('ALL', '全部'),
    ('PENDING', '待审核'),
    ('WAIT_SHIP', '待发货'),
    ('DELIVERING', '配送中'),
    ('SIGNED', '已签收'),
    ('CANCELLED', '已取消'),
  ];

  final _scrollCtrl = ScrollController();
  late final OrderService _service = widget.service ?? OrderService.instance;

  List<OrderListItem> _orders = const [];
  Map<String, int> _statusCounts = const {};
  int _pageNo = 0;
  int _total = 0;
  int _generation = 0;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  String? _loadMoreError;

  String _quick = 'ALL';
  String _keyword = '';
  String _dateFrom = '';
  String _dateTo = '';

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

  bool get _hasMore => _orders.length < _total;
  bool get _hasFilter =>
      _keyword.isNotEmpty || _dateFrom.isNotEmpty || _dateTo.isNotEmpty;

  Map<String, dynamic> get _filters => {
    'quick': _quick,
    if (_keyword.isNotEmpty) 'keyword': _keyword,
    if (_dateFrom.isNotEmpty) 'dateFrom': _dateFrom,
    if (_dateTo.isNotEmpty) 'dateTo': _dateTo,
  };

  void _onScroll() {
    if (!_scrollCtrl.hasClients ||
        _scrollCtrl.position.pixels <
            _scrollCtrl.position.maxScrollExtent - 220) {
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
        pageSize: 20,
        filters: Map<String, dynamic>.unmodifiable(_filters),
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _orders = append
            ? (List<OrderListItem>.of(_orders)..addAll(result.records))
            : result.records;
        _statusCounts = result.statusCounts;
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

  void _selectQuick(String quick) {
    if (_quick == quick) return;
    setState(() => _quick = quick);
    _loadFirst();
  }

  Future<void> _openFilters() async {
    final result = await showModalBottomSheet<_OrderFilter>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _OrderFilterSheet(
        initial: _OrderFilter(
          keyword: _keyword,
          dateFrom: _dateFrom,
          dateTo: _dateTo,
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _keyword = result.keyword;
      _dateFrom = result.dateFrom;
      _dateTo = result.dateTo;
    });
    _loadFirst();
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
              title: '我的单据',
              onBack: _back,
              trailing: IconButton(
                key: const Key('orders-filter'),
                tooltip: '按客户 / 日期筛选',
                onPressed: _openFilters,
                icon: Icon(
                  Icons.filter_list,
                  size: 21,
                  color: _hasFilter ? SalesColors.brand : SalesColors.ink,
                ),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
            ),
            SizedBox(
              height: 47,
              child: ListView.separated(
                key: const Key('orders-quick-tabs'),
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                itemCount: _quickTabs.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final tab = _quickTabs[index];
                  final count = _statusCount(tab.$1);
                  final label = tab.$1 == 'ALL' || count == 0
                      ? tab.$2
                      : '${tab.$2} $count';
                  return _QuickChip(
                    key: Key('orders-quick-${tab.$1}'),
                    label: label,
                    selected: _quick == tab.$1,
                    onTap: () => _selectQuick(tab.$1),
                  );
                },
              ),
            ),
            if (_loading && _orders.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _loadFirst,
                color: SalesColors.brand,
                child: ListView(
                  key: const Key('orders-scroll'),
                  controller: _scrollCtrl,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
                  children: [_buildContent()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  int _statusCount(String quick) => switch (quick) {
    'PENDING' => _statusCounts['PENDING'] ?? 0,
    'WAIT_SHIP' =>
      (_statusCounts['WAIT_SHIP'] ?? 0) + (_statusCounts['WAIT_SIGN'] ?? 0),
    'DELIVERING' => _statusCounts['DELIVERING'] ?? 0,
    'SIGNED' =>
      (_statusCounts['SIGNED'] ?? 0) + (_statusCounts['PARTIAL_REJECT'] ?? 0),
    'CANCELLED' => _statusCounts['CANCELLED'] ?? 0,
    _ => 0,
  };

  Widget _buildContent() {
    if (_loading && _orders.isEmpty) {
      return const SizedBox(height: 360, child: AppLoadingView());
    }
    if (_error != null && _orders.isEmpty) {
      return SizedBox(
        height: 360,
        child: AppErrorView(message: _error!, onRetry: _loadFirst),
      );
    }
    if (_orders.isEmpty) {
      return const SizedBox(
        height: 300,
        child: AppEmptyView(
          '没有符合条件的订单\n可调整状态或筛选条件',
          icon: Icons.receipt_long_outlined,
        ),
      );
    }
    return Column(
      children: [
        if (_error != null)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: SalesColors.redSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _error!,
                    style: SalesText.t4.copyWith(color: SalesColors.red),
                  ),
                ),
                TextButton(onPressed: _loadFirst, child: const Text('重试')),
              ],
            ),
          ),
        AppCard.p12(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < _orders.length; i++)
                _OrderRow(
                  order: _orders[i],
                  showDivider: i < _orders.length - 1,
                  onTap: () => context.push(
                    '/orders/${Uri.encodeComponent(_orders[i].orderNo)}',
                  ),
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
        padding: EdgeInsets.all(18),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }
    if (!_hasMore) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(child: Text('已加载全部 $_total 笔订单', style: SalesText.t4)),
      );
    }
    return Center(
      child: TextButton.icon(
        key: const Key('orders-load-more'),
        onPressed: _loadMore,
        icon: const Icon(Icons.expand_more, size: 17),
        label: Text('加载更多（$_total 笔中的 ${_orders.length} 笔）'),
      ),
    );
  }
}

class _QuickChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _QuickChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(15),
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? SalesColors.brandSoft : SalesColors.surface,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: selected ? SalesColors.brand : SalesColors.line,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: selected ? SalesColors.brand : SalesColors.ink2,
          ),
        ),
      ),
    );
  }
}

class _OrderRow extends StatelessWidget {
  final OrderListItem order;
  final bool showDivider;
  final VoidCallback onTap;

  const _OrderRow({
    required this.order,
    required this.showDivider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cancelled = order.progressCode == 'CANCELLED';
    final subtitle = cancelled && (order.remark?.isNotEmpty ?? false)
        ? '${order.customerName} · ${order.remark}'
        : '${order.customerName} · ${order.deliveryText}';
    return InkWell(
      key: Key('order-row-${order.orderNo}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: BoxDecoration(
          border: showDivider
              ? const Border(bottom: BorderSide(color: SalesColors.line2))
              : null,
        ),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    order.orderNo,
                    overflow: TextOverflow.ellipsis,
                    style: SalesText.t2.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                AppBadge(
                  order.progressText.isEmpty
                      ? order.progressCode
                      : order.progressText,
                  kind: _badgeKind(order.progressCode),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SalesText.t4,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    formatOrderSubmittedAt(order.createdAt),
                    style: SalesText.t4,
                  ),
                ),
                Text(
                  order.amount == null
                      ? '¥—'
                      : formatMoneySymbol(order.amount!),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: cancelled ? SalesColors.ink3 : SalesColors.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  BadgeKind _badgeKind(String code) => switch (code) {
    'PENDING' => BadgeKind.amber,
    'SIGNED' => BadgeKind.green,
    'PARTIAL_REJECT' => BadgeKind.amber,
    'REJECTED' || 'CANCELLED' => BadgeKind.gray,
    'DELIVERING' => BadgeKind.violet,
    _ => BadgeKind.blue,
  };
}

class _OrderFilter {
  final String keyword;
  final String dateFrom;
  final String dateTo;

  const _OrderFilter({this.keyword = '', this.dateFrom = '', this.dateTo = ''});
}

class _OrderFilterSheet extends StatefulWidget {
  final _OrderFilter initial;

  const _OrderFilterSheet({required this.initial});

  @override
  State<_OrderFilterSheet> createState() => _OrderFilterSheetState();
}

class _OrderFilterSheetState extends State<_OrderFilterSheet> {
  late final _keywordCtrl = TextEditingController(text: widget.initial.keyword);
  late final _fromCtrl = TextEditingController(text: widget.initial.dateFrom);
  late final _toCtrl = TextEditingController(text: widget.initial.dateTo);
  String? _error;

  @override
  void dispose() {
    _keywordCtrl.dispose();
    _fromCtrl.dispose();
    _toCtrl.dispose();
    super.dispose();
  }

  bool _validDate(String value) {
    if (value.isEmpty) return true;
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return false;
    final parsed = DateTime.tryParse(value);
    return parsed != null &&
        parsed.year.toString().padLeft(4, '0') == value.substring(0, 4) &&
        parsed.month.toString().padLeft(2, '0') == value.substring(5, 7) &&
        parsed.day.toString().padLeft(2, '0') == value.substring(8, 10);
  }

  void _apply() {
    final from = _fromCtrl.text.trim();
    final to = _toCtrl.text.trim();
    if (!_validDate(from) || !_validDate(to)) {
      setState(() => _error = '日期格式应为 YYYY-MM-DD，且必须是有效日期');
      return;
    }
    if (from.isNotEmpty && to.isNotEmpty && from.compareTo(to) > 0) {
      setState(() => _error = '开始日期不能晚于结束日期');
      return;
    }
    Navigator.pop(
      context,
      _OrderFilter(
        keyword: _keywordCtrl.text.trim(),
        dateFrom: from,
        dateTo: to,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        18,
        18,
        18 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('筛选订单', style: SalesText.lg),
            const SizedBox(height: 16),
            TextField(
              key: const Key('orders-filter-keyword'),
              controller: _keywordCtrl,
              decoration: const InputDecoration(
                labelText: '客户 / 订单号',
                hintText: '输入客户名称或订单号',
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('orders-filter-from'),
                    controller: _fromCtrl,
                    keyboardType: TextInputType.datetime,
                    decoration: const InputDecoration(
                      labelText: '开始日期',
                      hintText: 'YYYY-MM-DD',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    key: const Key('orders-filter-to'),
                    controller: _toCtrl,
                    keyboardType: TextInputType.datetime,
                    decoration: const InputDecoration(
                      labelText: '结束日期',
                      hintText: 'YYYY-MM-DD',
                    ),
                  ),
                ),
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  _error!,
                  style: SalesText.t4.copyWith(color: SalesColors.red),
                ),
              ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    '清空筛选',
                    kind: AppButtonKind.line,
                    onPressed: () =>
                        Navigator.pop(context, const _OrderFilter()),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AppButton(
                    '查看结果',
                    key: const Key('orders-filter-apply'),
                    onPressed: _apply,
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
