import 'package:flutter/material.dart';
import '../../models/customer.dart';
import '../../theme/sales_theme.dart';

@immutable
class CustomerFilterSelection {
  final Set<String> territories;
  final Set<String> channelTypes;
  final Set<String> customerLevels;
  final Set<String> salesmen;
  final String? orderStatus;

  const CustomerFilterSelection({
    this.territories = const {},
    this.channelTypes = const {},
    this.customerLevels = const {},
    this.salesmen = const {},
    this.orderStatus,
  });

  int get activeCount =>
      territories.length +
      channelTypes.length +
      customerLevels.length +
      salesmen.length +
      (orderStatus == null ? 0 : 1);

  Map<String, dynamic> toJson() => {
    if (territories.isNotEmpty) 'territory': territories.toList()..sort(),
    if (channelTypes.isNotEmpty) 'channelType': channelTypes.toList()..sort(),
    if (customerLevels.isNotEmpty)
      'customerLevel': customerLevels.toList()..sort(),
    if (salesmen.isNotEmpty) 'salesman': salesmen.toList()..sort(),
    if (orderStatus != null) 'orderStatus': orderStatus,
  };
}

Future<CustomerFilterSelection?> showCustomerFilterSheet(
  BuildContext context, {
  required CustomerFilterOptions options,
  required CustomerFilterSelection initial,
  required Future<int> Function(CustomerFilterSelection selection) countPreview,
}) {
  return showModalBottomSheet<CustomerFilterSelection>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _CustomerFilterSheet(
      options: options,
      initial: initial,
      countPreview: countPreview,
    ),
  );
}

class _CustomerFilterSheet extends StatefulWidget {
  final CustomerFilterOptions options;
  final CustomerFilterSelection initial;
  final Future<int> Function(CustomerFilterSelection selection) countPreview;

  const _CustomerFilterSheet({
    required this.options,
    required this.initial,
    required this.countPreview,
  });

  @override
  State<_CustomerFilterSheet> createState() => _CustomerFilterSheetState();
}

class _CustomerFilterSheetState extends State<_CustomerFilterSheet> {
  late final Set<String> _territories = Set.of(widget.initial.territories);
  late final Set<String> _channels = Set.of(widget.initial.channelTypes);
  late final Set<String> _levels = Set.of(widget.initial.customerLevels);
  late final Set<String> _salesmen = Set.of(widget.initial.salesmen);
  String? _orderStatus;
  int? _hitCount;
  Object? _previewGeneration;
  bool _previewing = false;

  @override
  void initState() {
    super.initState();
    _orderStatus = widget.initial.orderStatus;
    _preview();
  }

  CustomerFilterSelection get _selection => CustomerFilterSelection(
    territories: _territories,
    channelTypes: _channels,
    customerLevels: _levels,
    salesmen: _salesmen,
    orderStatus: _orderStatus,
  );

  Future<void> _preview() async {
    final generation = Object();
    _previewGeneration = generation;
    setState(() => _previewing = true);
    try {
      final count = await widget.countPreview(_selection);
      if (!mounted || _previewGeneration != generation) return;
      setState(() => _hitCount = count);
    } catch (_) {
      if (!mounted || _previewGeneration != generation) return;
      setState(() => _hitCount = null);
    } finally {
      if (mounted && _previewGeneration == generation) {
        setState(() => _previewing = false);
      }
    }
  }

  void _toggle(Set<String> values, String value) {
    setState(() {
      if (!values.remove(value)) values.add(value);
    });
    _preview();
  }

  void _reset() {
    setState(() {
      _territories.clear();
      _channels.clear();
      _levels.clear();
      _salesmen.clear();
      _orderStatus = null;
    });
    _preview();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.78,
        ),
        padding: EdgeInsets.fromLTRB(16, 18, 16, 16 + bottom),
        decoration: const BoxDecoration(
          color: SalesColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '筛选客户',
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('customer-filter-close'),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, size: 19),
                ),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _group('区域', widget.options.territories, _territories),
                    _group('渠道', widget.options.channelTypes, _channels),
                    _group('业务员', widget.options.salesmen, _salesmen),
                    _orderGroup(),
                    _group('等级', widget.options.customerLevels, _levels),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const Key('customer-filter-reset'),
                    onPressed: _reset,
                    child: const Text('重置'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    key: const Key('customer-filter-apply'),
                    onPressed: () => Navigator.pop(context, _selection),
                    child: Text(
                      _previewing
                          ? '查看结果（…）'
                          : _hitCount == null
                          ? '查看结果'
                          : '查看结果（$_hitCount）',
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _group(String label, List<String> options, Set<String> selected) {
    if (options.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: SalesText.t3),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final option in options)
                _option(
                  option,
                  selected.contains(option),
                  () => _toggle(selected, option),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _orderGroup() {
    const items = [
      ('M_NO', '本月未下单'),
      ('M_YES', '本月已下单'),
      ('W_NO', '本周未下单'),
      ('W_YES', '本周已下单'),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('下单情况（单选）', style: SalesText.t3),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in items)
                _option(item.$2, _orderStatus == item.$1, () {
                  setState(() {
                    _orderStatus = _orderStatus == item.$1 ? null : item.$1;
                  });
                  _preview();
                }),
            ],
          ),
        ],
      ),
    );
  }

  Widget _option(String label, bool selected, VoidCallback onTap) {
    return InkWell(
      key: Key('customer-filter-option-$label'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? SalesColors.brandSoft : const Color(0xFFF5F6F8),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: selected ? SalesColors.brand : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            color: selected ? SalesColors.brand : SalesColors.ink2,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
