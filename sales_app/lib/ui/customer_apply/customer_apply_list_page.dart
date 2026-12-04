import 'package:flutter/material.dart';
import '../../models/customer_apply.dart';
import '../../services/api_service.dart';
import '../../services/customer_apply_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/date_text.dart';
import '../../utils/server_url.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 拓店申请进度（原型屏 7 进度类）：只展示服务端真实状态。
///
/// 服务端没有拓店申请的撤回端点（仅档案变更支持撤回），本页不提供撤回。
class CustomerApplyListPage extends StatefulWidget {
  final CustomerApplyService? service;
  final void Function(CustomerApplyListItem item)? onOpenDetail;

  const CustomerApplyListPage({super.key, this.service, this.onOpenDetail});

  @override
  State<CustomerApplyListPage> createState() => _CustomerApplyListPageState();
}

class _CustomerApplyListPageState extends State<CustomerApplyListPage> {
  static const _tabs = [
    ('', '全部'),
    ('PENDING', '待审核'),
    ('APPROVED', '已通过'),
    ('REJECTED', '已驳回'),
  ];

  final _scrollCtrl = ScrollController();
  late final CustomerApplyService _service =
      widget.service ?? CustomerApplyService.instance;
  List<CustomerApplyListItem> _records = const [];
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
            ? (List<CustomerApplyListItem>.of(_records)..addAll(result.records))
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

  void _open(CustomerApplyListItem item) {
    if (widget.onOpenDetail != null) {
      widget.onOpenDetail!(item);
    } else {
      _showDetailSheet(item);
    }
  }

  Future<void> _showDetailSheet(CustomerApplyListItem item) async {
    try {
      final detail = await _service.detail(item.applyId);
      if (!mounted) return;
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (sheetContext) => _ApplyDetailSheet(detail: detail),
      );
    } catch (e) {
      if (mounted) toastError(context, ApiService.friendlyError(e));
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
              title: '拓店申请进度',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            SizedBox(
              height: 47,
              child: ListView.separated(
                key: const Key('customer-apply-status-tabs'),
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                itemCount: _tabs.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final tab = _tabs[index];
                  return ChoiceChip(
                    key: Key(
                      'customer-apply-status-${tab.$1.isEmpty ? 'ALL' : tab.$1}',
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
                  key: const Key('customer-apply-scroll'),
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
        child: AppEmptyView('暂无拓店申请', icon: Icons.storefront_outlined),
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
                _ApplyRow(
                  item: _records[i],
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
              key: const Key('customer-apply-load-more'),
              onPressed: _loadMore,
              child: Text('加载更多（$_total 条中的 ${_records.length} 条）'),
            ),
          ),
      ],
    );
  }
}

class _ApplyRow extends StatelessWidget {
  final CustomerApplyListItem item;
  final bool showDivider;
  final VoidCallback onTap;

  const _ApplyRow({
    required this.item,
    required this.showDivider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final rejected = item.status == 'REJECTED';
    final approved = item.status == 'APPROVED';
    final avatar = Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: rejected
            ? SalesColors.redSoft
            : approved
            ? SalesColors.greenSoft
            : SalesColors.amberSoft,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        rejected
            ? '驳'
            : approved
            ? '✓'
            : '待',
        style: TextStyle(
          color: rejected
              ? SalesColors.red
              : approved
              ? SalesColors.green
              : SalesColors.amber,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    final meta = [
      item.applyNo,
      formatOrderSubmittedAt(item.createdAt),
      if (rejected && item.rejectReason.isNotEmpty) '驳回原因：${item.rejectReason}',
      if (approved && item.createdCustomerCode.isNotEmpty)
        '已建档客户：${item.createdCustomerCode}',
    ].join(' · ');
    return InkWell(
      key: Key('customer-apply-row-${item.applyNo}'),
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
            avatar,
            const SizedBox(width: 10),
            Expanded(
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
                      applyStatusBadge(item.status),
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
}

AppBadge applyStatusBadge(String status) => switch (status) {
  'PENDING' => const AppBadge.amber('待审核'),
  'APPROVED' => const AppBadge.green('已通过'),
  'REJECTED' => const AppBadge.red('已驳回'),
  _ => AppBadge.gray(status),
};

class _ApplyDetailSheet extends StatelessWidget {
  final CustomerApplyDetail detail;

  const _ApplyDetailSheet({required this.detail});

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.82,
      maxChildSize: 0.92,
      builder: (context, scrollController) => Column(
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Text('申请详情', style: SalesText.t2),
          ),
          Expanded(
            child: ListView(
              key: const Key('customer-apply-detail-sheet'),
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                AppCard(
                  margin: EdgeInsets.zero,
                  child: Column(
                    children: [
                      _row('申请单号', detail.applyNo),
                      _row('门店名称', detail.customerName),
                      _row('联系人', detail.contactName),
                      _row('联系电话', detail.mobile),
                      _row('经营地址', detail.detailAddress),
                      _row(
                        '渠道类型',
                        detail.channelType.isEmpty ? '—' : detail.channelType,
                      ),
                      _row(
                        '预估等级',
                        detail.estimatedLevel.isEmpty
                            ? '—'
                            : detail.estimatedLevel,
                      ),
                      _row(
                        '门店位置',
                        detail.longitude != null && detail.latitude != null
                            ? '经度 ${detail.longitude!.toStringAsFixed(6)}，'
                                  '纬度 ${detail.latitude!.toStringAsFixed(6)}'
                            : '未记录',
                      ),
                      _row('提交时间', formatOrderSubmittedAt(detail.createdAt)),
                    ],
                  ),
                ),
                if (detail.storePhotoUrl.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('门店照片', style: SalesText.label),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.network(
                            resolveServerUrl(detail.storePhotoUrl),
                            headers: serverImageHeaders(detail.storePhotoUrl),
                            height: 160,
                            width: double.infinity,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Container(
                              height: 120,
                              color: SalesColors.line2,
                              alignment: Alignment.center,
                              child: const Text('图片加载失败', style: SalesText.t4),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                AppCard(
                  child: Column(
                    children: [
                      _row('审核状态', applyStatusBadgeText(detail.status)),
                      if (detail.status == 'APPROVED')
                        _row(
                          '建档客户编码',
                          detail.createdCustomerCode.isEmpty
                              ? '—'
                              : detail.createdCustomerCode,
                        )
                      else if (detail.status == 'REJECTED')
                        _row(
                          '驳回原因',
                          detail.rejectReason.isEmpty
                              ? '—'
                              : detail.rejectReason,
                        )
                      else
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 6),
                          child: Text(
                            '审核中，档案暂未创建；关闭详情后下拉刷新列表，再打开查看最新结果。',
                            style: SalesText.t4,
                          ),
                        ),
                    ],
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

  String applyStatusBadgeText(String status) => switch (status) {
    'PENDING' => '待审核',
    'APPROVED' => '已通过',
    'REJECTED' => '已驳回',
    _ => status,
  };
}

void toastError(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message, textAlign: TextAlign.center, maxLines: 3),
        duration: const Duration(milliseconds: 1900),
        margin: const EdgeInsets.fromLTRB(32, 0, 32, 110),
        backgroundColor: const Color(0xEEDC3B43),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
}
