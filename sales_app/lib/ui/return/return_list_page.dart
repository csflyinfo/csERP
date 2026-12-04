import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/customer.dart';
import '../../models/return.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/return_service.dart';
import '../../state/return_session.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';

/// 客户 360 传入的退货入口信息（extra 只带客户，数据全部走真实接口）。
class ReturnEntryCustomer {
  final String customerCode;
  final String customerName;
  final String? customerLevel;

  const ReturnEntryCustomer({
    required this.customerCode,
    required this.customerName,
    this.customerLevel,
  });
}

/// 退货（原型 22 选择来源发货单 + 22b/22c 按品退货入口）。
///
/// 屏 22 不是申请列表：顶部「进度」进真实退货进度页；「按单退货」
/// 展示可退发货单（真实分页/刷新/空错重试，canReturn=false 的
/// 不可退单显示清晰禁用原因）；「按品退货」进入独立退货会话选品。
class ReturnListPage extends StatefulWidget {
  final ReturnService? service;
  final ReturnEntryCustomer? entry;

  const ReturnListPage({super.key, this.service, this.entry});

  @override
  State<ReturnListPage> createState() => _ReturnListPageState();
}

class _ReturnListPageState extends State<ReturnListPage> {
  late final ReturnService _service = widget.service ?? ReturnService.instance;

  CustomerListItem? _customer;
  String _mode = 'BILL'; // BILL 按单 / GOODS 按品

  // 可退发货单分页
  final _scrollCtrl = ScrollController();
  List<ReturnOutboundListItem> _outbounds = const [];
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
    final entry = widget.entry;
    if (entry != null) {
      _customer = CustomerListItem(
        customerId: entry.customerCode,
        customerCode: entry.customerCode,
        customerName: entry.customerName,
        customerLevel: entry.customerLevel,
        todayOrdered: false,
        hasLocation: false,
      );
      _loadFirst();
    }
  }

  @override
  void dispose() {
    _scrollCtrl
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  bool get _hasMore => _outbounds.length < _total;

  void _onScroll() {
    if (!_scrollCtrl.hasClients ||
        _scrollCtrl.position.pixels <
            _scrollCtrl.position.maxScrollExtent - 220) {
      return;
    }
    _loadMore();
  }

  Future<void> _loadFirst() async {
    final customer = _customer;
    if (customer == null) return;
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
    final code = _customer?.customerCode;
    if (code == null) return;
    try {
      final result = await _service.outboundPage(
        pageNo: pageNo,
        pageSize: 20,
        customerCode: code,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _outbounds = append
            ? (List<ReturnOutboundListItem>.of(_outbounds)
                ..addAll(result.records))
            : result.records;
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

  // ---------- 交互 ----------

  Future<void> _pickCustomer() async {
    final picked = await context.push<CustomerListItem>('/return/customer');
    if (picked == null || !mounted) return;
    setState(() => _customer = picked);
    if (_mode == 'GOODS') {
      _enterByGoods(picked);
    } else {
      await _loadFirst();
    }
  }

  /// 按品退货：无客户先选；有客户启动独立退货会话（新幂等键）再进选品。
  void _enterByGoods(CustomerListItem customer) {
    ReturnSession.instance.start(
      customerCode: customer.customerCode,
      customerName: customer.customerName,
      customerLevel: customer.customerLevel,
      warehouse: AuthService.instance.warehouseName,
    );
    context.push('/return/goods');
  }

  void _onModeChanged(String mode) {
    if (_mode == mode) return;
    setState(() => _mode = mode);
    if (mode == 'GOODS') {
      final customer = _customer;
      if (customer != null) {
        _enterByGoods(customer);
      } else {
        _pickCustomer();
      }
    }
  }

  void _openOutbound(ReturnOutboundListItem row) {
    if (!row.canReturn) return;
    context.push('/return/by-order/${Uri.encodeComponent(row.outboundNo)}');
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
              title: '退货',
              onBack: () => context.pop(),
              trailing: TextButton(
                key: const Key('return-progress-entry'),
                onPressed: () => context.push('/return/records'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: SalesColors.brand,
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('进度', maxLines: 1),
              ),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    return Column(
      children: [
        _buildSegmented(),
        Expanded(child: _buildModeBody()),
      ],
    );
  }

  Widget _buildSegmented() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Container(
        height: 38,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: SalesColors.brandSoft,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(children: [_seg('BILL', '按单退货'), _seg('GOODS', '按品退货')]),
      ),
    );
  }

  Widget _seg(String value, String label) {
    final selected = _mode == value;
    return Expanded(
      child: InkWell(
        key: Key('return-mode-$value'),
        onTap: () => _onModeChanged(value),
        borderRadius: BorderRadius.circular(9),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? SalesColors.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? SalesColors.brand : SalesColors.ink2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModeBody() {
    if (_mode == 'GOODS') {
      return const SizedBox.shrink(); // 会话启动后即跳选品页
    }
    return _buildBillBody();
  }

  // ---------- 按单退货 ----------

  Widget _buildBillBody() {
    return RefreshIndicator(
      onRefresh: _loadFirst,
      color: SalesColors.brand,
      child: ListView(
        key: const Key('return-outbound-scroll'),
        controller: _scrollCtrl,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 26),
        children: [
          _buildCustomerCard(),
          if (_customer == null)
            const AppCard.p12(
              margin: EdgeInsets.only(top: 10),
              child: AppEmptyView(
                '请先选择客户\n再查看该客户的可退发货单',
                icon: Icons.person_search_outlined,
              ),
            )
          else
            _buildOutboundList(),
        ],
      ),
    );
  }

  Widget _buildCustomerCard() {
    final customer = _customer;
    if (customer == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        child: AppCard(
          key: const Key('return-customer-empty'),
          onTap: _pickCustomer,
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: SalesColors.brandSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.person_search_outlined,
                  size: 19,
                  color: SalesColors.brand,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  '选择退货客户',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: SalesColors.ink,
                  ),
                ),
              ),
              const Icon(
                Icons.chevron_right,
                size: 18,
                color: SalesColors.chevron,
              ),
            ],
          ),
        ),
      );
    }
    return AppCard.p12(
      key: const Key('return-customer-card'),
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: SalesColors.brandSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: Text(
                customer.customerName.isEmpty
                    ? '客'
                    : customer.customerName.characters.first,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: SalesColors.brand,
                ),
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
                    Flexible(
                      child: Text(
                        customer.customerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SalesText.t2,
                      ),
                    ),
                    if (customer.customerLevel != null) ...[
                      const SizedBox(width: 6),
                      AppBadge(customer.customerLevel!, kind: BadgeKind.violet),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(customer.customerCode, style: SalesText.t4),
              ],
            ),
          ),
          TextButton(
            key: const Key('return-customer-switch'),
            onPressed: _pickCustomer,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: SalesColors.brand,
            ),
            child: const Text('切换'),
          ),
        ],
      ),
    );
  }

  Widget _buildOutboundList() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFF2F7FF),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFDCE8FD)),
            ),
            child: const Text(
              '从发货单发起退货，系统按「已出库 − 已退」自动计算可退数量，超退会被拦下。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: Color(0xFF2C5DA8),
              ),
            ),
          ),
        ),
        if (_loading && _outbounds.isEmpty)
          const SizedBox(height: 160, child: AppLoadingView(message: '加载发货单…'))
        else if (_error != null && _outbounds.isEmpty)
          SizedBox(
            height: 220,
            child: AppErrorView(message: _error!, onRetry: _loadFirst),
          )
        else if (_outbounds.isEmpty)
          const AppCard.p12(
            child: AppEmptyView('没有可退发货单', icon: Icons.inbox_outlined),
          )
        else ...[
          _buildSection('可退发货单', _outbounds.where((r) => r.canReturn)),
          _buildSection('不可退', _outbounds.where((r) => !r.canReturn)),
          _buildFooter(),
        ],
      ],
    );
  }

  Widget _buildSection(String title, Iterable<ReturnOutboundListItem> rows) {
    final list = rows.toList(growable: false);
    if (list.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppSectionTitle(title),
        AppCard.p12(
          margin: const EdgeInsets.only(top: 2),
          child: Column(
            children: [
              for (var i = 0; i < list.length; i++)
                _outboundRow(list[i], showDivider: i < list.length - 1),
            ],
          ),
        ),
      ],
    );
  }

  Widget _outboundRow(ReturnOutboundListItem row, {required bool showDivider}) {
    final enabled = row.canReturn;
    return Opacity(
      opacity: enabled ? 1 : 0.55,
      child: InkWell(
        key: Key('return-outbound-${row.outboundNo}'),
        onTap: enabled ? () => _openOutbound(row) : null,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            border: showDivider
                ? const Border(bottom: BorderSide(color: SalesColors.line2))
                : null,
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: enabled
                      ? SalesColors.brandSoft
                      : const Color(0xFFF3F5F9),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.inventory_2_outlined,
                  size: 19,
                  color: SalesColors.ink2,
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
                            row.outboundNo,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SalesText.t2.copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        AppBadge(
                          row.badgeText,
                          kind: row.canReturn
                              ? BadgeKind.green
                              : BadgeKind.gray,
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      _subtitle(row),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t4,
                    ),
                  ],
                ),
              ),
              if (enabled)
                const Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: SalesColors.chevron,
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _subtitle(ReturnOutboundListItem row) {
    final parts = <String>[
      if (row.billDate.isNotEmpty)
        row.billDate.length >= 10
            ? '${row.billDate.substring(5, 10)} 出库'
            : '${row.billDate} 出库',
      if (row.totalAmount != null) '¥${formatMoneyCompact(row.totalAmount!)}',
      if (row.warehouse.isNotEmpty) row.warehouse,
      if (row.goodsSummary.isNotEmpty) row.goodsSummary,
      if (!row.canReturn && row.disabledReason.isNotEmpty) row.disabledReason,
    ];
    return parts.join(' · ');
  }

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
        child: Center(child: Text('已加载全部 $_total 张发货单', style: SalesText.t4)),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: TextButton.icon(
          key: const Key('return-outbound-load-more'),
          onPressed: _loadMore,
          icon: const Icon(Icons.expand_more, size: 17),
          label: Text('加载更多（$_total 张中的 ${_outbounds.length} 张）'),
        ),
      ),
    );
  }
}
