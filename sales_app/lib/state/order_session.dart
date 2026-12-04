import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/goods.dart';
import '../models/order.dart';
import '../services/order_draft_store.dart';
import '../utils/uuid.dart';

/// 购物车行：同一商品同一销售单位合并为一行。
/// 价格为会话选择时的权威价快照（仅展示/预览，提交以服务端为准）。
class CartLine {
  final String goodsCode;
  final String goodsName;
  final String? spec;
  final String? barcode;
  final String unitName;
  final int unitLevel;
  final double convertQty;
  final double? price;
  final String? priceSourceText;
  final double? minPrice;
  final double? availableQty; // 该单位可用库存；null=脱敏，不拦截
  final double? taxRate;
  double qty;

  CartLine({
    required this.goodsCode,
    required this.goodsName,
    required this.unitName,
    required this.unitLevel,
    required this.qty,
    this.spec,
    this.barcode,
    this.convertQty = 1,
    this.price,
    this.priceSourceText,
    this.minPrice,
    this.availableQty,
    this.taxRate,
  });

  factory CartLine.fromUnit(GoodsItem g, GoodsUnit u, double qty) => CartLine(
    goodsCode: g.goodsCode,
    goodsName: g.goodsName,
    spec: g.spec,
    barcode: u.barcode ?? g.barcode,
    unitName: u.unitName,
    unitLevel: u.unitLevel,
    convertQty: u.convertQty ?? 1,
    price: u.price,
    priceSourceText: u.priceSourceText,
    minPrice: u.minPrice,
    availableQty: u.availableQty,
    taxRate: g.taxRate,
    qty: qty,
  );

  bool get canOrder => price != null;

  double? get lineAmount => price == null ? null : price! * qty;

  String get unitKey => '$goodsCode@$unitLevel';

  /// 是否低于最低售价（触发 NEED_APPROVAL 的主管授权）。
  bool get belowMinPrice =>
      price != null && minPrice != null && price! < minPrice!;
}

/// 开单会话（ChangeNotifier 单例）：一次开单 = 一个 clientRequestId。
///
/// - 幂等键：`start()` 生成稳定 UUID v4 并随草稿持久化；弱网失败
///   固定同键重试，绝不变键造成双单。
/// - 草稿：每次变更即写盘（shared_preferences JSON，见
///   [OrderDraftStore]）；冷启动由 main 恢复，开单 Tab 提供继续入口。
/// - 提交成功后 `complete()` 清空会话与草稿。
class OrderSession extends ChangeNotifier {
  OrderSession._();

  static final OrderSession instance = OrderSession._();

  final OrderDraftStore _store = OrderDraftStore.instance;

  String? _clientRequestId;
  String? _customerCode;
  String? _customerName;
  String? _customerLevel;
  String? _warehouse;
  String _deliveryType = 'DELIVERY';
  String _remark = '';
  final List<CartLine> _lines = [];
  List<DraftDetail>? _resumeDetails;
  String? _editOrderKey;
  final Map<String, double> _editOwnBaseQty = {};

  // ---------- 只读视图 ----------

  String? get clientRequestId => _clientRequestId;
  String? get customerCode => _customerCode;
  String? get customerName => _customerName;
  String? get customerLevel => _customerLevel;
  String? get warehouse => _warehouse;
  String get deliveryType => _deliveryType;
  String get remark => _remark;

  /// 是否处于「修改原单」会话：提交走 update 而不是 create，
  /// 成功后回到该原单详情而非新单成功页。
  bool get editing => _editOrderKey != null;

  String? get editOrderKey => _editOrderKey;

  bool get active => _clientRequestId != null && _customerCode != null;

  List<CartLine> get lines => List.unmodifiable(_lines);

  int get lineCount => _lines.length;

  double get totalPieces => _lines.fold(0, (s, l) => s + l.qty);

  /// 含税合计预览：任一行无定价则整体不可估（返回 null，UI 显示 —）。
  double? get totalAmount {
    double? total;
    for (final l in _lines) {
      final a = l.lineAmount;
      if (a == null) return null;
      total = (total ?? 0) + a;
    }
    return total;
  }

  /// 是否存在低于最低售价的行（提交会触发 NEED_APPROVAL）。
  bool get anyBelowMinPrice => _lines.any((l) => l.belowMinPrice);

  CartLine? lineOf(String goodsCode, int unitLevel) {
    for (final l in _lines) {
      if (l.goodsCode == goodsCode && l.unitLevel == unitLevel) return l;
    }
    return null;
  }

  /// 当前销售单位可填上限：同商品其他单位已选数量统一折算成基本单位扣除。
  ///
  /// 编辑当前单位时不扣自身，避免已有数量被重复占用；库存脱敏时保留
  /// 原单位库存行为（通常为 null，不伪造 0），最终仍由服务端验库存。
  double? maxQtyFor(GoodsItem goods, GoodsUnit unit) {
    final baseAvailable = goods.baseAvailableQty;
    final convert = unit.convertQty ?? 1;
    if (baseAvailable == null ||
        !baseAvailable.isFinite ||
        !convert.isFinite ||
        convert <= 0) {
      return unit.availableQty;
    }
    var otherBaseQty = 0.0;
    for (final line in _lines) {
      if (line.goodsCode == goods.goodsCode &&
          line.unitLevel != unit.unitLevel) {
        otherBaseQty += line.qty * line.convertQty;
      }
    }
    // 创建即锁库：编辑时商品接口返回的可用量已扣掉本单，必须把原单
    // 各明细的基本单位占用加回，与服务端「可用 + 本单已占用」一致。
    final ownBaseQty = editing ? (_editOwnBaseQty[goods.goodsCode] ?? 0) : 0;
    final max = (baseAvailable + ownBaseQty - otherBaseQty) / convert;
    // 数量与换算率来自十进制字段，抹平 double 乘除产生的尾数误差。
    final normalized = (max * 1000000000).round() / 1000000000;
    return normalized < 0 ? 0 : normalized;
  }

  /// 待恢复的草稿明细（resumeFromDraft 后由选品页在真实商品数据上重放）。
  List<DraftDetail>? get resumeDetails => _resumeDetails;

  List<DraftDetail> takeResumeDetails() {
    final d = _resumeDetails ?? const [];
    _resumeDetails = null;
    return d;
  }

  // ---------- 会话生命周期 ----------

  /// 修改原单：与 [startCopy] 同构地进入选品/确认流程，但提交走 update
  /// 编辑原单（订单号固定），而不是新建。明细在选品页重新取价、验单位
  /// 与库存；改单草稿不落盘，避免冷启动恢复把编辑草稿当成新单。
  void startEdit(OrderDetail order, {String? warehouse}) {
    if (order.partialAmounts || order.details.isEmpty) {
      throw ArgumentError('当前订单明细不可完整修改');
    }
    _clientRequestId = uuidV4();
    _customerCode = order.customerCode;
    _customerName = order.customerName;
    _customerLevel = null;
    _warehouse = warehouse;
    _deliveryType = order.deliveryType == 'SELF_PICKUP'
        ? 'SELF_PICKUP'
        : 'DELIVERY';
    _remark = order.remark ?? '';
    _editOwnBaseQty.clear();
    for (final line in order.details) {
      final baseQty = line.baseQty ?? line.qty * (line.convertQty ?? 1);
      if (baseQty.isFinite && baseQty > 0) {
        _editOwnBaseQty.update(
          line.goodsCode,
          (value) => value + baseQty,
          ifAbsent: () => baseQty,
        );
      }
    }
    _resumeDetails = List<DraftDetail>.unmodifiable(
      order.details.map(
        (line) => DraftDetail(
          goodsCode: line.goodsCode,
          unitLevel: line.unitLevel,
          qty: line.qty,
        ),
      ),
    );
    _lines.clear();
    _editOrderKey = order.orderNo;
    notifyListeners();
  }

  /// 新开单：生成新的幂等键并清空上次购物车（回到选客户页换客户即重开）。
  void start({
    required String customerCode,
    required String customerName,
    String? customerLevel,
    String? warehouse,
    String? draftClientRequestId,
    List<DraftDetail>? initialDetails,
  }) {
    _clientRequestId = draftClientRequestId ?? uuidV4();
    _customerCode = customerCode;
    _customerName = customerName;
    _customerLevel = customerLevel;
    _warehouse = warehouse;
    _deliveryType = 'DELIVERY';
    _remark = '';
    _resumeDetails = initialDetails == null
        ? null
        : List<DraftDetail>.unmodifiable(initialDetails);
    _lines.clear();
    _editOrderKey = null;
    _editOwnBaseQty.clear();
    _persistDraft();
    notifyListeners();
  }

  /// 复制真实订单为新草稿：生成全新幂等键，不复用原单键。
  /// 明细在选品页重新取价、验单位与库存，不使用原单价直接提交。
  void startCopy(OrderDetail order, {String? warehouse}) {
    if (order.partialAmounts || order.details.isEmpty) {
      throw ArgumentError('当前订单明细不可完整复制');
    }
    _clientRequestId = uuidV4();
    _customerCode = order.customerCode;
    _customerName = order.customerName;
    _customerLevel = null;
    _warehouse = warehouse;
    _deliveryType = order.deliveryType == 'SELF_PICKUP'
        ? 'SELF_PICKUP'
        : 'DELIVERY';
    _remark = order.remark ?? '';
    _resumeDetails = List<DraftDetail>.unmodifiable(
      order.details.map(
        (line) => DraftDetail(
          goodsCode: line.goodsCode,
          unitLevel: line.unitLevel,
          qty: line.qty,
        ),
      ),
    );
    _lines.clear();
    _editOrderKey = null;
    _editOwnBaseQty.clear();
    _persistDraft();
    notifyListeners();
  }

  /// 从持久化草稿恢复：保留幂等键与已填信息；购物车明细由选品页
  /// 重放（[takeResumeDetails]），避免把不可售商品直接塞进购物车。
  void resumeFromDraft(OrderDraft draft) {
    _clientRequestId = draft.clientRequestId;
    _customerCode = draft.customerCode;
    _customerName = draft.customerName;
    _customerLevel = null;
    _warehouse = null;
    _deliveryType = draft.deliveryType;
    _remark = draft.remark;
    _resumeDetails = List<DraftDetail>.unmodifiable(draft.details);
    _lines.clear();
    _editOrderKey = null;
    _editOwnBaseQty.clear();
    notifyListeners();
  }

  /// 提交成功（或确认服务端已收到同键订单）后清空会话与草稿。
  Future<void> complete() async {
    _clientRequestId = null;
    _customerCode = null;
    _customerName = null;
    _customerLevel = null;
    _warehouse = null;
    _deliveryType = 'DELIVERY';
    _remark = '';
    _resumeDetails = null;
    _lines.clear();
    _editOrderKey = null;
    _editOwnBaseQty.clear();
    await _store.clear();
    notifyListeners();
  }

  // ---------- 购物车操作 ----------

  /// 加购：同商品同单位合并数量；仅改本地状态，提交时统一发送。
  /// 无权威定价（price=null，脱敏）的单位拒绝入车：服务端同样拒绝。
  void add(GoodsItem goods, GoodsUnit unit, double qty) {
    if (unit.price == null || qty <= 0) return;
    final existing = lineOf(goods.goodsCode, unit.unitLevel);
    if (existing != null) {
      existing.qty += qty;
    } else {
      _lines.add(CartLine.fromUnit(goods, unit, qty));
    }
    _persistDraft();
    notifyListeners();
  }

  /// 直接设置数量（含草稿恢复、规格面板步进）；<=0 移除该行。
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

  void setDeliveryType(String value) {
    if (value != 'DELIVERY' && value != 'SELF_PICKUP') return;
    if (_deliveryType == value) return;
    _deliveryType = value;
    _persistDraft();
    notifyListeners();
  }

  void setRemark(String value) {
    if (_remark == value) return;
    _remark = value;
    _persistDraft();
    notifyListeners();
  }

  /// 提交载荷（数量单位即服务端销售单位）。
  List<Map<String, dynamic>> get createDetails => _lines
      .map(
        (l) => {
          'goodsCode': l.goodsCode,
          'unitLevel': l.unitLevel,
          'qty': l.qty,
        },
      )
      .toList(growable: false);

  // ---------- 草稿 ----------

  void _persistDraft() {
    // 编辑模式不落盘：草稿是「新开单」的恢复入口，冷启动把编辑草稿
    // 恢复成新单会把原单改单误当成创建。
    if (editing) return;
    final rid = _clientRequestId;
    final code = _customerCode;
    if (rid == null || code == null) return;
    final draft = OrderDraft(
      clientRequestId: rid,
      customerCode: code,
      customerName: _customerName ?? '',
      deliveryType: _deliveryType,
      remark: _remark,
      details: _lines.isEmpty && _resumeDetails != null
          ? List<DraftDetail>.unmodifiable(_resumeDetails!)
          : _lines
                .map(
                  (l) => DraftDetail(
                    goodsCode: l.goodsCode,
                    unitLevel: l.unitLevel,
                    qty: l.qty,
                  ),
                )
                .toList(growable: false),
      updatedAt: DateTime.now().toIso8601String(),
    );
    unawaited(_store.save(draft));
  }
}
