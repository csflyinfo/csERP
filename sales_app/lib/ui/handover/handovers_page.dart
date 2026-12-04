import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/handover.dart';
import '../../services/api_service.dart';
import '../../services/handover_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/date_text.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 交账记录（原型 20）：本人当前仓真实状态、差异筛选与服务端分页。
class HandoversPage extends StatefulWidget {
  final HandoverService? service;
  final ValueChanged<HandoverRecord>? onOpen;

  const HandoversPage({super.key, this.service, this.onOpen});

  @override
  State<HandoversPage> createState() => _HandoversPageState();
}

class _HandoversPageState extends State<HandoversPage> {
  static const _tabs = [
    ('', '全部'),
    ('PENDING_CONFIRM', '待确认'),
    ('APPROVED', '已确认'),
    ('DIFFERENCE', '有差异'),
  ];

  final _scrollCtrl = ScrollController();
  late final HandoverService _service =
      widget.service ?? HandoverService.instance;
  List<HandoverRecord> _records = const [];
  Map<String, int> _counts = const {};
  String _status = '';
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
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    await _loadPage(_pageNo + 1, generation: _generation, append: true);
  }

  Future<void> _loadPage(
    int pageNo, {
    required int generation,
    required bool append,
  }) async {
    try {
      final result = await _service.page(pageNo: pageNo, status: _status);
      if (!mounted || generation != _generation) return;
      setState(() {
        _records = append
            ? (List<HandoverRecord>.of(_records)..addAll(result.records))
            : result.records;
        _counts = result.statusCounts;
        _pageNo = result.pageNo;
        _total = result.total;
        _error = null;
        _loadMoreError = null;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        if (append) {
          _loadMoreError = ApiService.friendlyError(e);
        } else {
          _error = ApiService.friendlyError(e);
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

  void _open(HandoverRecord record) {
    if (widget.onOpen != null) {
      widget.onOpen!(record);
    } else {
      context.push('/handover/${Uri.encodeComponent(record.handoverNo)}');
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
              title: '交账记录',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            SizedBox(
              height: 47,
              child: ListView.separated(
                key: const Key('handovers-status-tabs'),
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                itemCount: _tabs.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final tab = _tabs[index];
                  final count = _counts[tab.$1.isEmpty ? 'all' : tab.$1] ?? 0;
                  return ChoiceChip(
                    key: Key(
                      'handovers-status-${tab.$1.isEmpty ? 'ALL' : tab.$1}',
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
            if (_loading && _records.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _loadFirst,
                color: SalesColors.brand,
                child: ListView(
                  key: const Key('handovers-scroll'),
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
        child: AppEmptyView(
          '没有符合条件的交账记录',
          icon: Icons.account_balance_wallet_outlined,
        ),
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
                _HandoverRow(
                  record: _records[i],
                  showDivider: i < _records.length - 1,
                  onTap: () => _open(_records[i]),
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
              key: const Key('handovers-load-more'),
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
        '差异单不会自动核销，需财务与业务员核对并驳回后重新交账。驳回只退回当次交账占用；后续核销与应收锁状态以交账详情逐笔回读为准。',
        style: SalesText.t4,
      ),
    );
  }
}

class _HandoverRow extends StatelessWidget {
  final HandoverRecord record;
  final bool showDivider;
  final VoidCallback onTap;

  const _HandoverRow({
    required this.record,
    required this.showDivider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pending = record.status == 'PENDING_CONFIRM';
    final approved = record.status == 'APPROVED';
    final avatarText = record.hasDifference && pending
        ? '差'
        : approved
        ? '✓'
        : record.status == 'REJECTED'
        ? '驳'
        : '待';
    final amount = record.actualAmountCents == null
        ? '¥—'
        : formatMoneySymbol(record.actualAmountCents! / 100);
    final meta = record.hasDifference
        ? '${formatOrderSubmittedAt(record.submittedAt)} · 应交 ${_money(record.expectedAmountCents)} / 实缴 ${_money(record.actualAmountCents)} · 差 ${_money(record.differenceAmountCents)}'
        : '${formatOrderSubmittedAt(record.submittedAt)} · ${record.receiptCount} 笔 · 实缴 $amount'
              '${approved ? ' · 已自动核销' : ''}';
    return InkWell(
      key: Key('handover-row-${record.handoverNo}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
                color: approved ? SalesColors.greenSoft : SalesColors.amberSoft,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                avatarText,
                style: TextStyle(
                  color: approved ? SalesColors.green : SalesColors.amber,
                  fontWeight: FontWeight.w700,
                ),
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
                          record.handoverNo,
                          overflow: TextOverflow.ellipsis,
                          style: SalesText.t2,
                        ),
                      ),
                      const SizedBox(width: 6),
                      handoverStatusBadge(record),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(meta, style: SalesText.t4),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _money(int? cents) =>
      cents == null ? '¥—' : formatMoneyCompactSymbol(cents / 100);
}

AppBadge handoverStatusBadge(HandoverRecord record) {
  if (record.status == 'PENDING_CONFIRM' && record.hasDifference) {
    return const AppBadge.red('有差异 · 待处理');
  }
  return switch (record.status) {
    'PENDING_CONFIRM' => const AppBadge.amber('待财务确认'),
    'APPROVED' => const AppBadge.green('已确认'),
    'REJECTED' => const AppBadge.red('已驳回'),
    _ => AppBadge.gray(
      record.statusText.isEmpty ? record.status : record.statusText,
    ),
  };
}
