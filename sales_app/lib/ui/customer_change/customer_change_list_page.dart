import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/customer_change.dart';
import '../../services/api_service.dart';
import '../../services/customer_change_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/date_text.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 客户档案变更进度（原型屏 8）：五状态筛选、详情（字段级 diff）、
/// PENDING 撤回确认、REJECTED 重新提交（新申请）。
class CustomerChangeListPage extends StatefulWidget {
  final CustomerChangeService? service;
  final void Function(CustomerChangeListItem item)? onOpenDetail;
  final void Function(CustomerChangeListItem item)? onReSubmit;

  const CustomerChangeListPage({
    super.key,
    this.service,
    this.onOpenDetail,
    this.onReSubmit,
  });

  @override
  State<CustomerChangeListPage> createState() => _CustomerChangeListPageState();
}

class _CustomerChangeListPageState extends State<CustomerChangeListPage> {
  static const _tabs = [
    ('', '全部'),
    ('PENDING', '待审核'),
    ('APPROVED', '已通过'),
    ('REJECTED', '已驳回'),
    ('CANCELLED', '已撤回'),
  ];

  final _scrollCtrl = ScrollController();
  late final CustomerChangeService _service =
      widget.service ?? CustomerChangeService.instance;
  List<CustomerChangeListItem> _records = const [];
  String _status = '';
  int _pageNo = 0;
  int _total = 0;
  int _generation = 0;
  bool _loading = false;
  bool _loadingMore = false;
  bool _cancelling = false;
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
    if (_scrollCtrl.hasClients &&
        _scrollCtrl.position.pixels >=
            _scrollCtrl.position.maxScrollExtent - 180) {
      _loadMore();
    }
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
    setState(() => _loadingMore = true);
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
            ? (List<CustomerChangeListItem>.of(_records)
                ..addAll(result.records))
            : result.records;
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

  Future<void> _open(CustomerChangeListItem item) async {
    if (widget.onOpenDetail != null) {
      widget.onOpenDetail!(item);
      return;
    }
    try {
      final detail = await _service.detail(item.applyId);
      if (!mounted) return;
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _ChangeDetailSheet(detail: detail),
      );
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e), error: true);
    }
  }

  Future<void> _cancel(CustomerChangeListItem item) async {
    if (_cancelling) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('撤回变更申请'),
        content: Text('确定撤回对「${item.customerName}」的变更申请吗？撤回后需重新提交才会再次进入审核。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认撤回'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _cancelling = true);
    try {
      await _service.cancel(item.applyId);
      if (!mounted) return;
      toast(context, '已撤回');
      setState(() => _cancelling = false);
      _loadFirst();
    } catch (e) {
      if (mounted) {
        setState(() => _cancelling = false);
        toast(context, ApiService.friendlyError(e), error: true);
      }
    }
  }

  void _reSubmit(CustomerChangeListItem item) {
    if (widget.onReSubmit != null) {
      widget.onReSubmit!(item);
    } else {
      context.push(
        '/customer-change/${Uri.encodeComponent(item.customerCode)}'
        '?customerName=${Uri.encodeComponent(item.customerName)}',
      );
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
              title: '档案变更进度',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            SizedBox(
              height: 47,
              child: ListView.separated(
                key: const Key('customer-change-status-tabs'),
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                itemCount: _tabs.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final tab = _tabs[index];
                  return ChoiceChip(
                    key: Key(
                      'customer-change-status-${tab.$1.isEmpty ? 'ALL' : tab.$1}',
                    ),
                    label: Text(tab.$2),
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
                  key: const Key('customer-change-scroll'),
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
        child: AppEmptyView('暂无档案变更申请', icon: Icons.edit_note_outlined),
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
                _ChangeRow(
                  item: _records[i],
                  showDivider: i < _records.length - 1,
                  cancelling: _cancelling,
                  onTap: () => _open(_records[i]),
                  onCancel: () => _cancel(_records[i]),
                  onReSubmit: () => _reSubmit(_records[i]),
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
              key: const Key('customer-change-load-more'),
              onPressed: _loadMore,
              child: Text('加载更多（$_total 条中的 ${_records.length} 条）'),
            ),
          ),
      ],
    );
  }
}

class _ChangeRow extends StatelessWidget {
  final CustomerChangeListItem item;
  final bool showDivider;
  final bool cancelling;
  final VoidCallback onTap;
  final VoidCallback onCancel;
  final VoidCallback onReSubmit;

  const _ChangeRow({
    required this.item,
    required this.showDivider,
    required this.cancelling,
    required this.onTap,
    required this.onCancel,
    required this.onReSubmit,
  });

  @override
  Widget build(BuildContext context) {
    final pending = item.status == 'PENDING';
    final rejected = item.status == 'REJECTED';
    return InkWell(
      key: Key('customer-change-row-${item.applyId}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
                    item.customerName,
                    overflow: TextOverflow.ellipsis,
                    style: SalesText.t2,
                  ),
                ),
                const SizedBox(width: 6),
                changeStatusBadge(item.status),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              item.summary.isEmpty ? '档案变更' : item.summary,
              style: SalesText.t3,
            ),
            const SizedBox(height: 2),
            Text(
              [
                item.applyId,
                formatOrderSubmittedAt(item.createdAt),
                if (rejected && item.auditReason.isNotEmpty)
                  '驳回原因：${item.auditReason}',
              ].join(' · '),
              style: SalesText.t4,
            ),
            if (pending) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: AppButton(
                      '撤回申请',
                      kind: AppButtonKind.danger,
                      height: 34,
                      busy: cancelling,
                      onPressed: onCancel,
                    ),
                  ),
                ],
              ),
            ] else if (rejected) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: AppButton(
                      '重新提交',
                      kind: AppButtonKind.ghost,
                      height: 34,
                      onPressed: onReSubmit,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

AppBadge changeStatusBadge(String status) => switch (status) {
  'PENDING' => const AppBadge.amber('待审核'),
  'APPROVED' => const AppBadge.green('已通过'),
  'REJECTED' => const AppBadge.red('已驳回'),
  'CANCELLED' => const AppBadge.gray('已撤回'),
  _ => AppBadge.gray(status),
};

class _ChangeDetailSheet extends StatelessWidget {
  final CustomerChangeDetail detail;

  const _ChangeDetailSheet({required this.detail});

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.82,
      maxChildSize: 0.92,
      builder: (context, scrollController) => Column(
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Text('变更详情', style: SalesText.t2),
          ),
          Expanded(
            child: ListView(
              key: const Key('customer-change-detail-sheet'),
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                AppCard(
                  margin: EdgeInsets.zero,
                  child: Column(
                    children: [
                      _row('客户', detail.customerName),
                      _row('客户编码', detail.customerCode),
                      _row('申请编号', detail.applyId),
                      _row('状态', _statusText(detail.status)),
                      _row('提交时间', formatOrderSubmittedAt(detail.createdAt)),
                      if (detail.reason.isNotEmpty) _row('变更说明', detail.reason),
                      if (detail.auditedAt.isNotEmpty)
                        _row(
                          '审核时间',
                          formatOrderSubmittedAt(
                            detail.auditedAt,
                            includeSubmitSuffix: false,
                          ),
                        ),
                      if (detail.auditReason.isNotEmpty)
                        _row('审核意见', detail.auditReason),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('变更内容', style: SalesText.label),
                      const SizedBox(height: 4),
                      if (detail.diff.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text('无字段级变更记录', style: SalesText.t3),
                        )
                      else
                        for (final diff in detail.diff) ...[
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(diff.field, style: SalesText.t2),
                                const SizedBox(height: 2),
                                Text(
                                  '变更前：${diff.before.isEmpty ? '（空）' : diff.before}',
                                  style: SalesText.t4,
                                ),
                                Text(
                                  '变更后：${diff.after.isEmpty ? '（空）' : diff.after}',
                                  style: SalesText.t3,
                                ),
                              ],
                            ),
                          ),
                          if (diff != detail.diff.last)
                            const Divider(height: 16),
                        ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '审核通过前客户档案仍按原值正常交易；审核通过后按变更内容回写，已驳回/已撤回不会修改正式档案。',
                    style: SalesText.t4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 76, child: Text(label, style: SalesText.t4)),
        Expanded(child: Text(value, style: SalesText.t2)),
      ],
    ),
  );

  static String _statusText(String status) => switch (status) {
    'PENDING' => '待审核',
    'APPROVED' => '已通过',
    'REJECTED' => '已驳回',
    'CANCELLED' => '已撤回',
    _ => status,
  };
}
