import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/return.dart';
import '../../services/api_service.dart';
import '../../services/return_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 退货进度（屏22 顶部「进度」入口）。
///
/// 真实 /sales/app/return/page：状态筛选（summary.statusCounts 计数徽标）、
/// 按单/按品筛选、真实分页/刷新/空错重试；行点击进真实详情。
class ReturnRecordsPage extends StatefulWidget {
  final ReturnService? service;

  const ReturnRecordsPage({super.key, this.service});

  @override
  State<ReturnRecordsPage> createState() => _ReturnRecordsPageState();
}

class _ReturnRecordsPageState extends State<ReturnRecordsPage> {
  static const _statusOrder = [
    'PENDING',
    'APPROVED',
    'CONFIRMED',
    'REJECTED',
    'CANCELLED',
    'INBOUND',
    'REVERSED',
  ];

  late final ReturnService _service = widget.service ?? ReturnService.instance;

  final _scrollCtrl = ScrollController();
  List<ReturnListRow> _rows = const [];
  Map<String, int> _statusCounts = const {};
  int _pageNo = 0;
  int _total = 0;
  int _generation = 0;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  String? _loadMoreError;

  String? _status; // null=全部
  String? _mode; // BY_BILL / BY_GOODS / null=全部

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

  bool get _hasMore => _rows.length < _total;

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
      final result = await _service.records(
        pageNo: pageNo,
        pageSize: 20,
        status: _status ?? '',
        returnMode: _mode ?? '',
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _rows = append
            ? (List<ReturnListRow>.of(_rows)..addAll(result.records))
            : result.records;
        _pageNo = result.pageNo;
        _total = result.total;
        if (result.statusCounts.isNotEmpty) {
          _statusCounts = result.statusCounts;
        }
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

  void _setStatus(String? status) {
    if (_status == status) return;
    setState(() => _status = status);
    _loadFirst();
  }

  void _setMode(String? mode) {
    if (_mode == mode) return;
    setState(() => _mode = mode);
    _loadFirst();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(title: '退货进度', onBack: () => context.pop()),
            _buildFilters(),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildFilters() {
    final counts = _statusCounts;
    final totalCount = counts.values.fold(0, (s, c) => s + c);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 46,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              _statusChip('全部', _status == null, count: totalCount),
              for (final status in _statusOrder)
                if (counts.containsKey(status))
                  _statusChip(
                    returnStatusText(status),
                    _status == status,
                    status: status,
                    count: counts[status] ?? 0,
                  ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              _modeChip(
                '全部类型',
                _mode == null,
                key: const Key('return-record-mode-all'),
                onTap: () => _setMode(null),
              ),
              _modeChip(
                '按单退货',
                _mode == 'BY_BILL',
                key: const Key('return-record-mode-BY_BILL'),
                onTap: () => _setMode('BY_BILL'),
              ),
              _modeChip(
                '按品退货',
                _mode == 'BY_GOODS',
                key: const Key('return-record-mode-BY_GOODS'),
                onTap: () => _setMode('BY_GOODS'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _statusChip(
    String label,
    bool selected, {
    String? status,
    required int count,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        key: status == null
            ? const Key('return-record-status-all')
            : Key('return-record-status-$status'),
        onTap: () => _setStatus(status),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? SalesColors.brand : SalesColors.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? SalesColors.brand : SalesColors.line2,
            ),
          ),
          child: Text(
            '$label $count',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: selected ? Colors.white : SalesColors.ink2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _modeChip(
    String label,
    bool selected, {
    Key? key,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? SalesColors.brandSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? SalesColors.brand : SalesColors.line2,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? SalesColors.brand : SalesColors.ink2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _rows.isEmpty) {
      return const AppLoadingView(message: '加载退货记录…');
    }
    if (_error != null && _rows.isEmpty) {
      return AppErrorView(message: _error!, onRetry: _loadFirst);
    }
    if (_rows.isEmpty) {
      return const AppEmptyView('没有退货记录', icon: Icons.receipt_long_outlined);
    }
    return RefreshIndicator(
      onRefresh: _loadFirst,
      color: SalesColors.brand,
      child: ListView(
        key: const Key('return-records-scroll'),
        controller: _scrollCtrl,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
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
            child: Column(
              children: [
                for (var i = 0; i < _rows.length; i++)
                  _row(_rows[i], i < _rows.length - 1),
              ],
            ),
          ),
          _buildFooter(),
        ],
      ),
    );
  }

  Widget _row(ReturnListRow row, bool showDivider) {
    return InkWell(
      key: Key('return-record-${row.applyNo}'),
      onTap: () => context.push('/return/${Uri.encodeComponent(row.applyNo)}'),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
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
                    row.applyNo,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SalesText.t2.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                AppBadge(row.statusText, kind: _badgeKind(row.status)),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    row.customerName.isEmpty
                        ? row.customerCode
                        : '${row.customerName}（${row.customerCode}）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SalesText.t3,
                  ),
                ),
                Text(row.modeText, style: SalesText.t4),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    row.createdAt.length >= 16
                        ? row.createdAt.substring(0, 16)
                        : row.createdAt,
                    style: SalesText.t4,
                  ),
                ),
                Text(
                  row.amount == null
                      ? '金额 —'
                      : '金额 ¥${formatMoneyCompact(row.amount!)}',
                  style: SalesText.t4,
                ),
              ],
            ),
          ],
        ),
      ),
    );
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

  Widget _buildFooter() {
    if (_loadMoreError != null) {
      return Column(
        children: [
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
        child: Center(child: Text('已加载全部 $_total 条', style: SalesText.t4)),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: TextButton.icon(
          key: const Key('return-record-load-more'),
          onPressed: _loadMore,
          icon: const Icon(Icons.expand_more, size: 17),
          label: Text('加载更多（$_total 条中的 ${_rows.length} 条）'),
        ),
      ),
    );
  }
}
