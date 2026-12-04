import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../models/customer.dart';
import '../../models/goods.dart';
import '../../models/return.dart';
import '../../services/api_service.dart';
import '../../services/return_draft_store.dart';
import '../../services/return_service.dart';
import '../../state/return_session.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';
import '../../widgets/barcode_scan_sheet.dart';
import 'return_list_page.dart';

/// 按品退货选品（原型 37）。
///
/// 客户来自独立 ReturnSession（屏22 按品入口/客户360 直达/草稿恢复），
/// 未带客户时先走真实客户选择，不复用静态数据。独立退货购物车，
/// 不按销售库存限制退货数量；搜索/完整分类树/品牌/库存分段和规格
/// 多单位真实生效；扫码入口复用 HID/手工编码查询，不调用相机。
class ReturnGoodsPage extends StatefulWidget {
  final ReturnService? service;
  final ReturnEntryCustomer? entry;

  const ReturnGoodsPage({super.key, this.service, this.entry});

  @override
  State<ReturnGoodsPage> createState() => _ReturnGoodsPageState();
}

class _ReturnGoodsPageState extends State<ReturnGoodsPage> {
  late final ReturnService _service = widget.service ?? ReturnService.instance;
  final ReturnSession _session = ReturnSession.instance;
  final ReturnDraftStore _draftStore = ReturnDraftStore.instance;

  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  Timer? _searchDebounce;

  List<ReturnGoodsItem> _goods = const [];
  List<String> _categories = const [];
  List<GoodsCategoryNode> _categoryTree = const [];
  List<String> _brands = const [];
  bool _filtersLoading = false;
  String? _filtersError;
  int _pageNo = 0;
  int _total = 0;
  int _generation = 0;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  String? _loadMoreError;

  String _keyword = '';
  String? _categoryName;
  List<String> _categoryFilterNames = const [];
  Set<String> _expandedCategories = <String>{};
  Set<String> _brandSels = <String>{};
  String _treeMode = 'CAT';
  bool? _inStock; // null 全部 / true 有货 / false 无货

  bool _booting = true;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _session.addListener(_onSessionChanged);
    _boot();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _scrollCtrl
      ..removeListener(_onScroll)
      ..dispose();
    _session.removeListener(_onSessionChanged);
    super.dispose();
  }

  Future<void> _boot() async {
    await _draftStore.loadFromDisk();
    if (!mounted) return;
    // 会话未激活但有草稿：恢复（保留幂等键，弱网同键重试不双单）。
    if (!_session.active) {
      final draft = _draftStore.current;
      if (draft != null && draft.customerCode.isNotEmpty) {
        _session.resumeFromDraft(draft);
        if (!mounted) return;
      } else {
        await _pickCustomerIfNeeded();
      }
    }
    if (!mounted) return;
    setState(() => _booting = false);
    if (_session.active) {
      _loadFilters();
      _loadFirst();
    }
  }

  void _onSessionChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _pickCustomerIfNeeded() async {
    final entry = widget.entry;
    final CustomerListItem? picked;
    if (entry != null) {
      picked = CustomerListItem(
        customerId: entry.customerCode,
        customerCode: entry.customerCode,
        customerName: entry.customerName,
        customerLevel: entry.customerLevel,
        todayOrdered: false,
        hasLocation: false,
      );
    } else {
      picked = await context.push<CustomerListItem>('/return/customer');
    }
    if (picked == null) return;
    _session.start(
      customerCode: picked.customerCode,
      customerName: picked.customerName,
      customerLevel: picked.customerLevel,
      warehouse: _session.warehouse,
    );
  }

  Future<void> _chooseCustomer() async {
    await _pickCustomerIfNeeded();
    if (!mounted) return;
    setState(() {
      _categoryName = null;
      _categoryFilterNames = const [];
      _brandSels = <String>{};
    });
    if (_session.active) {
      await _loadFilters();
      await _loadFirst();
    }
  }

  Future<void> _loadFilters() async {
    final code = _session.customerCode;
    if (code == null) return;
    setState(() {
      _filtersLoading = true;
      _filtersError = null;
    });
    try {
      final result = await _service.goodsFilters(code);
      if (!mounted || code != _session.customerCode) return;
      setState(() {
        _categories = result.categories;
        _categoryTree = result.categoryTree;
        _brands = result.brands;
        if (_expandedCategories.isEmpty) {
          for (final node in _categoryTree) {
            if (node.children.isNotEmpty) {
              _expandedCategories = {node.categoryName};
              break;
            }
          }
        }
      });
    } catch (e) {
      if (!mounted || code != _session.customerCode) return;
      setState(() => _filtersError = ApiService.friendlyError(e));
    } finally {
      if (mounted && code == _session.customerCode) {
        setState(() => _filtersLoading = false);
      }
    }
  }

  // ---------- 分页加载 ----------

  bool get _hasMore => _goods.length < _total;

  void _onScroll() {
    if (!_scrollCtrl.hasClients ||
        _scrollCtrl.position.pixels <
            _scrollCtrl.position.maxScrollExtent - 220) {
      return;
    }
    _loadMore();
  }

  Future<void> _loadFirst() async {
    if (!_session.active) return;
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
    if (_loading || _loadingMore || !_hasMore || !_session.active) return;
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
    final code = _session.customerCode;
    if (code == null) return;
    try {
      final result = await _service.goodsPage(
        pageNo: pageNo,
        pageSize: 20,
        customerCode: code,
        keyword: _keyword.isEmpty ? null : _keyword,
        categoryNames: _categoryFilterNames.isEmpty
            ? (_categoryName == null ? null : [_categoryName!])
            : _categoryFilterNames,
        brandNames: _brandSels.toList(growable: false),
        inStock: _inStock,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _goods = append
            ? (List<ReturnGoodsItem>.of(_goods)..addAll(result.records))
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

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      _keyword = value.trim();
      _loadFirst();
    });
  }

  void _setCategory(String? name, {List<String> filterNames = const []}) {
    if (_categoryName == name) return;
    setState(() {
      _categoryName = name;
      _categoryFilterNames = filterNames;
      _treeMode = 'CAT';
    });
    _loadFirst();
  }

  void _selectCategoryNode(GoodsCategoryNode node) {
    final selected = _categoryName == node.categoryName;
    if (selected && node.children.isNotEmpty) {
      setState(() {
        final next = Set<String>.of(_expandedCategories);
        if (!next.remove(node.categoryName)) next.add(node.categoryName);
        _expandedCategories = next;
      });
    }
    _setCategory(
      node.categoryName,
      filterNames: node.children.isEmpty ? const [] : node.descendantNames,
    );
  }

  void _setBrand(String? brand) {
    final next = brand == null ? <String>{} : <String>{brand};
    if (next.length == _brandSels.length && next.containsAll(_brandSels)) {
      return;
    }
    setState(() {
      _brandSels = next;
      _treeMode = 'BRAND';
    });
    _loadFirst();
  }

  Future<void> _scanGoods() async {
    final code = await BarcodeScanSheet.show(
      context,
      title: '扫描退货商品条码',
      hintText: '扫描或输入商品/单位条码后回车',
    );
    if (code == null || !mounted) return;
    _searchDebounce?.cancel();
    _searchCtrl.text = code;
    _keyword = code;
    setState(() {});
    await _loadFirst();
  }

  void _setStock(bool? inStock) {
    if (_inStock == inStock) return;
    setState(() => _inStock = inStock);
    _loadFirst();
  }

  // ---------- 选品 ----------

  void _openUnits(ReturnGoodsItem goods) {
    showModalBottomSheet(
      context: context,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      isScrollControlled: true,
      builder: (ctx) => _UnitSheet(goods: goods),
    );
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: _session.customerName?.isEmpty ?? true
                  ? '按品退货'
                  : '按品退货 · ${_session.customerName!}',
              onBack: () => context.pop(),
              trailing: IconButton(
                key: const Key('return-goods-scan'),
                tooltip: '扫码枪或手工输入退货商品条码',
                onPressed: _scanGoods,
                icon: const Icon(
                  Icons.qr_code_scanner,
                  size: 19,
                  color: SalesColors.ink2,
                ),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_booting) {
      return const AppLoadingView(message: '准备退货会话…');
    }
    if (!_session.active) {
      return AppErrorView(
        message: '请先选择退货客户',
        onRetry: _chooseCustomer,
        retryLabel: '选择客户',
      );
    }
    return Column(
      children: [
        _buildCustomerBar(),
        _buildSearchBar(),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildTree(),
              Expanded(
                child: Column(
                  children: [
                    _buildFilterBar(),
                    Expanded(child: _buildGoodsList()),
                  ],
                ),
              ),
            ],
          ),
        ),
        _buildCartBar(),
      ],
    );
  }

  Widget _buildCustomerBar() {
    final draft = _draftStore.current;
    final resumed =
        draft != null && _session.clientRequestId == draft.clientRequestId;
    return AppCard.p12(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: SalesColors.brandSoft,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Center(
              child: Text(
                (_session.customerName ?? '').isEmpty
                    ? '客'
                    : _session.customerName!.characters.first,
                style: const TextStyle(
                  fontSize: 13,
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
                Text(
                  _session.customerName ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t2,
                ),
                const SizedBox(height: 2),
                Text(_session.customerCode ?? '', style: SalesText.t4),
              ],
            ),
          ),
          if (resumed) ...[
            AppBadge('草稿恢复', kind: BadgeKind.amber),
            const SizedBox(width: 8),
          ],
          TextButton(
            key: const Key('return-goods-switch-customer'),
            onPressed: _chooseCustomer,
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

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: TextField(
        key: const Key('return-goods-search'),
        controller: _searchCtrl,
        onChanged: _onSearchChanged,
        onSubmitted: (_) {
          _keyword = _searchCtrl.text.trim();
          _loadFirst();
        },
        textInputAction: TextInputAction.search,
        style: const TextStyle(fontSize: 15, color: SalesColors.ink),
        decoration: InputDecoration(
          hintText: '搜商品名称 / 编码 / 条码',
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

  Widget _buildTree() {
    return Container(
      width: 96,
      decoration: const BoxDecoration(
        color: SalesColors.surface,
        border: Border(right: BorderSide(color: SalesColors.line)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
            child: Container(
              height: 28,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: SalesColors.line2,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Row(
                children: [
                  _treeSwitch('分类', 'CAT'),
                  _treeSwitch('品牌', 'BRAND'),
                ],
              ),
            ),
          ),
          Expanded(child: _buildTreeList()),
        ],
      ),
    );
  }

  Widget _treeSwitch(String label, String mode) {
    final selected = _treeMode == mode;
    return Expanded(
      child: InkWell(
        key: Key('return-goods-tree-$mode'),
        onTap: selected ? null : () => setState(() => _treeMode = mode),
        borderRadius: BorderRadius.circular(7),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? SalesColors.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? SalesColors.brand : SalesColors.ink2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTreeList() {
    if (_filtersLoading && _categories.isEmpty && _brands.isEmpty) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_filtersError != null && _categories.isEmpty && _brands.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('筛选项加载失败', style: SalesText.t4, textAlign: TextAlign.center),
            TextButton(
              key: const Key('return-goods-filters-retry'),
              onPressed: _loadFilters,
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_treeMode == 'BRAND') {
      return ListView(
        children: [
          _treeNode('全部品牌', null, brand: true),
          for (final brand in _brands) _treeNode(brand, brand, brand: true),
        ],
      );
    }
    final nodes = _categoryTree.isNotEmpty
        ? _categoryTree
        : _categories
              .map((name) => GoodsCategoryNode(categoryName: name))
              .toList(growable: false);
    if (nodes.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text('暂无分类', style: SalesText.t4, textAlign: TextAlign.center),
      );
    }
    return ListView(
      children: [
        _treeNode('全部商品', null, categoryAll: true),
        for (final node in nodes) ...[
          _treeNode(node.categoryName, node.categoryName, node: node),
          if (node.children.isNotEmpty &&
              _expandedCategories.contains(node.categoryName))
            for (final child in node.children)
              _treeNode(
                child.categoryName,
                child.categoryName,
                node: child,
                child: true,
              ),
        ],
      ],
    );
  }

  Widget _treeNode(
    String label,
    String? value, {
    GoodsCategoryNode? node,
    bool child = false,
    bool brand = false,
    bool categoryAll = false,
  }) {
    final selected = brand
        ? (value == null ? _brandSels.isEmpty : _brandSels.contains(value))
        : categoryAll
        ? _categoryName == null
        : _categoryName == value;
    return InkWell(
      key: brand
          ? Key('return-goods-brand-${value ?? '全部'}')
          : Key('return-goods-category-${value ?? 'all'}'),
      onTap: () {
        if (brand) {
          _setBrand(value);
        } else if (node == null) {
          _setCategory(null);
        } else {
          _selectCategoryNode(node);
        }
      },
      child: Container(
        padding: EdgeInsets.fromLTRB(child ? 20 : 10, 9, 8, 9),
        decoration: BoxDecoration(
          color: selected ? SalesColors.brandSoft : Colors.transparent,
          border: Border(
            left: BorderSide(
              width: 2,
              color: selected ? SalesColors.brand : Colors.transparent,
            ),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: child ? 11.5 : 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? SalesColors.brand : SalesColors.ink,
                ),
              ),
            ),
            if (node != null && node.children.isNotEmpty)
              Icon(
                _expandedCategories.contains(node.categoryName)
                    ? Icons.expand_more
                    : Icons.chevron_right,
                key: Key('return-goods-tree-toggle-${node.categoryName}'),
                size: 16,
                color: selected ? SalesColors.brand : SalesColors.ink3,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (final (value, label) in [
                (true, '有库存'),
                (null, '全部'),
                (false, '无库存'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child: InkWell(
                    key: Key(
                      value == null
                          ? 'return-goods-stock-all'
                          : 'return-goods-stock-$value',
                    ),
                    onTap: () => _setStock(value),
                    borderRadius: BorderRadius.circular(7),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: _inStock == value
                            ? SalesColors.surface
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: _inStock == value
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: _inStock == value
                              ? SalesColors.brand
                              : SalesColors.ink2,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            '共 $_total 个商品 · 按最近订单排序',
            key: const Key('return-goods-count'),
            style: SalesText.t4,
          ),
        ],
      ),
    );
  }

  Widget _buildGoodsList() {
    if (_loading && _goods.isEmpty) {
      return const AppLoadingView(message: '加载商品…');
    }
    if (_error != null && _goods.isEmpty) {
      return AppErrorView(message: _error!, onRetry: _loadFirst);
    }
    if (_goods.isEmpty) {
      return const AppEmptyView('没有符合条件的商品', icon: Icons.inventory_outlined);
    }
    return RefreshIndicator(
      onRefresh: _loadFirst,
      color: SalesColors.brand,
      child: ListView(
        key: const Key('return-goods-scroll'),
        controller: _scrollCtrl,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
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
          for (var i = 0; i < _goods.length; i++)
            _goodsRow(_goods[i], i < _goods.length - 1),
          _buildFooter(),
        ],
      ),
    );
  }

  Widget _goodsRow(ReturnGoodsItem goods, bool showDivider) {
    return InkWell(
      key: Key('return-goods-${goods.goodsCode}'),
      onTap: () => _openUnits(goods),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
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
                      Expanded(
                        child: Text(
                          goods.goodsName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SalesText.t2,
                        ),
                      ),
                      if (goods.brand.isNotEmpty)
                        AppBadge(goods.brand, kind: BadgeKind.violet),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    [
                      goods.goodsCode,
                      if (goods.spec.isNotEmpty) goods.spec,
                      if (goods.categoryName.isNotEmpty) goods.categoryName,
                    ].join(' · '),
                    style: SalesText.t4,
                  ),
                  const SizedBox(height: 3),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(goods.stockDisplay, style: SalesText.t4),
                      if (goods.hasSold)
                        AppBadge(
                          '销',
                          key: Key('return-goods-sold-${goods.goodsCode}'),
                        ),
                      if (goods.hasReturned)
                        AppBadge(
                          '退',
                          key: Key('return-goods-returned-${goods.goodsCode}'),
                          kind: BadgeKind.amber,
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final unit in goods.units)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF3F5F9),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '${unit.unitName} '
                            '${unit.price == null ? '—' : '¥${formatMoneyCompact(unit.price!)}'}',
                            style: SalesText.t4,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.add_circle, size: 22, color: SalesColors.brand),
          ],
        ),
      ),
    );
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
        child: Center(child: Text('已加载全部 $_total 个商品', style: SalesText.t4)),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: TextButton.icon(
          key: const Key('return-goods-load-more'),
          onPressed: _loadMore,
          icon: const Icon(Icons.expand_more, size: 17),
          label: Text('加载更多（$_total 个中的 ${_goods.length} 个）'),
        ),
      ),
    );
  }

  Widget _buildCartBar() {
    final amount = _session.totalAmountCents;
    return Container(
      key: const Key('return-goods-cart-bar'),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: const BoxDecoration(
        color: SalesColors.surface,
        border: Border(top: BorderSide(color: SalesColors.line2)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已选 ${_session.lineCount} 项',
                  key: const Key('return-goods-cart-count'),
                  style: SalesText.t4,
                ),
                const SizedBox(height: 2),
                Text(
                  amount == null
                      ? '合计 —'
                      : '合计 ${formatMoneyCentsCompactSymbol(amount)}',
                  key: const Key('return-goods-cart-amount'),
                  style: SalesText.t2,
                ),
              ],
            ),
          ),
          AppButton(
            key: const Key('return-goods-confirm'),
            '去确认',
            block: false,
            onPressed: _session.lineCount > 0
                ? () => context.push('/return/goods/confirm')
                : null,
          ),
        ],
      ),
    );
  }
}

/// 规格多单位选择面板：每个单位独立步进，确认后加入退货购物车。
class _UnitSheet extends StatefulWidget {
  final ReturnGoodsItem goods;

  const _UnitSheet({required this.goods});

  @override
  State<_UnitSheet> createState() => _UnitSheetState();
}

class _UnitSheetState extends State<_UnitSheet> {
  late final Map<int, double> _qty = {
    for (final u in widget.goods.units) u.unitLevel: 0,
  };
  late final Map<int, TextEditingController> _ctrls = {
    for (final u in widget.goods.units) u.unitLevel: TextEditingController(),
  };

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _addUnit(ReturnGoodsUnit unit, double qty) {
    if (qty <= 0) return;
    ReturnSession.instance.add(widget.goods, unit, qty);
  }

  void _setQty(int unitLevel, double qty) {
    setState(() {
      _qty[unitLevel] = qty;
      _ctrls[unitLevel]?.text = qty <= 0 ? '' : _qtyText(qty);
    });
  }

  static String _qtyText(double qty) {
    if (qty == qty.roundToDouble()) return qty.round().toString();
    return qty.toStringAsFixed(2);
  }

  @override
  Widget build(BuildContext context) {
    final goods = widget.goods;
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 14,
        bottom: MediaQuery.of(context).padding.bottom + 12,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            goods.goodsName,
            style: SalesText.t2.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            [
              goods.goodsCode,
              if (goods.spec.isNotEmpty) goods.spec,
            ].join(' · '),
            style: SalesText.t4,
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < goods.units.length; i++)
            _unitRow(goods.units[i], i < goods.units.length - 1),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  '取消',
                  kind: AppButtonKind.line,
                  onPressed: () => Navigator.pop(context),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: AppButton(
                  '加入退货单',
                  onPressed: () {
                    Navigator.pop(context);
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _unitRow(ReturnGoodsUnit unit, bool showDivider) {
    final qty = _qty[unit.unitLevel] ?? 0;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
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
                Text(unit.unitName, style: SalesText.t3),
                const SizedBox(height: 2),
                Text(
                  unit.price == null
                      ? '价格 —'
                      : '价格 ¥${formatMoneyCompact(unit.price!)}',
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
          _unitStepButton(
            key: Key(
              'return-goods-unit-minus-${widget.goods.goodsCode}-${unit.unitLevel}',
            ),
            icon: Icons.remove,
            onTap: qty > 0 ? () => _setQty(unit.unitLevel, qty - 1) : null,
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 56,
            child: TextField(
              key: Key(
                'return-goods-unit-qty-${widget.goods.goodsCode}-${unit.unitLevel}',
              ),
              controller: _ctrls[unit.unitLevel],
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(
                  RegExp(r'^\d{0,4}(\.\d{0,2})?'),
                ),
              ],
              onChanged: (v) {
                final parsed = double.tryParse(v.trim());
                if (parsed != null && parsed.isFinite && parsed >= 0) {
                  setState(() => _qty[unit.unitLevel] = parsed);
                }
              },
              textAlign: TextAlign.center,
              style: SalesText.t2,
              decoration: InputDecoration(
                hintText: '0',
                hintStyle: SalesText.t4,
                contentPadding: EdgeInsets.zero,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: SalesColors.line2),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: SalesColors.line2),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: SalesColors.brand),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          _unitStepButton(
            key: Key(
              'return-goods-unit-plus-${widget.goods.goodsCode}-${unit.unitLevel}',
            ),
            icon: Icons.add,
            onTap: () => _setQty(unit.unitLevel, qty + 1),
          ),
          const SizedBox(width: 10),
          AppButton(
            key: Key(
              'return-goods-add-${widget.goods.goodsCode}-${unit.unitLevel}',
            ),
            '加入',
            height: 36,
            fontSize: 13,
            onPressed: qty > 0
                ? () {
                    _addUnit(unit, qty);
                    _setQty(unit.unitLevel, 0);
                  }
                : null,
          ),
        ],
      ),
    );
  }

  Widget _unitStepButton({
    required Key key,
    required IconData icon,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: onTap == null
              ? const Color(0xFFF1F3F7)
              : SalesColors.brandSoft,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: onTap == null ? SalesColors.line2 : const Color(0xFFDCE8FD),
          ),
        ),
        child: Icon(
          icon,
          size: 17,
          color: onTap == null ? SalesColors.ink3 : SalesColors.brand,
        ),
      ),
    );
  }
}
