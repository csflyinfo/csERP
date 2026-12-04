import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/customer.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/customer_service.dart';
import '../../services/native_device_service.dart';
import '../../state/order_session.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';
import 'customer_filter_sheet.dart';
import 'customer_map_view.dart';

/// 客户 Tab（原型 05 客户列表）。
///
/// 列表、搜索、最近下单排序、今日下单筛选和分页均使用真实接口。
/// 拜访筛选、地图和高级档案筛选随对应模块接入，不填原型静态客户。
class CustomersPage extends StatefulWidget {
  final CustomerService? service;
  final NativeDeviceService? deviceService;

  const CustomersPage({super.key, this.service, this.deviceService});

  @override
  State<CustomersPage> createState() => _CustomersPageState();
}

class _CustomersPageState extends State<CustomersPage> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  late final CustomerService _service =
      widget.service ?? CustomerService.instance;
  late final NativeDeviceService _devices =
      widget.deviceService ?? NativeDeviceService.instance;

  Timer? _searchDebounce;
  List<CustomerListItem> _customers = const [];
  CustomerListSummary _summary = const CustomerListSummary();
  String _sort = 'LAST';
  DeviceLocation? _distanceOrigin;
  bool _locating = false;
  String _quick = 'ALL';
  CustomerFilterSelection _advanced = const CustomerFilterSelection();
  bool _openingFilter = false;
  bool _mapMode = false;
  int _mapRevision = 0;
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
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _scrollCtrl
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  bool get _hasMore => _customers.length < _total;

  void _onScroll() {
    if (!_scrollCtrl.hasClients ||
        _scrollCtrl.position.pixels <
            _scrollCtrl.position.maxScrollExtent - 220) {
      return;
    }
    _loadMore();
  }

  Map<String, dynamic> get _filters => _filtersFor(_advanced);

  Map<String, dynamic> _filtersFor(CustomerFilterSelection advanced) => {
    'quick': _quick,
    'sort': _sort,
    if (_sort == 'DIST' && _distanceOrigin != null) ...{
      'latitude': _distanceOrigin!.latitude,
      'longitude': _distanceOrigin!.longitude,
    },
    if (_searchCtrl.text.trim().isNotEmpty) 'keyword': _searchCtrl.text.trim(),
    ...advanced.toJson(),
  };

  Future<void> _refreshCurrent() async {
    if (_mapMode) {
      setState(() => _mapRevision++);
      return;
    }
    await _loadFirst();
  }

  void _setMapMode(bool enabled) {
    if (_mapMode == enabled) return;
    setState(() {
      _mapMode = enabled;
      if (enabled) _mapRevision++;
    });
    if (!enabled) _loadFirst();
  }

  Future<CustomerPageData> _loadMapCustomers() async {
    final filters = Map<String, dynamic>.unmodifiable(_filters);
    final records = <CustomerListItem>[];
    CustomerPageData? first;
    var pageNo = 1;
    var total = 0;
    while (true) {
      final page = await _service.page(
        pageNo: pageNo,
        pageSize: 200,
        filters: filters,
      );
      first ??= page;
      total = page.total;
      records.addAll(page.records);
      // 空页说明数据在分页期间发生变化，不能用死循环追赶 total。
      if (page.records.isEmpty || records.length >= total) break;
      pageNo++;
    }
    return CustomerPageData(
      records: List<CustomerListItem>.unmodifiable(records),
      pageNo: 1,
      pageSize: 200,
      total: total,
      summary: first.summary,
    );
  }

  void _openOrder(CustomerListItem customer) {
    OrderSession.instance.start(
      customerCode: customer.customerCode,
      customerName: customer.customerName,
      customerLevel: customer.customerLevel,
      warehouse: AuthService.instance.warehouseName,
    );
    context.push('/order/goods');
  }

  Future<void> _navigate(CustomerListItem customer) async {
    final latitude = customer.latitude;
    final longitude = customer.longitude;
    if (!customer.hasLocation || latitude == null || longitude == null) {
      toast(context, '该客户尚未维护有效经纬度，无法导航');
      return;
    }
    try {
      final opened = await _devices.openMapNavigation(
        latitude: latitude,
        longitude: longitude,
        label: customer.customerName,
      );
      if (!opened && mounted) toast(context, '系统地图未能打开，请检查地图应用');
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e));
    }
  }

  Future<void> _addTodayVisit(CustomerListItem customer) async {
    try {
      final result = await _service.quickAddVisit(customer.customerCode);
      if (!mounted) return;
      toast(context, result['existed'] == true ? '该客户已在今日拜访计划中' : '已加入今日拜访计划');
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e));
    }
  }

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
        filters: Map<String, dynamic>.unmodifiable(_filters),
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _customers = append
            ? (List<CustomerListItem>.of(_customers)..addAll(result.records))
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

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), _refreshCurrent);
  }

  void _selectQuick(String quick) {
    if (_quick == quick) return;
    setState(() => _quick = quick);
    _refreshCurrent();
  }

  Future<void> _selectSort(String sort) async {
    if (_sort == sort || _locating) return;
    if (sort == 'LAST') {
      setState(() {
        _sort = sort;
        _distanceOrigin = null;
      });
      await _refreshCurrent();
      return;
    }

    // 只有用户主动选择距离排序才单次定位；失败时保留原排序和原列表。
    setState(() => _locating = true);
    try {
      final location = await _devices.getCurrentLocation();
      if (location.timestamp == null) {
        throw const LocationFailedException('invalid_fix', '定位结果缺少采集时间，请重新定位');
      }
      if (!mounted) return;
      setState(() {
        _distanceOrigin = location;
        _sort = 'DIST';
      });
      await _refreshCurrent();
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _openFilter() async {
    if (_openingFilter) return;
    setState(() => _openingFilter = true);
    try {
      final options = await _service.filterOptions();
      if (!mounted) return;
      final selected = await showCustomerFilterSheet(
        context,
        options: options,
        initial: _advanced,
        countPreview: (selection) async {
          final result = await _service.page(
            pageNo: 1,
            pageSize: 1,
            filters: _filtersFor(selection),
          );
          return result.total;
        },
      );
      if (!mounted || selected == null) return;
      setState(() => _advanced = selected);
      await _refreshCurrent();
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _openingFilter = false);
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
              title: '客户',
              trailingWidth: 108,
              trailing: _ModeSwitch(mapMode: _mapMode, onChanged: _setMapMode),
            ),
            Expanded(
              child: _mapMode
                  ? _buildMapMode()
                  : RefreshIndicator(
                      onRefresh: _loadFirst,
                      color: SalesColors.brand,
                      child: ListView(
                        key: const Key('customer-list-scroll'),
                        controller: _scrollCtrl,
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 26),
                        children: [
                          _buildControls(),
                          if (_loading && _customers.isNotEmpty)
                            const Padding(
                              padding: EdgeInsets.only(bottom: 6),
                              child: LinearProgressIndicator(minHeight: 2),
                            ),
                          _buildContent(),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMapMode() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _buildControls(),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: CustomerMapView(
              key: ValueKey('customer-map-page-$_mapRevision'),
              loader: _loadMapCustomers,
              onData: (data) {
                if (!mounted) return;
                setState(() {
                  _summary = data.summary;
                  _total = data.total;
                });
              },
              onDetail: (customer) => context.push(
                '/customer/${customer.customerCode}',
                extra: customer.customerName,
              ),
              onOrder: _openOrder,
              onNavigate: _navigate,
              onAddVisit: _addTodayVisit,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildControls() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        TextField(
          key: const Key('customer-search'),
          controller: _searchCtrl,
          onChanged: _onSearchChanged,
          onSubmitted: (_) => _refreshCurrent(),
          textInputAction: TextInputAction.search,
          style: const TextStyle(fontSize: 15, color: SalesColors.ink),
          decoration: InputDecoration(
            hintText: '搜客户名称 / 编码 / 电话 / 联系人',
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
                    key: const Key('customer-search-clear'),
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
        Padding(
          padding: const EdgeInsets.only(top: 11, bottom: 2),
          child: Row(
            children: [
              _selectChip(
                label: _locating ? '定位中…' : '离我最近',
                icon: Icons.place_outlined,
                selected: _sort == 'DIST',
                onTap: () => _selectSort('DIST'),
              ),
              const SizedBox(width: 8),
              _selectChip(
                label: '最近下单',
                icon: Icons.schedule,
                selected: _sort == 'LAST',
                onTap: () => _selectSort('LAST'),
              ),
              const Spacer(),
              _selectChip(
                label: _openingFilter
                    ? '筛选…'
                    : _advanced.activeCount == 0
                    ? '筛选'
                    : '筛选 ${_advanced.activeCount}',
                icon: Icons.filter_list,
                selected: _advanced.activeCount > 0,
                onTap: _openFilter,
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          key: const Key('customer-quick-filters'),
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              _quickChip('ALL', '全部', _summary.all),
              _quickChip('NV', '未拜访', _summary.notVisitedToday),
              _quickChip('V', '已拜访', _summary.visitedToday),
              _quickChip('NO', '未下单(今日)', _summary.notOrderedToday),
              _quickChip('OD', '已下单(今日)', _summary.orderedToday),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 1, 2, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '共 $_total 家客户 · ${_sort == 'DIST' ? '按距离由近到远' : '按最近下单时间'}',
                  style: SalesText.t4,
                ),
              ),
              if (_summary.unlocated > 0)
                Text(
                  '含未定位 ${_summary.unlocated} 家',
                  style: SalesText.t4.copyWith(color: const Color(0xFFB08020)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildContent() {
    if (_loading && _customers.isEmpty) {
      return const SizedBox(height: 230, child: AppLoadingView());
    }
    if (_error != null && _customers.isEmpty) {
      return SizedBox(
        height: 250,
        child: AppErrorView(message: _error!, onRetry: _loadFirst),
      );
    }
    if (_customers.isEmpty) {
      return const AppEmptyView(
        '没有符合条件的客户\n试试放宽筛选条件',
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
                _CustomerRow(
                  customer: _customers[i],
                  index: i,
                  showDivider: i < _customers.length - 1,
                  onAddVisit: _addTodayVisit,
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
          key: const Key('customer-load-more'),
          onPressed: _loadMore,
          icon: const Icon(Icons.expand_more, size: 17),
          label: Text('加载更多（$_total 家中的 ${_customers.length} 家）'),
        ),
      ),
    );
  }

  Widget _selectChip({
    required String label,
    required IconData icon,
    bool selected = false,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? SalesColors.brandSoft : SalesColors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          height: 31,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? SalesColors.brand : SalesColors.line,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 13,
                color: selected ? SalesColors.brand : SalesColors.ink2,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? SalesColors.brand : SalesColors.ink2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _quickChip(
    String value,
    String label,
    int? count, {
    bool disabled = false,
  }) {
    final selected = _quick == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Opacity(
        opacity: disabled ? 0.5 : 1,
        child: InkWell(
          key: Key('customer-quick-$value'),
          onTap: () => _selectQuick(value),
          borderRadius: BorderRadius.circular(15),
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 13),
            decoration: BoxDecoration(
              color: selected ? SalesColors.brandSoft : SalesColors.surface,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(
                color: selected ? SalesColors.brand : SalesColors.line,
              ),
            ),
            child: Row(
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? SalesColors.brand : SalesColors.ink2,
                  ),
                ),
                if (count != null) ...[
                  const SizedBox(width: 4),
                  Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: selected ? SalesColors.brand : SalesColors.ink3,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ModeSwitch extends StatelessWidget {
  final bool mapMode;
  final ValueChanged<bool> onChanged;

  const _ModeSwitch({required this.mapMode, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 30,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF1F5),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Row(
        children: [
          _mode('列表', !mapMode, false, const Key('customer-list-mode')),
          _mode('地图', mapMode, true, const Key('customer-map-mode')),
        ],
      ),
    );
  }

  Widget _mode(String label, bool selected, bool target, Key key) {
    return Expanded(
      child: InkWell(
        key: key,
        onTap: () => onChanged(target),
        borderRadius: BorderRadius.circular(8),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? SalesColors.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? SalesColors.brand : SalesColors.ink2,
            ),
          ),
        ),
      ),
    );
  }
}

class _CustomerRow extends StatelessWidget {
  final CustomerListItem customer;
  final int index;
  final bool showDivider;
  final ValueChanged<CustomerListItem> onAddVisit;

  const _CustomerRow({
    required this.customer,
    required this.index,
    required this.showDivider,
    required this.onAddVisit,
  });

  @override
  Widget build(BuildContext context) {
    final palette = [
      (SalesColors.brandSoft, SalesColors.brand),
      (SalesColors.amberSoft, SalesColors.amber),
      (SalesColors.greenSoft, SalesColors.green),
      (SalesColors.violetSoft, SalesColors.violet),
      (SalesColors.badgeGrayBg, SalesColors.badgeGrayFg),
    ];
    final (avatarBg, avatarFg) = palette[index % palette.length];
    return InkWell(
      key: Key('customer-row-${customer.customerCode}'),
      // 点击进入客户 360（真实详情接口 /sales/app/customer/detail），
      // 客户名经 extra 透传做导航栏即时标题。
      onTap: () => context.push(
        '/customer/${customer.customerCode}',
        extra: customer.customerName,
      ),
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
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: avatarBg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _avatar(customer.customerName),
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: avatarFg,
                ),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          customer.customerName,
                          style: const TextStyle(
                            fontSize: 14.5,
                            height: 1.32,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.1,
                            color: SalesColors.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _arBadge(),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 5,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (customer.customerLevel != null)
                        _smallTag(
                          customer.customerLevel!,
                          const Color(0xFFEEF2FF),
                          const Color(0xFF4A5BD6),
                        ),
                      if (customer.channelType != null)
                        _smallTag(
                          customer.channelType!,
                          const Color(0xFFF2F6FF),
                          const Color(0xFF5A6B8C),
                        ),
                      if (customer.contactName != null)
                        Text(
                          customer.contactName!,
                          style: SalesText.t4.copyWith(
                            fontSize: 12,
                            color: SalesColors.ink2,
                          ),
                        ),
                      if (customer.mobile != null) ...[
                        const Text(
                          '|',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFFD3D9E2),
                          ),
                        ),
                        Text(
                          _phone(customer.mobile!),
                          style: SalesText.t4.copyWith(
                            fontSize: 12,
                            color: SalesColors.ink2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 5,
                    runSpacing: 3,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('最近下单 ${_lastOrderText()}', style: SalesText.t4),
                      _separator(),
                      Text('本月', style: SalesText.t4),
                      _monthAmount(),
                      _separator(),
                      Text(
                        '业务员 ${customer.salesman ?? '—'}',
                        style: SalesText.t4,
                      ),
                      _separator(),
                      _locationText(),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              key: Key('customer-add-visit-${customer.customerCode}'),
              tooltip: '加入今日拜访',
              onPressed: () => onAddVisit(customer),
              icon: const Icon(
                Icons.event_available_outlined,
                size: 19,
                color: SalesColors.brand,
              ),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }

  Widget _arBadge() {
    final balance = customer.arBalance;
    if (balance == null) return const AppBadge.gray('应收 —');
    if (balance <= 0) return const AppBadge.green('无欠款');
    final overdue = (customer.overdueAmount ?? 0) > 0;
    final text = '${overdue ? '逾期' : '欠款'} ${_money(balance, symbol: true)}';
    return overdue ? AppBadge.red(text) : AppBadge.gray(text);
  }

  Widget _smallTag(String text, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }

  Widget _separator() => const Text(
    '|',
    style: TextStyle(fontSize: 11.5, color: Color(0xFFD3D9E2)),
  );

  String _lastOrderText() {
    final value = customer.lastOrderDate;
    if (value == null) return '从未下单';
    return value.length >= 10 ? value.substring(5, 10) : value;
  }

  Widget _monthAmount() {
    final amount = customer.monthOrderAmount;
    if (amount == null) return Text('—', style: SalesText.t4);
    if (amount <= 0) {
      return Text(
        '未下单',
        style: SalesText.t4.copyWith(
          color: SalesColors.red,
          fontWeight: FontWeight.w600,
        ),
      );
    }
    return Text(
      _money(amount, symbol: true),
      style: SalesText.t4.copyWith(
        color: SalesColors.ink2,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }

  Widget _locationText() {
    if (!customer.hasLocation) {
      return _smallTag(
        '门店未定位',
        const Color(0xFFF1F3F7),
        const Color(0xFF8A929E),
      );
    }
    final distance = customer.distanceKm;
    return Text(
      distance == null ? '已定位' : '${distance.toStringAsFixed(1)}km',
      style: SalesText.t4,
    );
  }

  static String _avatar(String name) {
    if (name.isEmpty) return '客户';
    return String.fromCharCodes(name.runes.take(2));
  }

  static String _phone(String value) {
    if (value.length != 11) return value;
    return '${value.substring(0, 3)} ${value.substring(3, 7)} '
        '${value.substring(7)}';
  }

  static String _money(num value, {bool symbol = false}) {
    final fixed = value.toStringAsFixed(2);
    final parts = fixed.split('.');
    final digits = parts[0];
    final buffer = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
      buffer.write(digits[i]);
    }
    return '${symbol ? '¥' : ''}$buffer.${parts[1]}';
  }
}
