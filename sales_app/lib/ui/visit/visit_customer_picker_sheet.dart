import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/customer.dart';
import '../../services/api_service.dart';
import '../../services/customer_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_states.dart';

/// 计划添加门店选择器：按关键字搜索本人客户，返回选中 customerCode。
///
/// 已在本日计划中的客户明确标「已在计划中」且不可重复加入；
/// 列表真实分页来自 /sales/app/customer/page（pageSize 服务端上限 200）。
Future<String?> showVisitCustomerPicker(
  BuildContext context, {
  required List<String> alreadyCodes,
  CustomerService? service,
}) async {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _VisitCustomerPickerSheet(
      alreadyCodes: alreadyCodes,
      service: service ?? CustomerService.instance,
    ),
  );
}

class _VisitCustomerPickerSheet extends StatefulWidget {
  final List<String> alreadyCodes;
  final CustomerService service;

  const _VisitCustomerPickerSheet({
    required this.alreadyCodes,
    required this.service,
  });

  @override
  State<_VisitCustomerPickerSheet> createState() =>
      _VisitCustomerPickerSheetState();
}

class _VisitCustomerPickerSheetState extends State<_VisitCustomerPickerSheet> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<CustomerListItem> _rows = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final keyword = _searchCtrl.text.trim();
      final result = await widget.service.page(
        pageNo: 1,
        pageSize: 100,
        filters: {if (keyword.isNotEmpty) 'keyword': keyword},
      );
      if (!mounted) return;
      setState(() {
        _rows = result.records;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = ApiService.friendlyError(e);
        });
      }
    }
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: DraggableScrollableSheet(
        initialChildSize: 0.9,
        maxChildSize: 0.95,
        builder: (context, scrollController) => Column(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Text('添加门店到计划', style: SalesText.t2),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                key: const Key('visit-picker-search'),
                controller: _searchCtrl,
                textInputAction: TextInputAction.search,
                onChanged: _onSearchChanged,
                decoration: const InputDecoration(
                  hintText: '搜索客户名称 / 编码',
                  prefixIcon: Icon(
                    Icons.search,
                    size: 20,
                    color: SalesColors.ink3,
                  ),
                ),
              ),
            ),
            Expanded(child: _buildList(scrollController)),
          ],
        ),
      ),
    );
  }

  Widget _buildList(ScrollController scrollController) {
    if (_loading && _rows.isEmpty) {
      return const SizedBox(height: 260, child: AppLoadingView());
    }
    if (_error != null) {
      return SizedBox(
        height: 260,
        child: AppErrorView(message: _error!, onRetry: _load),
      );
    }
    if (_rows.isEmpty) {
      return const SizedBox(
        height: 260,
        child: AppEmptyView('没有找到匹配的客户', icon: Icons.search_off),
      );
    }
    return ListView.separated(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      itemCount: _rows.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, index) {
        final row = _rows[index];
        final inPlan = widget.alreadyCodes.contains(row.customerCode);
        return AppCard(
          margin: EdgeInsets.zero,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: InkWell(
            key: Key('visit-picker-row-${row.customerCode}'),
            onTap: inPlan
                ? null
                : () => Navigator.of(context).pop(row.customerCode),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row.customerName,
                        overflow: TextOverflow.ellipsis,
                        style: SalesText.t2,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          row.customerCode,
                          if (row.shippingAddress?.isNotEmpty ?? false)
                            row.shippingAddress!,
                        ].join(' · '),
                        style: SalesText.t4,
                      ),
                    ],
                  ),
                ),
                if (inPlan) ...[
                  const SizedBox(width: 6),
                  const AppBadge.gray('已在计划中'),
                ] else ...[
                  const SizedBox(width: 6),
                  const AppBadge.blue('加入'),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
