import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/visit_plan.dart';
import '../../models/visit_plan_draft.dart';
import '../../services/api_service.dart';
import '../../services/customer_service.dart';
import '../../services/visit_plan_draft_store.dart';
import '../../services/visit_plan_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/uuid.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';
import 'visit_customer_picker_sheet.dart';

/// 安排未来七天拜访：门店顺序即提交顺序，服务端只替换待执行明细。
/// 草稿与幂等键按日期保存，网络失败不会自动生成另一笔计划。
class VisitPlanEditPage extends StatefulWidget {
  final String? initialDate;
  final VisitPlanService? service;
  final CustomerService? customerService;
  final VisitPlanDraftStore? draftStore;

  const VisitPlanEditPage({
    super.key,
    this.initialDate,
    this.service,
    this.customerService,
    this.draftStore,
  });

  @override
  State<VisitPlanEditPage> createState() => _VisitPlanEditPageState();
}

class _VisitPlanEditPageState extends State<VisitPlanEditPage> {
  late final VisitPlanService _service =
      widget.service ?? VisitPlanService.instance;
  late final CustomerService _customers =
      widget.customerService ?? CustomerService.instance;
  late final VisitPlanDraftStore _store =
      widget.draftStore ?? VisitPlanDraftStore();
  final _remarkCtrl = TextEditingController();

  List<VisitPlanDay> _days = const [];
  List<_EditableVisitItem> _items = [];
  var _selected = 0;
  var _generation = 0;
  var _loading = true;
  var _dayLoading = false;
  var _saving = false;
  var _adding = false;
  String? _error;
  String _clientRequestId = '';

  VisitPlanDay? get _day =>
      _days.isEmpty || _selected >= _days.length ? null : _days[_selected];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _remarkCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _service.list();
      if (!mounted) return;
      final requested = widget.initialDate;
      var selected = requested == null
          ? 0
          : data.days.indexWhere((day) => day.date == requested);
      if (selected < 0) selected = 0;
      setState(() {
        _days = data.days;
        _selected = selected;
        _loading = false;
      });
      if (data.days.isNotEmpty) await _restoreDay(selected);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = ApiService.friendlyError(e);
        });
      }
    }
  }

  Future<void> _restoreDay(int index) async {
    final generation = ++_generation;
    final day = _days[index];
    setState(() => _dayLoading = true);
    try {
      final draft = await _store.load(day.date);
      final knownNames = {
        for (final item in day.items) item.customerCode: item.customerName,
      };
      final codes =
          draft?.customerCodes ??
          day.items
              .where((item) => item.pending)
              .map((item) => item.customerCode)
              .toList(growable: false);
      for (final code in codes) {
        if (knownNames.containsKey(code)) continue;
        try {
          final detail = await _customers.detail(code);
          knownNames[code] = detail.customerName;
        } catch (_) {
          knownNames[code] = code;
        }
      }
      if (!mounted || generation != _generation) return;
      final existing = {for (final item in day.items) item.customerCode: item};
      setState(() {
        _items = codes
            .map(
              (code) => _EditableVisitItem(
                customerCode: code,
                customerName: knownNames[code] ?? code,
                plannedAt: existing[code]?.plannedAt ?? '',
                remark: existing[code]?.remark ?? '',
              ),
            )
            .toList();
        _remarkCtrl.text = draft?.remark ?? day.remark;
        _clientRequestId = draft?.clientRequestId.isNotEmpty == true
            ? draft!.clientRequestId
            : uuidV4();
        _dayLoading = false;
      });
      await _saveDraft();
    } catch (e) {
      if (mounted && generation == _generation) {
        setState(() {
          _dayLoading = false;
          _error = ApiService.friendlyError(e);
        });
      }
    }
  }

  VisitPlanDraft _draft() => VisitPlanDraft(
    date: _day?.date ?? '',
    customerCodes: _items.map((item) => item.customerCode).toList(),
    remark: _remarkCtrl.text.trim(),
    clientRequestId: _clientRequestId,
  );

  Future<void> _saveDraft() async {
    if (_day != null && _clientRequestId.isNotEmpty) {
      await _store.save(_draft());
    }
  }

  Future<void> _selectDay(int index) async {
    if (index == _selected || _saving) return;
    await _saveDraft();
    setState(() => _selected = index);
    await _restoreDay(index);
  }

  Future<void> _addCustomer() async {
    final day = _day;
    if (_adding || day == null || day.adminCreated) return;
    setState(() => _adding = true);
    try {
      final code = await showVisitCustomerPicker(
        context,
        service: _customers,
        alreadyCodes: {
          ...day.items.map((item) => item.customerCode),
          ..._items.map((item) => item.customerCode),
        }.toList(),
      );
      if (code == null || !mounted) return;
      final detail = await _customers.detail(code);
      if (!mounted) return;
      setState(() {
        _items.add(
          _EditableVisitItem(
            customerCode: detail.customerCode,
            customerName: detail.customerName,
          ),
        );
      });
      await _saveDraft();
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  void _move(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _items.length) return;
    setState(() {
      final item = _items.removeAt(index);
      _items.insert(target, item);
    });
    unawaited(_saveDraft());
  }

  void _remove(int index) {
    setState(() => _items.removeAt(index));
    unawaited(_saveDraft());
  }

  Future<void> _submit() async {
    final day = _day;
    if (_saving || day == null || day.adminCreated) return;
    if (_items.isEmpty && day.source == null) {
      toast(context, '请至少添加一家拜访门店');
      return;
    }
    setState(() => _saving = true);
    try {
      await _saveDraft();
      final result = await _service.save(
        clientRequestId: _clientRequestId,
        date: day.date,
        remark: _remarkCtrl.text.trim(),
        items: _items
            .map(
              (item) => VisitPlanItemInput(
                customerCode: item.customerCode,
                plannedAt: item.plannedAt,
                remark: item.remark,
              ),
            )
            .toList(growable: false),
      );
      if (result.date != day.date) {
        throw const FormatException('服务端返回的计划日期不一致');
      }
      await _store.clear(day.date);
      if (!mounted) return;
      toast(context, '拜访计划已保存，共 ${result.itemCount} 家');
      context.pop(true);
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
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
              title: '安排拜访计划',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: AppLoadingView());
    if (_error != null && _days.isEmpty) {
      return AppErrorView(message: _error!, onRetry: _load);
    }
    if (_days.isEmpty) {
      return const AppEmptyView('暂无可安排日期', icon: Icons.event_busy_outlined);
    }
    final day = _day!;
    return Column(
      children: [
        SizedBox(
          height: 50,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
            itemCount: _days.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, index) => ChoiceChip(
              key: Key('visit-plan-edit-date-${_days[index].date}'),
              label: Text(_days[index].date.substring(5)),
              selected: index == _selected,
              onSelected: (_) => _selectDay(index),
            ),
          ),
        ),
        Expanded(
          child: _dayLoading
              ? const Center(child: AppLoadingView())
              : ListView(
                  key: const Key('visit-plan-edit-scroll'),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  children: [
                    if (day.adminCreated)
                      const AppCard(
                        margin: EdgeInsets.zero,
                        child: Text('该日计划由后台代建，如需调整请联系后台', style: SalesText.t3),
                      )
                    else ...[
                      if (day.items.any((item) => !item.pending))
                        const Padding(
                          padding: EdgeInsets.only(bottom: 10),
                          child: Text(
                            '已签到或已完成的门店会保留，本页只调整待拜访门店',
                            style: SalesText.t4,
                          ),
                        ),
                      AppCard(
                        margin: EdgeInsets.zero,
                        padding: EdgeInsets.zero,
                        child: _items.isEmpty
                            ? const SizedBox(
                                height: 150,
                                child: AppEmptyView('请添加要拜访的门店'),
                              )
                            : Column(
                                children: [
                                  for (var i = 0; i < _items.length; i++)
                                    _buildItem(i),
                                ],
                              ),
                      ),
                      const SizedBox(height: 10),
                      AppButton(
                        '添加门店',
                        key: const Key('visit-plan-edit-add'),
                        kind: AppButtonKind.ghost,
                        busy: _adding,
                        block: true,
                        onPressed: _addCustomer,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        key: const Key('visit-plan-edit-remark'),
                        controller: _remarkCtrl,
                        maxLength: 500,
                        maxLines: 3,
                        onChanged: (_) => unawaited(_saveDraft()),
                        decoration: const InputDecoration(
                          labelText: '整日备注（选填）',
                          alignLabelWithHint: true,
                        ),
                      ),
                    ],
                  ],
                ),
        ),
        if (!day.adminCreated)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: AppButton(
                '保存计划',
                key: const Key('visit-plan-edit-save'),
                block: true,
                busy: _saving,
                onPressed: _dayLoading ? null : _submit,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildItem(int index) {
    final item = _items[index];
    return Container(
      key: Key('visit-plan-edit-item-${item.customerCode}'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        border: index == 0
            ? null
            : const Border(top: BorderSide(color: SalesColors.line2)),
      ),
      child: Row(
        children: [
          SizedBox(width: 24, child: Text('${index + 1}', style: SalesText.t2)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.customerName, style: SalesText.t3),
                Text(item.customerCode, style: SalesText.t4),
              ],
            ),
          ),
          IconButton(
            key: Key('visit-plan-edit-up-${item.customerCode}'),
            onPressed: index == 0 ? null : () => _move(index, -1),
            icon: const Icon(Icons.arrow_upward, size: 18),
            tooltip: '上移',
          ),
          IconButton(
            key: Key('visit-plan-edit-down-${item.customerCode}'),
            onPressed: index == _items.length - 1
                ? null
                : () => _move(index, 1),
            icon: const Icon(Icons.arrow_downward, size: 18),
            tooltip: '下移',
          ),
          IconButton(
            key: Key('visit-plan-edit-remove-${item.customerCode}'),
            onPressed: () => _remove(index),
            icon: const Icon(Icons.close, size: 18),
            tooltip: '移除',
          ),
        ],
      ),
    );
  }
}

class _EditableVisitItem {
  final String customerCode;
  final String customerName;
  final String plannedAt;
  final String remark;

  const _EditableVisitItem({
    required this.customerCode,
    required this.customerName,
    this.plannedAt = '',
    this.remark = '',
  });
}
