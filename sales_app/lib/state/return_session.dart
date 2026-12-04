import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/return.dart';
import '../models/return_draft.dart';
import '../services/return_draft_store.dart';
import '../utils/money.dart';
import '../utils/uuid.dart';

/// 按品退货购物车行：同一商品同一退货单位合并为一行。
/// 价格为快照（服务端默认当前售价）；改价必须同时填调整原因。
class ReturnCartLine {
  final String goodsCode;
  final String goodsName;
  final String? spec;
  final String? barcode;
  final String unitName;
  final int unitLevel;
  final double convertQty;
  double? price; // 服务端快照价；用户调整后为调整价；脱敏 null 显示 —
  String? priceAdjustReason; // 改价必填
  String? lineReason; // 行退货原因（可选）
  double qty;

  ReturnCartLine({
    required this.goodsCode,
    required this.goodsName,
    required this.unitName,
    required this.unitLevel,
    required this.qty,
    this.spec,
    this.barcode,
    this.convertQty = 1,
    this.price,
    this.priceAdjustReason,
    this.lineReason,
  });

  factory ReturnCartLine.fromUnit(
    ReturnGoodsItem g,
    ReturnGoodsUnit u,
    double qty,
  ) => ReturnCartLine(
    goodsCode: g.goodsCode,
    goodsName: g.goodsName,
    spec: g.spec,
    barcode: u.barcode.isEmpty ? g.barcode : u.barcode,
    unitName: u.unitName,
    unitLevel: u.unitLevel,
    convertQty: u.convertQty,
    price: u.price,
    qty: qty,
  );

  bool get priceAdjusted =>
      priceAdjustReason != null && priceAdjustReason!.isNotEmpty;

  /// 行金额（整数分）：价格脱敏/非法 → null（显示 —，不伪 0）。
  int? get amountCents {
    final cents = centsOf(price);
    if (cents == null) return null;
    return (cents * qty).round();
  }

  String get unitKey => '$goodsCode@$unitLevel';
}

/// 按品退货会话（ChangeNotifier 单例）：独立于 OrderSession，绝不共享。
///
/// - 幂等键：`start()` 生成稳定 UUID v4 并随草稿持久化；弱网失败固定
///   同键重试；冷启动由草稿恢复（ReturnDraftStore）。
/// - 草稿：每次变更即写盘（shared_preferences JSON）；与开单草稿
///   key 独立，销售/退货互不覆盖。
/// - 提交成功后 `complete()` 清空会话并只清同键草稿。
class ReturnSession extends ChangeNotifier {
  ReturnSession._();

  static final ReturnSession instance = ReturnSession._();

  final ReturnDraftStore _store = ReturnDraftStore.instance;

  String? _clientRequestId;
  String? _customerCode;
  String? _customerName;
  String? _customerLevel;
  String? _warehouse;
  String _returnReason = '';
  final List<ReturnCartLine> _lines = [];

  // ---------- 只读视图 ----------

  String? get clientRequestId => _clientRequestId;
  String? get customerCode => _customerCode;
  String? get customerName => _customerName;
  String? get customerLevel => _customerLevel;
  String? get warehouse => _warehouse;
  String get returnReason => _returnReason;

  bool get active => _clientRequestId != null && _customerCode != null;

  List<ReturnCartLine> get lines => List.unmodifiable(_lines);

  int get lineCount => _lines.length;

  double get totalPieces => _lines.fold(0, (s, l) => s + l.qty);

  /// 合计金额（整数分累加，不用 double 累加）：任一行无价 → null（¥—）。
  int? get totalAmountCents {
    var total = 0;
    for (final l in _lines) {
      final cents = l.amountCents;
      if (cents == null) return null;
      total += cents;
    }
    return total;
  }

  ReturnCartLine? lineOf(String goodsCode, int unitLevel) {
    for (final l in _lines) {
      if (l.goodsCode == goodsCode && l.unitLevel == unitLevel) return l;
    }
    return null;
  }

  // ---------- 会话生命周期 ----------

  /// 新开按品退货：生成新的幂等键并清空上次购物车。
  void start({
    required String customerCode,
    required String customerName,
    String? customerLevel,
    String? warehouse,
    String? draftClientRequestId,
  }) {
    _clientRequestId = draftClientRequestId ?? uuidV4();
    _customerCode = customerCode;
    _customerName = customerName;
    _customerLevel = customerLevel;
    _warehouse = warehouse;
    _returnReason = '';
    _lines.clear();
    _persistDraft();
    notifyListeners();
  }

  /// 从持久化草稿恢复：保留幂等键/客户/原因与购物车明细（价格快照
  /// 随草稿保留，提交时服务端仍会最终裁决）。
  void resumeFromDraft(ReturnDraft draft) {
    _clientRequestId = draft.clientRequestId;
    _customerCode = draft.customerCode;
    _customerName = draft.customerName;
    _customerLevel = draft.customerLevel;
    _warehouse = draft.warehouse;
    _returnReason = draft.returnReason;
    _lines
      ..clear()
      ..addAll(
        draft.lines.map(
          (l) => ReturnCartLine(
            goodsCode: l.goodsCode,
            goodsName: l.goodsName,
            spec: l.spec,
            unitName: l.unitName,
            unitLevel: l.unitLevel,
            convertQty: l.convertQty,
            price: l.price,
            priceAdjustReason: l.priceAdjustReason,
            lineReason: l.lineReason,
            qty: l.qty,
          ),
        ),
      );
    notifyListeners();
  }

  /// 提交成功（或确认服务端已收到同键退货）后清空会话与同键草稿。
  Future<void> complete() async {
    final rid = _clientRequestId;
    _clientRequestId = null;
    _customerCode = null;
    _customerName = null;
    _customerLevel = null;
    _warehouse = null;
    _returnReason = '';
    _lines.clear();
    if (rid != null) await _store.clear(rid);
    notifyListeners();
  }

  /// 放弃草稿：清内存会话与磁盘草稿（幂等键随之废弃，未提交不会双单）。
  Future<void> abandon() async {
    _clientRequestId = null;
    _customerCode = null;
    _customerName = null;
    _customerLevel = null;
    _warehouse = null;
    _returnReason = '';
    _lines.clear();
    await _store.clearAll();
    notifyListeners();
  }

  // ---------- 购物车操作 ----------

  /// 加选退货品：同商品同单位合并数量。退货数量不受销售库存限制
  /// （退货是入库方向），仅需 > 0；超期/超量由服务端提交时裁决。
  void add(ReturnGoodsItem goods, ReturnGoodsUnit unit, double qty) {
    if (qty <= 0) return;
    final existing = lineOf(goods.goodsCode, unit.unitLevel);
    if (existing != null) {
      existing.qty += qty;
    } else {
      _lines.add(ReturnCartLine.fromUnit(goods, unit, qty));
    }
    _persistDraft();
    notifyListeners();
  }

  /// 直接设置数量（规格面板步进/草稿恢复）；<=0 移除该行。
  void setQty(String goodsCode, int unitLevel, double qty) {
    final line = lineOf(goodsCode, unitLevel);
    if (line == null) return;
    if (qty <= 0) {
      _lines.remove(line);
    } else {
      line.qty = qty;
    }
    _persistDraft();
    notifyListeners();
  }

  void remove(String goodsCode, int unitLevel) {
    final line = lineOf(goodsCode, unitLevel);
    if (line == null) return;
    _lines.remove(line);
    _persistDraft();
    notifyListeners();
  }

  void clearCart() {
    if (_lines.isEmpty) return;
    _lines.clear();
    _persistDraft();
    notifyListeners();
  }

  /// 改价：必须同时给出调整原因；价格非法（<=0/非数字）时拒绝。
  /// 返回是否成功（false 时调用方提示原因）。
  bool setPrice(
    String goodsCode,
    int unitLevel, {
    required double price,
    required String adjustReason,
  }) {
    if (!price.isFinite || price <= 0) return false;
    final reason = adjustReason.trim();
    if (reason.isEmpty) return false;
    final line = lineOf(goodsCode, unitLevel);
    if (line == null) return false;
    line.price = price;
    line.priceAdjustReason = reason;
    _persistDraft();
    notifyListeners();
    return true;
  }

  void setLineReason(String goodsCode, int unitLevel, String? reason) {
    final line = lineOf(goodsCode, unitLevel);
    if (line == null) return;
    line.lineReason = (reason == null || reason.trim().isEmpty)
        ? null
        : reason.trim();
    _persistDraft();
    notifyListeners();
  }

  void setReturnReason(String value) {
    if (_returnReason == value) return;
    _returnReason = value;
    _persistDraft();
    notifyListeners();
  }

  // ---------- 提交载荷 ----------

  /// 提交明细：改过价才带 price + priceAdjustReason；行原因有才带。
  List<Map<String, dynamic>> get createItems => _lines
      .map(
        (l) => {
          'goodsCode': l.goodsCode,
          'unitLevel': l.unitLevel,
          'qty': l.qty,
          if (l.priceAdjusted && l.price != null)
            'price': priceTextOfCents(centsOf(l.price)!),
          if (l.priceAdjusted) 'priceAdjustReason': l.priceAdjustReason!,
          if (l.lineReason != null && l.lineReason!.isNotEmpty)
            'lineReason': l.lineReason!,
        },
      )
      .toList(growable: false);

  // ---------- 草稿 ----------

  void _persistDraft() {
    final rid = _clientRequestId;
    final code = _customerCode;
    if (rid == null || code == null) return;
    final draft = ReturnDraft(
      clientRequestId: rid,
      customerCode: code,
      customerName: _customerName ?? '',
      customerLevel: _customerLevel ?? '',
      warehouse: _warehouse ?? '',
      returnReason: _returnReason,
      lines: _lines
          .map(
            (l) => ReturnDraftLine(
              goodsCode: l.goodsCode,
              goodsName: l.goodsName,
              spec: l.spec ?? '',
              unitName: l.unitName,
              unitLevel: l.unitLevel,
              convertQty: l.convertQty,
              price: l.price,
              priceAdjustReason: l.priceAdjustReason,
              lineReason: l.lineReason,
              qty: l.qty,
            ),
          )
          .toList(growable: false),
      updatedAt: DateTime.now().toIso8601String(),
    );
    unawaited(_store.save(draft));
  }
}
