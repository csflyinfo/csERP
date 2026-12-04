import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/customer.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/customer_service.dart';
import '../../services/order_draft_store.dart';
import '../../state/order_session.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/barcode_scan_sheet.dart';

/// 开单 Tab（原型 09 开单选客户）。
///
/// 选客户（搜索/最近开单/全部客户分页）走真实接口
/// /sales/app/customer/page；点击客户即启动开单会话
/// （生成幂等键 clientRequestId 并持久化草稿）进入选品页。
/// 顶部扫码接 USB/蓝牙 HID 或手工客户编码，真实查询后再由用户确认开单。
class OrderPage extends StatefulWidget {
  final CustomerService? service;

  const OrderPage({super.key, this.service});

  @override
  State<OrderPage> createState() => _OrderPageState();
}

class _OrderPageState extends State<OrderPage> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  late final CustomerService _service =
      widget.service ?? CustomerService.instance;

  Timer? _searchDebounce;
  List<CustomerListItem> _recent = const [];
  List<CustomerListItem> _customers = const [];
  int _pageNo = 0;
  int _total = 0;
  int _generation = 0;
  bool _loading = false;
  bool _loadingMore = false;
  bool _loadingRecent = false;
  String? _error;
  String? _recentError;
  String? _loadMoreError;

  bool _sessionWasActive = false;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    OrderSession.instance.addListener(_onSessionChange);
    _loadFirst();
    if (_searchCtrl.text.trim().isEmpty) _loadRecent();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _scrollCtrl
      ..removeListener(_onScroll)
      ..dispose();
    OrderSession.instance.removeListener(_onSessionChange);
    super.dispose();
  }

  bool get _hasMore => _customers.length < _total;

  bool get _searching => _searchCtrl.text.trim().isNotEmpty;

  void _onScroll() {
    if (!_scrollCtrl.hasClients ||
        _scrollCtrl.position.pixels <
            _scrollCtrl.position.maxScrollExtent - 220) {
      return;
    }
    _loadMore();
  }

  /// 开单完成（会话被清空）后回到本页：刷新最近开单。
  void _onSessionChange() {
    if (OrderSession.instance.active) {
      _sessionWasActive = true;
    } else if (_sessionWasActive) {
      _sessionWasActive = false;
      if (mounted) _loadRecent();
    }
  }

  Map<String, dynamic> get _filters => {
    'sort': 'LAST',
    if (_searching) 'keyword': _searchCtrl.text.trim(),
  };

  Future<void> _loadFirst() async {
    final generation = ++_generation;
    _searchDebounce?.cancel();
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
        _customers = append
            ? (List<CustomerListItem>.of(_customers)..addAll(result.records))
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

  Future<void> _loadRecent() async {
    setState(() {
      _loadingRecent = true;
      _recentError = null;
    });
    try {
      final result = await _service.page(
        pageNo: 1,
        pageSize: 5,
        filters: const {'sort': 'LAST'},
      );
      if (!mounted) return;
      setState(() => _recent = result.records);
    } catch (e) {
      if (!mounted) return;
      setState(() => _recentError = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _loadingRecent = false);
    }
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      _loadFirst();
      if (value.trim().isEmpty) _loadRecent();
    });
  }

  /// 启动开单会话：生成幂等键 + 写草稿，然后进入选品页。
  void _startOrder(CustomerListItem c) {
    OrderSession.instance.start(
      customerCode: c.customerCode,
      customerName: c.customerName,
      customerLevel: c.customerLevel,
      warehouse: AuthService.instance.warehouseName,
    );
    context.push('/order/goods');
  }

  /// 草稿继续：会话已在则直接进选品；否则先按草稿恢复幂等键。
  void _resumeDraft() {
    final draft = OrderDraftStore.instance.current;
    if (draft == null) return;
    if (!OrderSession.instance.active) {
      OrderSession.instance.resumeFromDraft(draft);
    }
    context.push('/order/goods');
  }

  Future<void> _scanCustomer() async {
    final code = await BarcodeScanSheet.show(
      context,
      title: '扫描客户码',
      hintText: '扫描或输入客户编码后回车',
    );
    if (code == null || !mounted) return;
    _searchDebounce?.cancel();
    _searchCtrl.text = code;
    setState(() {});
    await _loadFirst();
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
              title: '开单 · 选客户',
              trailingWidth: 44,
              trailing: IconButton(
                key: const Key('order-scan'),
                tooltip: '扫码枪或手工输入客户码',
                onPressed: _scanCustomer,
                icon: const Icon(
                  Icons.qr_code_scanner,
                  size: 19,
                  color: SalesColors.ink2,
                ),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async {
                  await Future.wait([_loadFirst(), _loadRecent()]);
                },
                color: SalesColors.brand,
                child: ListView(
                  key: const Key('order-customer-scroll'),
                  controller: _scrollCtrl,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 26),
                  children: [
                    _buildDraftBanner(),
                    _buildWarehouseCard(),
                    _buildSearch(),
                    if (_loading && _customers.isNotEmpty)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 6),
                        child: LinearProgressIndicator(minHeight: 2),
                      ),
                    if (!_searching) ..._buildRecentSection(),
                    _buildAllCustomersSection(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- 顶部卡片 ----------

  Widget _buildDraftBanner() {
    // 草稿存在 = 有未提交的幂等键：必须提示，防止用户另开一单
    // 换掉 clientRequestId 造成重复下单。
    final draft = OrderDraftStore.instance.current;
    if (draft == null || draft.clientRequestId.isEmpty) {
      return const SizedBox.shrink();
    }
    final session = OrderSession.instance;
    final name =
        (session.active ? session.customerName : draft.customerName) ?? '';
    return ListenableBuilder(
      listenable: OrderSession.instance,
      builder: (context, _) {
        return Container(
          key: const Key('order-draft-banner'),
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: SalesColors.amberSoft,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFFF3D9AE)),
          ),
          child: Row(
            children: [
              const Icon(Icons.edit_note, size: 17, color: SalesColors.amber),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '有未提交的开单草稿${name.isEmpty ? '' : ' · $name'}，请先继续或放弃',
                  style: SalesText.t3.copyWith(
                    color: const Color(0xFF8A5D0C),
                    fontSize: 12,
                  ),
                ),
              ),
              TextButton(
                key: const Key('order-draft-resume'),
                onPressed: _resumeDraft,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: SalesColors.brand,
                ),
                child: const Text('继续开单'),
              ),
              TextButton(
                key: const Key('order-draft-discard'),
                onPressed: () {
                  // 主动放弃：清会话与草稿（幂等键随之废弃，未提交不会双单）。
                  OrderSession.instance.complete();
                  setState(() {});
                },
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: SalesColors.ink3,
                ),
                child: const Text('放弃'),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildWarehouseCard() {
    final warehouse = AuthService.instance.warehouseName;
    return AppCard.p12(
      key: const Key('order-warehouse-card'),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: SalesColors.brandSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.warehouse_outlined,
              size: 19,
              color: SalesColors.brand,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  warehouse.isEmpty ? '当前仓库' : warehouse,
                  style: SalesText.t2,
                ),
                const SizedBox(height: 3),
                Text('选品与下单锁定该仓库的实时库存，提交即占库', style: SalesText.t4),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearch() {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: TextField(
        key: const Key('order-customer-search'),
        controller: _searchCtrl,
        onChanged: _onSearchChanged,
        onSubmitted: (_) {
          _loadFirst();
          if (_searchCtrl.text.trim().isEmpty) _loadRecent();
        },
        textInputAction: TextInputAction.search,
        style: const TextStyle(fontSize: 15, color: SalesColors.ink),
        decoration: InputDecoration(
          hintText: '搜客户名称 / 编码 / 电话',
          hintStyle: const TextStyle(
            fontSize: 15,
            color: SalesColors.placeholder,
          ),
          prefixIcon: const Icon(
            Icons.search,
            size: 17,
            color: SalesColors.ink3,
          ),
          suffixIcon: _searchCtrl.text.isEmpty
              ? null
              : IconButton(
                  key: const Key('order-customer-search-clear'),
                  onPressed: () {
                    _searchCtrl.clear();
                    _onSearchChanged('');
                  },
                  icon: const Icon(
                    Icons.cancel,
                    size: 17,
                    color: SalesColors.ink3,
                  ),
                ),
        ),
      ),
    );
  }

  // ---------- 最近开单 ----------

  List<Widget> _buildRecentSection() {
    final title = const AppSectionTitle('最近开单');
    if (_loadingRecent && _recent.isEmpty) {
      return [title, const SizedBox(height: 70, child: AppLoadingView())];
    }
    if (_recentError != null && _recent.isEmpty) {
      return [
        title,
        SizedBox(
          height: 150,
          child: AppErrorView(message: _recentError!, onRetry: _loadRecent),
        ),
      ];
    }
    if (_recent.isEmpty) {
      return [
        title,
        const AppCard.p12(
          child: AppEmptyView(
            '还没有下过单的客户\n开第一单后这里会显示',
            icon: Icons.receipt_long_outlined,
          ),
        ),
      ];
    }
    return [
      title,
      AppCard.p12(
        margin: const EdgeInsets.only(top: 2),
        child: Column(
          children: [
            for (var i = 0; i < _recent.length; i++)
              _OrderCustomerRow(
                customer: _recent[i],
                showDivider: i < _recent.length - 1,
                onTap: () => _startOrder(_recent[i]),
              ),
          ],
        ),
      ),
    ];
  }

  // ---------- 全部客户 ----------

  Widget _buildAllCustomersSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppSectionTitle(_searching ? '搜索结果' : '全部客户'),
        _buildContent(),
      ],
    );
  }

  Widget _buildContent() {
    if (_loading && _customers.isEmpty) {
      return const SizedBox(height: 200, child: AppLoadingView());
    }
    if (_error != null && _customers.isEmpty) {
      return SizedBox(
        height: 220,
        child: AppErrorView(message: _error!, onRetry: _loadFirst),
      );
    }
    if (_customers.isEmpty) {
      return const AppEmptyView(
        '没有符合条件的客户\n换个关键词试试',
        icon: Icons.people_outline,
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
          margin: const EdgeInsets.only(top: 2),
          child: Column(
            children: [
              for (var i = 0; i < _customers.length; i++)
                _OrderCustomerRow(
                  customer: _customers[i],
                  showDivider: i < _customers.length - 1,
                  onTap: () => _startOrder(_customers[i]),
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
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            Text(_loadMoreError!, style: SalesText.t4),
            TextButton(onPressed: _loadMore, child: const Text('重试加载下一页')),
          ],
        ),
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
        child: Center(child: Text('已加载全部 $_total 家客户', style: SalesText.t4)),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: TextButton.icon(
          key: const Key('order-customer-load-more'),
          onPressed: _loadMore,
          icon: const Icon(Icons.expand_more, size: 17),
          label: Text('加载更多（$_total 家中的 ${_customers.length} 家）'),
        ),
      ),
    );
  }
}

class _OrderCustomerRow extends StatelessWidget {
  final CustomerListItem customer;
  final bool showDivider;
  final VoidCallback onTap;

  const _OrderCustomerRow({
    required this.customer,
    required this.showDivider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: Key('order-customer-${customer.customerCode}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: BoxDecoration(
          border: showDivider
              ? const Border(bottom: BorderSide(color: SalesColors.line2))
              : null,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          customer.customerName,
                          overflow: TextOverflow.ellipsis,
                          style: SalesText.t2,
                        ),
                      ),
                      if (customer.customerLevel != null) ...[
                        const SizedBox(width: 6),
                        AppBadge(
                          customer.customerLevel!,
                          kind: BadgeKind.violet,
                        ),
                      ],
                      if (customer.todayOrdered) ...[
                        const SizedBox(width: 6),
                        const AppBadge.green('今日已下单'),
                      ],
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(_subtitle(customer), style: SalesText.t4),
                ],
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

  String _subtitle(CustomerListItem c) {
    final parts = <String>[
      if (c.customerCode.isNotEmpty) c.customerCode,
      if (c.territory != null && c.territory!.isNotEmpty) c.territory!,
    ];
    final last = c.lastOrderDate;
    if (last != null && last.isNotEmpty) {
      parts.add('最近下单 $last');
    } else {
      parts.add('暂无订单');
    }
    return parts.join(' · ');
  }
}
