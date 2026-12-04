import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/goods.dart';
import '../../services/api_service.dart';
import '../../services/goods_service.dart';
import '../../state/order_session.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/barcode_scan_sheet.dart';
import '../../widgets/quantity_pad_sheet.dart';

/// 选品页（原型 10 选商品/规格/最近价/购物车）。
///
/// 商品搜索/分类/品牌/常购/分页与最近成交价走真实接口；购物车本地
/// 管理（增减/换算/金额预览），提交时统一发送。价格/库存脱敏显示 —，
/// price=null 的单位不可下单。库存 null 不拦截，由服务端提交时裁决。
class OrderGoodsPage extends StatefulWidget {
  final GoodsService? service;

  const OrderGoodsPage({super.key, this.service});

  @override
  State<OrderGoodsPage> createState() => _OrderGoodsPageState();
}

class _OrderGoodsPageState extends State<OrderGoodsPage> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  late final GoodsService _service = widget.service ?? GoodsService.instance;

  final OrderSession _session = OrderSession.instance;

  Timer? _searchDebounce;

  // 筛选状态
  String? _catSel;
  List<String> _catFilterNames = const [];
  Set<String> _expandedCats = <String>{};
  Set<String> _brandSels = <String>{};
  bool _favorite = false;
  String _stockSeg = 'HAS'; // HAS / ALL / NO（服务端分页筛选）
  String _treeMode = 'CAT'; // CAT / BRAND

  // 筛选项
  List<String> _cats = const [];
  List<GoodsCategoryNode> _categoryTree = const [];
  List<String> _brands = const [];
  bool _filtersLoading = false;
  String? _filtersError;

  // 商品列表
  List<GoodsItem> _goods = const [];
  int _pageNo = 0;
  int _total = 0;
  int _generation = 0;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  String? _loadMoreError;

  // 草稿恢复
  bool _resuming = false;
  List<String> _resumeSkipped = const [];

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _loadFilters();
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

  bool get _hasMore => _goods.length < _total;

  void _onScroll() {
    if (!_scrollCtrl.hasClients ||
        _scrollCtrl.position.pixels <
            _scrollCtrl.position.maxScrollExtent - 220) {
      return;
    }
    _loadMore();
  }

  // ---------- 数据加载 ----------

  Future<void> _loadFilters() async {
    final code = _session.customerCode;
    if (code == null) return;
    setState(() {
      _filtersLoading = true;
      _filtersError = null;
    });
    try {
      final result = await _service.filters(code);
      if (!mounted) return;
      setState(() {
        _cats = result.categories;
        _categoryTree = result.categoryTree;
        _brands = result.brands;
        if (_expandedCats.isEmpty) {
          for (final node in _categoryTree) {
            if (node.children.isNotEmpty) {
              _expandedCats = {node.categoryName};
              break;
            }
          }
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _filtersError = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _filtersLoading = false);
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
    final code = _session.customerCode;
    if (code == null) return;
    try {
      final result = await _service.page(
        pageNo: pageNo,
        pageSize: 20,
        customerCode: code,
        keyword: _searchCtrl.text.trim().isEmpty
            ? null
            : _searchCtrl.text.trim(),
        categoryName: _catFilterNames.isEmpty ? _catSel : null,
        categoryNames: _catFilterNames.isEmpty ? null : _catFilterNames,
        brandNames: _brandSels.toList(growable: false),
        favoriteOnly: _favorite,
        inStock: switch (_stockSeg) {
          'HAS' => true,
          'NO' => false,
          _ => null,
        },
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _goods = append
            ? (List<GoodsItem>.of(_goods)..addAll(result.records))
            : result.records;
        _pageNo = result.pageNo;
        _total = result.total;
        _error = null;
        _loadMoreError = null;
      });
      // 首页加载成功后重放草稿购物车（真实商品数据上恢复，不可售则跳过）
      if (pageNo == 1 && !append) await _restoreDraft();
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

  /// 草稿购物车重放：已加载页内直接匹配，未命中的按 goodsCode 单查；
  /// 查不到、无定价或按基本单位合计超库存的跳过（不静默塞进购物车）。
  Future<void> _restoreDraft() async {
    final details = _session.takeResumeDetails();
    if (details.isEmpty || _session.customerCode == null) return;
    setState(() => _resuming = true);
    final skipped = <String>[];
    for (final d in details) {
      GoodsItem? item;
      for (final g in _goods) {
        if (g.goodsCode == d.goodsCode) {
          item = g;
          break;
        }
      }
      if (item == null) {
        try {
          final page = await _service.page(
            pageNo: 1,
            pageSize: 20,
            customerCode: _session.customerCode!,
            keyword: d.goodsCode,
          );
          for (final g in page.records) {
            if (g.goodsCode == d.goodsCode) {
              item = g;
              break;
            }
          }
        } catch (_) {
          // 单查失败：按跳过处理，草稿幂等键仍在，可继续手选
        }
      }
      if (item == null) {
        skipped.add(d.goodsCode);
        continue;
      }
      final unit = item.unitOf(d.unitLevel);
      if (unit == null || !unit.canOrder) {
        skipped.add(d.goodsCode);
        continue;
      }
      final maxQty = _session.maxQtyFor(item, unit);
      if (maxQty != null && d.qty > maxQty) {
        skipped.add(d.goodsCode);
        continue;
      }
      _session.add(item, unit, d.qty);
    }
    if (!mounted) return;
    setState(() {
      _resuming = false;
      _resumeSkipped = skipped;
    });
  }

  // ---------- 筛选交互 ----------

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), _loadFirst);
  }

  void _selectCat(String? value, {List<String> filterNames = const []}) {
    if (_catSel == value && _favorite == false) return;
    setState(() {
      _catSel = value;
      _catFilterNames = filterNames;
      _favorite = false;
      _treeMode = 'CAT';
    });
    _loadFirst();
  }

  void _selectCatNode(GoodsCategoryNode node) {
    final selected = !_favorite && _catSel == node.categoryName;
    if (selected && node.children.isNotEmpty) {
      setState(() {
        final next = Set<String>.of(_expandedCats);
        if (!next.remove(node.categoryName)) next.add(node.categoryName);
        _expandedCats = next;
      });
    }
    _selectCat(
      node.categoryName,
      filterNames: node.children.isEmpty ? const [] : node.descendantNames,
    );
  }

  void _selectBrand(String? value) {
    final next = value == null ? <String>{} : <String>{value};
    if (!_favorite &&
        next.length == _brandSels.length &&
        next.containsAll(_brandSels)) {
      return;
    }
    setState(() {
      _brandSels = next;
      _catSel = null;
      _catFilterNames = const [];
      _favorite = false;
      _treeMode = 'BRAND';
    });
    _loadFirst();
  }

  void _toggleFavorite() {
    setState(() {
      _favorite = !_favorite;
      if (_favorite) {
        _catSel = null;
        _catFilterNames = const [];
        _brandSels = <String>{};
      }
    });
    _loadFirst();
  }

  void _selectStock(String seg) {
    if (_stockSeg == seg) return;
    setState(() => _stockSeg = seg);
    _loadFirst();
  }

  /// 步进：库存脱敏（null）不拦截，服务端提交时裁决。
  void _step(GoodsItem goods, GoodsUnit unit, int delta) {
    final line = _session.lineOf(goods.goodsCode, unit.unitLevel);
    final current = line?.qty ?? 0;
    final next = current + delta;
    if (next < 0) return;
    final maxQty = _session.maxQtyFor(goods, unit);
    if (delta > 0 && maxQty != null && next > maxQty) {
      toast(context, '库存不足，最多 ${formatQty(maxQty)} ${unit.unitName}');
      return;
    }
    if (line == null && next > 0) {
      // 新行用 add 入车（setQty 只改既有行）
      _session.add(goods, unit, next);
    } else {
      _session.setQty(goods.goodsCode, unit.unitLevel, next);
    }
  }

  Future<void> _scanGoods() async {
    final code = await BarcodeScanSheet.show(
      context,
      title: '扫描商品条码',
      hintText: '扫描或输入商品/单位条码后回车',
    );
    if (code == null || !mounted) return;
    _searchDebounce?.cancel();
    _searchCtrl.text = code;
    setState(() {});
    await _loadFirst();
  }

  Future<void> _openQuantityPad(GoodsItem goods, GoodsUnit unit) async {
    final value = await QuantityPadSheet.show(
      context,
      maxValue: _session.maxQtyFor(goods, unit),
      unitName: unit.unitName,
    );
    if (value == null || !mounted) return;
    final line = _session.lineOf(goods.goodsCode, unit.unitLevel);
    if (line == null && value > 0) {
      _session.add(goods, unit, value);
    } else {
      _session.setQty(goods.goodsCode, unit.unitLevel, value);
    }
  }

  // ---------- 弹层 ----------

  void _openRecentPrice(GoodsItem goods) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _RecentPriceSheet(goods: goods, service: _service),
    );
  }

  void _openSpec(GoodsItem goods) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      isScrollControlled: true,
      builder: (_) => _SpecSheet(goods: goods),
    );
  }

  void _openBrandSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _BrandSheet(
        brands: _brands,
        selected: _brandSels,
        onApply: (values) {
          Navigator.pop(context);
          setState(() => _brandSels = values);
          _loadFirst();
        },
      ),
    );
  }

  // ---------- 构建 ----------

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
                  ? '选品'
                  : _session.customerName!,
              onBack: () => context.pop(),
              trailing: IconButton(
                key: const Key('goods-scan'),
                tooltip: '扫码枪或手工输入商品条码',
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
            Expanded(child: _session.active ? _buildBody() : _buildGuard()),
          ],
        ),
      ),
    );
  }

  Widget _buildGuard() {
    return Column(
      children: [
        const SizedBox(height: 110),
        const AppEmptyView(
          '未选择客户\n请先回到开单页选择客户',
          icon: Icons.shopping_cart_outlined,
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: 150,
          child: AppButton(
            '去选客户',
            kind: AppButtonKind.line,
            onPressed: () => context.go('/order'),
          ),
        ),
      ],
    );
  }

  Widget _buildBody() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: TextField(
            key: const Key('goods-search'),
            controller: _searchCtrl,
            onChanged: _onSearchChanged,
            onSubmitted: (_) => _loadFirst(),
            textInputAction: TextInputAction.search,
            style: const TextStyle(fontSize: 15, color: SalesColors.ink),
            decoration: InputDecoration(
              hintText: '搜商品名称 / 编码 / 条码 / 拼音',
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
                      key: const Key('goods-search-clear'),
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
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildTree(),
              Expanded(child: _buildList()),
            ],
          ),
        ),
        _buildCartBar(),
      ],
    );
  }

  // ---------- 左：分类/品牌树 ----------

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
        key: Key('goods-tree-$mode'),
        onTap: () {
          if (selected) return;
          setState(() => _treeMode = mode);
        },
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
    if (_filtersLoading && _cats.isEmpty && _brands.isEmpty) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_filtersError != null && _cats.isEmpty && _brands.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('筛选项加载失败', style: SalesText.t4, textAlign: TextAlign.center),
            TextButton(
              key: const Key('goods-filters-retry'),
              onPressed: _loadFilters,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: SalesColors.brand,
              ),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final items = _treeMode == 'CAT' ? _cats : _brands;
    if (items.isEmpty && _categoryTree.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text('暂无筛选项', style: SalesText.t4, textAlign: TextAlign.center),
      );
    }
    if (_treeMode == 'CAT' && _categoryTree.isNotEmpty) {
      return ListView(
        children: [
          _treeNode('常购', null, favorite: true),
          _treeNode('全部商品', null),
          for (final node in _categoryTree) ...[
            _treeNode(node.categoryName, node.categoryName, node: node),
            if (node.children.isNotEmpty &&
                _expandedCats.contains(node.categoryName))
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
    return ListView.builder(
      itemCount: items.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) return _treeNode('常购', null, favorite: true);
        if (index == 1) return _treeNode('全部商品', null);
        return _treeNode(items[index - 2], items[index - 2]);
      },
    );
  }

  Widget _treeNode(
    String label,
    String? value, {
    bool favorite = false,
    GoodsCategoryNode? node,
    bool child = false,
  }) {
    final selected = favorite
        ? _favorite
        : value == null
        ? !_favorite &&
              (_treeMode == 'CAT' ? _catSel == null : _brandSels.isEmpty)
        : (_treeMode == 'CAT'
              ? _catSel == value
              : _brandSels.length == 1 && _brandSels.contains(value));
    return InkWell(
      key: favorite
          ? const Key('goods-favorite-chip')
          : Key('goods-tree-node-$_treeMode-$label'),
      onTap: () {
        if (favorite) {
          _toggleFavorite();
        } else if (_treeMode == 'CAT') {
          if (node == null) {
            _selectCat(value);
          } else {
            _selectCatNode(node);
          }
        } else {
          _selectBrand(value);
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
                _expandedCats.contains(node.categoryName)
                    ? Icons.expand_more
                    : Icons.chevron_right,
                key: Key('goods-tree-toggle-${node.categoryName}'),
                size: 16,
                color: selected ? SalesColors.brand : SalesColors.ink3,
              ),
          ],
        ),
      ),
    );
  }

  // ---------- 右：筛选 + 商品列表 ----------

  Widget _buildList() {
    final countText =
        '共 $_total 个商品 · 按最近订单排序${_hasMore ? ' · 已加载 ${_goods.length}' : ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: Row(
            children: [
              _filterChip(
                key: const Key('goods-brand-chip'),
                label: _brandSels.isEmpty
                    ? '品牌'
                    : _brandSels.length == 1
                    ? '品牌 · ${_brandSels.single}'
                    : '品牌 · ${_brandSels.length} 项',
                selected: _brandSels.isNotEmpty,
                onTap: _openBrandSheet,
              ),
              const Spacer(),
              _stockSegBtn('HAS', '有库存'),
              const SizedBox(width: 4),
              _stockSegBtn('ALL', '全部'),
              const SizedBox(width: 4),
              _stockSegBtn('NO', '无库存'),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
          child: Text(
            countText,
            style: SalesText.t4,
            key: const Key('goods-count'),
          ),
        ),
        if (_resuming)
          const Padding(
            padding: EdgeInsets.only(bottom: 4),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        if (_resumeSkipped.isNotEmpty) _buildResumeSkippedBanner(),
        if (_loading && _goods.isNotEmpty)
          const Padding(
            padding: EdgeInsets.only(bottom: 6),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        // 监听会话：卡片上的已选数量/规格按钮随购物车实时刷新
        Expanded(
          child: ListenableBuilder(
            listenable: OrderSession.instance,
            builder: (context, _) => _buildGoodsList(),
          ),
        ),
      ],
    );
  }

  Widget _buildResumeSkippedBanner() {
    return Container(
      key: const Key('goods-resume-skipped'),
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: SalesColors.amberSoft,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '草稿部分商品已下架、无定价或超库存，未恢复：${_resumeSkipped.join('、')}',
        style: SalesText.t4.copyWith(color: const Color(0xFF8A5D0C)),
      ),
    );
  }

  Widget _filterChip({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        height: 27,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? SalesColors.brandSoft : SalesColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? SalesColors.brand : SalesColors.line,
          ),
        ),
        child: Center(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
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

  Widget _stockSegBtn(String value, String label) {
    final selected = _stockSeg == value;
    return InkWell(
      key: Key('goods-stock-$value'),
      onTap: () => _selectStock(value),
      borderRadius: BorderRadius.circular(7),
      child: Container(
        height: 27,
        padding: const EdgeInsets.symmetric(horizontal: 7),
        decoration: BoxDecoration(
          color: selected ? SalesColors.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? SalesColors.brand : SalesColors.ink2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGoodsList() {
    if (_loading && _goods.isEmpty) {
      return const Center(child: AppLoadingView(message: '加载商品…'));
    }
    if (_error != null && _goods.isEmpty) {
      return AppErrorView(message: _error!, onRetry: _loadFirst);
    }
    final visible = _visibleGoods();
    if (visible.isEmpty) {
      return const AppEmptyView('没有符合条件的商品', icon: Icons.search_off_outlined);
    }
    return ListView(
      key: const Key('goods-list'),
      controller: _scrollCtrl,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      children: [
        if (_error != null) _inlineErrorBanner(),
        for (var i = 0; i < visible.length; i++) _goodsCard(visible[i]),
        _buildListFooter(),
      ],
    );
  }

  /// 库存筛选在 COUNT/LIMIT 前由服务端执行，当前页不再二次过滤。
  List<GoodsItem> _visibleGoods() => _goods;

  Widget _inlineErrorBanner() {
    return Container(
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
    );
  }

  Widget _buildListFooter() {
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
        padding: EdgeInsets.all(14),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (!_hasMore) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Center(child: Text('已加载全部 $_total 个商品', style: SalesText.t4)),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Center(
        child: TextButton(
          key: const Key('goods-load-more'),
          onPressed: _loadMore,
          child: Text('加载更多（$_total 个中的 ${_goods.length} 个）'),
        ),
      ),
    );
  }

  // ---------- 商品卡 ----------

  Widget _goodsCard(GoodsItem g) {
    final unit = g.mainUnit;
    final line = _session.lineOf(g.goodsCode, unit.unitLevel);
    final qty = line?.qty ?? 0;
    final low =
        unit.price != null &&
        unit.minPrice != null &&
        unit.price! < unit.minPrice!;
    return Container(
      key: Key('goods-card-${g.goodsCode}'),
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: SalesColors.line2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _goodsAvatar(g),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      g.goodsName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t2,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      [
                        g.spec,
                        unit.barcode ?? g.barcode,
                      ].where((s) => s != null && s.isNotEmpty).join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t4,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _stockBadge(unit),
              if (g.hasSold)
                AppBadge('销', key: Key('goods-sold-${g.goodsCode}')),
              if (g.hasReturned)
                AppBadge(
                  '退',
                  key: Key('goods-returned-${g.goodsCode}'),
                  kind: BadgeKind.amber,
                ),
              if (low)
                AppBadge(
                  '低于最低价 ¥${formatMoneyCompact(unit.minPrice!)}',
                  kind: BadgeKind.amber,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              // 价格按钮：脱敏显示 ¥—；点击查看最近成交价（仅展示参考）
              InkWell(
                key: Key('goods-price-${g.goodsCode}'),
                onTap: () => _openRecentPrice(g),
                borderRadius: BorderRadius.circular(7),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Text(
                        unit.canOrder
                            ? '¥${formatMoneyCompact(unit.price!)}'
                            : '¥—',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
                          color: unit.canOrder
                              ? SalesColors.ink
                              : SalesColors.ink3,
                        ),
                      ),
                      const SizedBox(width: 2),
                      const Icon(
                        Icons.keyboard_arrow_down,
                        size: 14,
                        color: SalesColors.chevron,
                      ),
                    ],
                  ),
                ),
              ),
              const Spacer(),
              _buildCardAction(g, unit, qty),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stockBadge(GoodsUnit unit) {
    final q = unit.availableQty;
    if (q == null) {
      // 脱敏：显示 —，不阻断加购（服务端提交时裁决）
      return const AppBadge.gray('库存 —');
    }
    if (q <= 0) {
      return const AppBadge.red('无库存');
    }
    return AppBadge.gray('库存 ${formatQty(q)} ${unit.unitName}');
  }

  Widget _buildCardAction(GoodsItem g, GoodsUnit unit, double qty) {
    if (g.multiUnit) {
      final cnt = g.units.fold(
        0.0,
        (s, u) => s + (_session.lineOf(g.goodsCode, u.unitLevel)?.qty ?? 0),
      );
      return _roundButton(
        key: Key('goods-spec-${g.goodsCode}'),
        label: cnt > 0 ? '已选 ${formatQty(cnt)} · 改规格' : '选规格',
        filled: cnt > 0,
        onTap: () => _openSpec(g),
      );
    }
    if (!unit.canOrder) {
      // price=null：不可下单，仅展示
      return const Opacity(
        opacity: 0.5,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 7),
          child: Text('无定价 · 不可下单', style: SalesText.t4),
        ),
      );
    }
    return _stepper(g, unit, qty);
  }

  Widget _stepper(GoodsItem g, GoodsUnit unit, double qty) {
    final zero = qty == 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _stepBtn(g, unit, -1, '−', zero),
        InkWell(
          key: Key('goods-qty-${g.goodsCode}@${unit.unitLevel}'),
          onTap: () => _openQuantityPad(g, unit),
          borderRadius: BorderRadius.circular(6),
          child: Container(
            alignment: Alignment.center,
            width: 40,
            height: 27,
            child: Text(
              formatQty(qty),
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: zero ? SalesColors.ink3 : SalesColors.ink,
              ),
            ),
          ),
        ),
        _stepBtn(g, unit, 1, '+', false),
      ],
    );
  }

  Widget _stepBtn(
    GoodsItem g,
    GoodsUnit unit,
    int delta,
    String label,
    bool zero,
  ) {
    return InkWell(
      key: Key(
        'goods-${delta > 0 ? 'plus' : 'minus'}-${g.goodsCode}@${unit.unitLevel}',
      ),
      onTap: () => _step(g, unit, delta),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 27,
        height: 27,
        decoration: BoxDecoration(
          color: zero ? SalesColors.line2 : SalesColors.brandSoft,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: zero ? SalesColors.line : SalesColors.brandSoft,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 15,
              height: 1,
              fontWeight: FontWeight.w600,
              color: zero ? SalesColors.ink3 : SalesColors.brand,
            ),
          ),
        ),
      ),
    );
  }

  Widget _roundButton({
    required Key key,
    required String label,
    required bool filled,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 27,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: filled ? SalesColors.brandSoft : SalesColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: filled ? SalesColors.brand : SalesColors.line,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: filled ? SalesColors.brand : SalesColors.ink2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _goodsAvatar(GoodsItem g) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: SalesColors.brandSoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Center(
        child: Text(
          g.goodsName.isEmpty ? '品' : g.goodsName.characters.first,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: SalesColors.brand,
          ),
        ),
      ),
    );
  }

  // ---------- 购物车底栏 ----------

  Widget _buildCartBar() {
    return ListenableBuilder(
      listenable: _session,
      builder: (context, _) {
        final count = _session.lineCount;
        final pieces = _session.totalPieces;
        final amount = _session.totalAmount;
        final canCheckout = count > 0 && amount != null;
        return Container(
          key: const Key('goods-cart-bar'),
          padding: EdgeInsets.fromLTRB(
            16,
            10,
            16,
            10 + MediaQuery.of(context).padding.bottom,
          ),
          decoration: const BoxDecoration(
            color: SalesColors.surface,
            border: Border(top: BorderSide(color: SalesColors.line)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '已选 $count 种 · 共 ${formatQty(pieces)} 件',
                      style: SalesText.t4.copyWith(color: SalesColors.ink2),
                      key: const Key('goods-cart-summary'),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      amount == null ? '¥—' : '¥${formatMoneyCompact(amount)}',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                        color: SalesColors.ink,
                      ),
                      key: const Key('goods-cart-total'),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 42,
                child: AppButton(
                  '去结算',
                  height: 42,
                  onPressed: canCheckout
                      ? () => context.push('/order/confirm')
                      : null,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ---------- 最近成交价 ----------

class _RecentPriceSheet extends StatefulWidget {
  final GoodsItem goods;
  final GoodsService service;

  const _RecentPriceSheet({required this.goods, required this.service});

  @override
  State<_RecentPriceSheet> createState() => _RecentPriceSheetState();
}

class _RecentPriceSheetState extends State<_RecentPriceSheet> {
  List<RecentPrice> _prices = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final code = OrderSession.instance.customerCode;
    if (code == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final prices = await widget.service.recentPrices(
        customerCode: code,
        goodsCode: widget.goods.goodsCode,
      );
      if (!mounted) return;
      setState(() => _prices = prices);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final unit = widget.goods.mainUnit;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  '最近成交价',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: SalesColors.ink,
                  ),
                ),
                const Spacer(),
                InkWell(
                  key: const Key('goods-rp-close'),
                  onTap: () => Navigator.pop(context),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: SalesColors.line2,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.close,
                      size: 15,
                      color: SalesColors.ink,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(widget.goods.goodsName, style: SalesText.t2),
            const SizedBox(height: 3),
            const Text('本客户最近 5 次销售价（仅展示参考）', style: SalesText.t4),
            const SizedBox(height: 8),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 26),
                child: Center(child: AppLoadingView(message: '加载最近成交价…')),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    Expanded(child: Text(_error!, style: SalesText.t4)),
                    TextButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              )
            else if (_prices.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 18),
                child: Center(child: Text('暂无最近成交价', style: SalesText.t4)),
              )
            else
              Column(
                children: [
                  for (var i = 0; i < _prices.length; i++)
                    _priceRow(_prices[i], i, unit.unitName),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _priceRow(RecentPrice p, int index, String fallbackUnit) {
    return Container(
      key: Key('goods-rp-row-$index'),
      padding: const EdgeInsets.symmetric(vertical: 9),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: index < _prices.length - 1
                ? SalesColors.line2
                : Colors.transparent,
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              p.billDate.isEmpty ? p.createdAt : p.billDate,
              style: SalesText.t3.copyWith(
                fontWeight: index == 0 ? FontWeight.w600 : FontWeight.w400,
                color: index == 0 ? SalesColors.ink : SalesColors.ink2,
              ),
            ),
          ),
          Text(
            p.price == null ? '¥—' : '¥${formatMoneyCompact(p.price!)}',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: SalesColors.ink,
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 52,
            child: Text(
              p.unitName.isEmpty ? fallbackUnit : p.unitName,
              textAlign: TextAlign.right,
              style: SalesText.t4,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------- 选规格 ----------

class _SpecSheet extends StatefulWidget {
  final GoodsItem goods;

  const _SpecSheet({required this.goods});

  @override
  State<_SpecSheet> createState() => _SpecSheetState();
}

class _SpecSheetState extends State<_SpecSheet> {
  Timer? _toastTimer;
  String? _toastMessage;

  @override
  void dispose() {
    _toastTimer?.cancel();
    super.dispose();
  }

  void _showToast(String message) {
    _toastTimer?.cancel();
    setState(() => _toastMessage = message);
    _toastTimer = Timer(const Duration(milliseconds: 1900), () {
      if (mounted) setState(() => _toastMessage = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.goods;
    return Stack(
      children: [
        SafeArea(
          top: false,
          child: ListenableBuilder(
            listenable: OrderSession.instance,
            builder: (context, _) {
              final units = g.units.fold<double>(
                0,
                (s, u) =>
                    s +
                    (OrderSession.instance
                            .lineOf(g.goodsCode, u.unitLevel)
                            ?.qty ??
                        0),
              );
              var amount = 0.0;
              for (final u in g.units) {
                final l = OrderSession.instance.lineOf(
                  g.goodsCode,
                  u.unitLevel,
                );
                if (l != null) amount += l.lineAmount ?? 0;
              }
              return Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text(
                          '选择规格',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: SalesColors.ink,
                          ),
                        ),
                        const Spacer(),
                        InkWell(
                          key: const Key('goods-spec-close'),
                          onTap: () => Navigator.pop(context),
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: SalesColors.line2,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(
                              Icons.close,
                              size: 15,
                              color: SalesColors.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        _avatar(g),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                g.goodsName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SalesText.t2,
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '可用库存 ${g.mainUnit.availableQty == null ? '—' : formatQty(g.mainUnit.availableQty!)} · 以下为可销售单位',
                                style: SalesText.t4,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (final u in g.units) _unitRow(g, u),
                    const Divider(height: 20, color: SalesColors.line2),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            units > 0
                                ? '已选 ${formatQty(units)} 件 · ¥${formatMoneyCompact(amount)}'
                                : '请选择数量',
                            style: SalesText.t2,
                            key: const Key('goods-spec-foot'),
                          ),
                        ),
                        SizedBox(
                          height: 38,
                          child: AppButton(
                            '完成',
                            height: 38,
                            onPressed: () => Navigator.pop(context),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        if (_toastMessage != null)
          Positioned(
            left: 32,
            right: 32,
            bottom: 82,
            child: IgnorePointer(
              child: SnackBar(
                key: const Key('goods-spec-stock-toast'),
                animation: kAlwaysCompleteAnimation,
                content: Text(
                  _toastMessage!,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                margin: EdgeInsets.zero,
                backgroundColor: const Color(0xEE131721),
                behavior: SnackBarBehavior.floating,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _avatar(GoodsItem g) {
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: SalesColors.brandSoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Center(
        child: Text(
          g.goodsName.isEmpty ? '品' : g.goodsName.characters.first,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: SalesColors.brand,
          ),
        ),
      ),
    );
  }

  Widget _unitRow(GoodsItem g, GoodsUnit u) {
    final line = OrderSession.instance.lineOf(g.goodsCode, u.unitLevel);
    final qty = line?.qty ?? 0;
    return Container(
      key: Key('goods-spec-${g.goodsCode}-${u.unitLevel}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          SizedBox(
            width: 58,
            child: Text(
              u.unitName,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: SalesColors.ink,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  u.canOrder ? '¥${formatMoneyCompact(u.price!)}' : '¥— · 不可下单',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: u.canOrder ? SalesColors.ink : SalesColors.ink3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '条码 ${u.barcode ?? '—'} · 库存 ${u.availableQty == null ? '—' : formatQty(u.availableQty!)}',
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
          _specStepper(g, u, qty),
        ],
      ),
    );
  }

  Future<void> _openQuantityPad(GoodsItem g, GoodsUnit u) async {
    final value = await QuantityPadSheet.show(
      context,
      maxValue: OrderSession.instance.maxQtyFor(g, u),
      unitName: u.unitName,
    );
    if (value == null || !mounted) return;
    final session = OrderSession.instance;
    final line = session.lineOf(g.goodsCode, u.unitLevel);
    if (line == null && value > 0) {
      session.add(g, u, value);
    } else {
      session.setQty(g.goodsCode, u.unitLevel, value);
    }
  }

  Widget _specStepper(GoodsItem g, GoodsUnit u, double qty) {
    if (!u.canOrder) {
      return const Text('—', style: SalesText.t4);
    }
    final zero = qty == 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _specStepBtn(g, u, -1, '−', zero),
        InkWell(
          key: Key('goods-spec-qty-${g.goodsCode}@${u.unitLevel}'),
          onTap: () => _openQuantityPad(g, u),
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            width: 38,
            height: 27,
            child: Center(
              child: Text(
                formatQty(qty),
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: zero ? SalesColors.ink3 : SalesColors.ink,
                ),
              ),
            ),
          ),
        ),
        _specStepBtn(g, u, 1, '+', false),
      ],
    );
  }

  Widget _specStepBtn(
    GoodsItem g,
    GoodsUnit u,
    int delta,
    String label,
    bool zero,
  ) {
    return InkWell(
      key: Key(
        'goods-spec-${delta > 0 ? 'plus' : 'minus'}-${g.goodsCode}@${u.unitLevel}',
      ),
      onTap: () => _step(g, u, delta),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 27,
        height: 27,
        decoration: BoxDecoration(
          color: zero ? SalesColors.line2 : SalesColors.brandSoft,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: zero ? SalesColors.line : SalesColors.brandSoft,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 15,
              height: 1,
              fontWeight: FontWeight.w600,
              color: zero ? SalesColors.ink3 : SalesColors.brand,
            ),
          ),
        ),
      ),
    );
  }

  /// 规格面板步进（与列表卡同逻辑：脱敏库存不拦截，服务端裁决）。
  void _step(GoodsItem g, GoodsUnit u, int delta) {
    final line = OrderSession.instance.lineOf(g.goodsCode, u.unitLevel);
    final current = line?.qty ?? 0;
    final next = current + delta;
    if (next < 0) return;
    final maxQty = OrderSession.instance.maxQtyFor(g, u);
    if (delta > 0 && maxQty != null && next > maxQty) {
      _showToast('库存不足，最多 ${formatQty(maxQty)} ${u.unitName}');
      return;
    }
    if (line == null && next > 0) {
      // 新行用 add 入车（setQty 只改既有行）
      OrderSession.instance.add(g, u, next);
    } else {
      OrderSession.instance.setQty(g.goodsCode, u.unitLevel, next);
    }
  }
}

// ---------- 品牌多选（原型 dlg-brand） ----------

class _BrandSheet extends StatefulWidget {
  final List<String> brands;
  final Set<String> selected;
  final ValueChanged<Set<String>> onApply;

  const _BrandSheet({
    required this.brands,
    required this.selected,
    required this.onApply,
  });

  @override
  State<_BrandSheet> createState() => _BrandSheetState();
}

class _BrandSheetState extends State<_BrandSheet> {
  late final Set<String> _selected = Set<String>.of(widget.selected);

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '选择品牌',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: SalesColors.ink,
              ),
            ),
            const SizedBox(height: 3),
            const Text('不选表示全部品牌，可多选', style: SalesText.t4),
            const SizedBox(height: 12),
            if (widget.brands.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: Text('暂无品牌数据', style: SalesText.t4)),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final brand in widget.brands) _brandOption(brand),
                ],
              ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    '清空',
                    key: const Key('goods-brand-clear'),
                    kind: AppButtonKind.line,
                    onPressed: () => setState(_selected.clear),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AppButton(
                    '确定',
                    key: const Key('goods-brand-apply'),
                    onPressed: () =>
                        widget.onApply(Set<String>.unmodifiable(_selected)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _brandOption(String value) {
    final active = _selected.contains(value);
    return InkWell(
      key: Key('goods-brand-option-$value'),
      onTap: () => setState(() {
        if (active) {
          _selected.remove(value);
        } else {
          _selected.add(value);
        }
      }),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: active ? SalesColors.brandSoft : SalesColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: active ? SalesColors.brand : SalesColors.line,
          ),
        ),
        child: Text(
          value,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? SalesColors.brand : SalesColors.ink2,
          ),
        ),
      ),
    );
  }
}
