import 'dart:async';

import 'package:flutter/material.dart';
import '../../models/customer.dart';
import '../../services/api_service.dart';
import '../../services/customer_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 收款、退货等流程共用的客户选择页。
///
/// 真实客户搜索/分页（POST /sales/app/customer/page），不复用静态数据；
/// 选中后以 [CustomerListItem] 弹出给调用方。
class CustomerPickerPage extends StatefulWidget {
  final CustomerService? service;
  final String title;

  const CustomerPickerPage({
    super.key,
    this.service,
    this.title = '选择客户',
  });

  @override
  State<CustomerPickerPage> createState() => _CustomerPickerPageState();
}

class _CustomerPickerPageState extends State<CustomerPickerPage> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  late final CustomerService _service =
      widget.service ?? CustomerService.instance;

  Timer? _searchDebounce;
  List<CustomerListItem> _customers = const [];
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

  Map<String, dynamic> get _filters => {
    'sort': 'LAST',
    if (_searchCtrl.text.trim().isNotEmpty) 'keyword': _searchCtrl.text.trim(),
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

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), _loadFirst);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(title: widget.title, onBack: () => Navigator.pop(context)),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: TextField(
                key: const Key('return-customer-search'),
                controller: _searchCtrl,
                onChanged: _onSearchChanged,
                onSubmitted: (_) => _loadFirst(),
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
                          key: const Key('return-customer-search-clear'),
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
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _customers.isEmpty) {
      return const AppLoadingView(message: '加载客户…');
    }
    if (_error != null && _customers.isEmpty) {
      return AppErrorView(message: _error!, onRetry: _loadFirst);
    }
    if (_customers.isEmpty) {
      return const AppEmptyView(
        '没有符合条件的客户\n换个关键词试试',
        icon: Icons.people_outline,
      );
    }
    return ListView(
      key: const Key('return-customer-list'),
      controller: _scrollCtrl,
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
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
        for (var i = 0; i < _customers.length; i++)
          _row(_customers[i], i < _customers.length - 1),
        _buildFooter(),
      ],
    );
  }

  Widget _row(CustomerListItem c, bool showDivider) {
    return InkWell(
      key: Key('return-customer-${c.customerCode}'),
      onTap: () => Navigator.pop(context, c),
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
                          c.customerName,
                          overflow: TextOverflow.ellipsis,
                          style: SalesText.t2,
                        ),
                      ),
                      if (c.customerLevel != null) ...[
                        const SizedBox(width: 6),
                        AppBadge(c.customerLevel!, kind: BadgeKind.violet),
                      ],
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(c.customerCode, style: SalesText.t4),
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
        child: Center(child: Text('已加载全部 $_total 家客户', style: SalesText.t4)),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: TextButton.icon(
          key: const Key('return-customer-load-more'),
          onPressed: _loadMore,
          icon: const Icon(Icons.expand_more, size: 17),
          label: Text('加载更多（$_total 家中的 ${_customers.length} 家）'),
        ),
      ),
    );
  }
}
