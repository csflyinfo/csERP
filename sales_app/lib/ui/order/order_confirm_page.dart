import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/customer_detail.dart';
import '../../models/order.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/customer_service.dart';
import '../../services/order_service.dart';
import '../../state/order_session.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 确认单页（原型 11 确认订单 + 提交）。
///
/// 提交走真实接口 /sales/app/order/create：幂等键 clientRequestId 固定
/// 为会话键，弱网失败重试同键不双单；请求体价格/金额被服务端忽略，
/// 权威核算与锁库在服务端完成。NEED_APPROVAL（HTTP 400）弹出主管
/// 授权框，账号密码仅当次内存传递（不入草稿/日志），授权成功后用
/// 相同 clientRequestId 原样重放。失败不跳成功页。
class OrderConfirmPage extends StatefulWidget {
  final OrderService? orderService;
  final CustomerService? customerService;

  const OrderConfirmPage({super.key, this.orderService, this.customerService});

  @override
  State<OrderConfirmPage> createState() => _OrderConfirmPageState();
}

class _OrderConfirmPageState extends State<OrderConfirmPage> {
  late final OrderService _orderService =
      widget.orderService ?? OrderService.instance;
  late final CustomerService _customerService =
      widget.customerService ?? CustomerService.instance;

  final OrderSession _session = OrderSession.instance;
  final _remarkCtrl = TextEditingController();

  CustomerDetail? _detail;
  bool _detailLoading = true;
  String? _detailError;

  bool _busy = false;
  String? _error;
  bool _requestConflict = false;

  @override
  void initState() {
    super.initState();
    _remarkCtrl.text = _session.remark;
    _loadDetail();
  }

  @override
  void dispose() {
    _remarkCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDetail() async {
    final code = _session.customerCode;
    if (code == null) return;
    setState(() {
      _detailLoading = true;
      _detailError = null;
    });
    try {
      final detail = await _customerService.detail(code);
      if (!mounted) return;
      setState(() => _detail = detail);
    } catch (e) {
      if (!mounted) return;
      setState(() => _detailError = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _detailLoading = false);
    }
  }

  // ---------- 提交 ----------

  Future<void> _submit() async {
    if (_busy || !_session.active) return;
    final need = await _create(account: null, password: null);
    if (need == null || !mounted) return;
    // NEED_APPROVAL：弹主管授权框；账号密码仅当次内存，取消则放弃提交
    final creds = await showDialog<_ApprovalCreds>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ApprovalDialog(need: need),
    );
    if (creds == null || !mounted) return;
    final need2 = await _create(
      account: creds.account,
      password: creds.password,
    );
    if (need2 == null || !mounted) return;
    // 授权后仍要求授权（罕见）：结束，不循环弹窗
    setState(() => _error = need2.message);
    toast(context, need2.message, error: true);
  }

  /// 单次提交。返回非 null 表示需要主管授权；普通失败写入 _error。
  /// 编辑模式（改单）走 /sales/app/order/update 编辑原单，不走 create。
  Future<ApprovalNeed?> _create({String? account, String? password}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final editing = _session.editing;
      final orderKey = _session.editOrderKey;
      final details = _session.createDetails;
      final result = editing
          ? await _orderService.update(
              clientRequestId: _session.clientRequestId!,
              orderId: orderKey!,
              customerCode: _session.customerCode!,
              deliveryType: _session.deliveryType,
              remark: _session.remark,
              details: details,
              approverAccount: account,
              approverPassword: password,
            )
          : await _orderService.create(
              clientRequestId: _session.clientRequestId!,
              customerCode: _session.customerCode!,
              deliveryType: _session.deliveryType,
              remark: _session.remark,
              details: details,
              approverAccount: account,
              approverPassword: password,
            );
      // 提交成功：清空会话与草稿（幂等键使命完成）
      await _session.complete();
      if (!mounted) return null;
      if (editing) {
        // 改单成功：回到原单详情，以真实服务端结果刷新状态与动作
        context.go('/orders/$orderKey');
      } else {
        context.push('/order/done', extra: result);
      }
      return null;
    } on DioException catch (e) {
      final need = parseApprovalNeed(e);
      if (mounted) setState(() => _busy = false);
      if (need != null) return need;
      if (mounted) _handleFailure(ApiService.friendlyError(e));
      return null;
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        _handleFailure(ApiService.friendlyError(e));
      }
      return null;
    }
  }

  void _handleFailure(String message) {
    // 内容冲突只说明该幂等键已对应另一份载荷，可能是处理中或已完成，
    // 不能推断订单成功。保留草稿并引导查询，绝不能误清草稿或伪报成功。
    if (message.contains('请求内容不一致')) {
      setState(() {
        _requestConflict = true;
        _error =
            '该草稿的幂等键已用于不同请求内容，不代表订单已提交成功。'
            '请先在「我的单据」核对；确认未生成后，再放弃草稿并重新开单。';
      });
      return;
    }
    setState(() => _error = message);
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
              title: _session.editing ? '确认修改' : '确认订单',
              onBack: () => context.pop(),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_requestConflict) {
      return Column(
        children: [
          const SizedBox(height: 70),
          const AppEmptyView(
            '幂等键请求内容冲突\n草稿已保留，请先核对真实单据',
            icon: Icons.error_outline,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              _error ?? '',
              textAlign: TextAlign.center,
              style: SalesText.t3,
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: 300,
            child: Row(
              children: [
                Expanded(
                  child: AppButton(
                    '返回开单',
                    kind: AppButtonKind.line,
                    onPressed: () => context.go('/order'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AppButton(
                    '查看我的单据',
                    onPressed: () => context.push('/orders'),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }
    if (!_session.active) {
      return Column(
        children: [
          const SizedBox(height: 90),
          const AppEmptyView(
            '未开始开单\n请先选择客户并选品',
            icon: Icons.shopping_cart_outlined,
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: 170,
            child: AppButton(
              '去选品',
              kind: AppButtonKind.line,
              onPressed: () => context.go('/order/goods'),
            ),
          ),
        ],
      );
    }
    if (_session.lineCount == 0) {
      return Column(
        children: [
          const SizedBox(height: 90),
          const AppEmptyView(
            '购物车是空的\n请先到选品页添加商品',
            icon: Icons.remove_shopping_cart_outlined,
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: 170,
            child: AppButton(
              '去选品',
              kind: AppButtonKind.line,
              onPressed: () => context.pop(),
            ),
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: _session,
      builder: (context, _) {
        return Column(
          children: [
            Expanded(
              child: ListView(
                key: const Key('order-confirm-scroll'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
                children: [
                  if (_session.editing) _buildEditingBanner(),
                  _buildCustomerCard(),
                  AppSectionTitle('商品明细 · ${_session.lineCount} 项'),
                  _buildLinesCard(),
                  if (_session.anyBelowMinPrice) _buildLowPriceWarn(),
                  const AppSectionTitle('配送方式'),
                  _buildDeliveryCard(),
                  const AppSectionTitle('结算信息'),
                  _buildSettleCard(),
                  const AppSectionTitle('备注'),
                  _buildRemark(),
                  _buildAmountCard(),
                  if (_error != null) _buildErrorBanner(),
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      _session.editing
                          ? '修改保存后按新数量重新占用库存；已有出库或审核中的订单不允许修改。'
                          : '提交后立即锁定库存。订单需内勤审核后才生成发货单。',
                      style: SalesText.t4,
                    ),
                  ),
                ],
              ),
            ),
            _buildActionBar(),
          ],
        );
      },
    );
  }

  Widget _buildEditingBanner() {
    return Container(
      key: const Key('order-confirm-editing-banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: SalesColors.amberSoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '正在修改订单 ${_session.editOrderKey ?? ''}：保存后按新数量重新占用库存，'
        '配送方式、客户与仓库保持不变。',
        style: SalesText.t4.copyWith(color: const Color(0xFF8A5D0C)),
      ),
    );
  }

  Widget _buildCustomerCard() {
    return AppCard.p12(
      key: const Key('order-confirm-customer'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  _session.customerName ?? '',
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t1,
                ),
              ),
              if (_session.customerLevel != null) ...[
                const SizedBox(width: 6),
                AppBadge(_session.customerLevel!, kind: BadgeKind.violet),
              ],
            ],
          ),
          const SizedBox(height: 6),
          if (_detailLoading)
            const Text('正在加载信用/账期…', style: SalesText.t4)
          else if (_detailError != null)
            Row(
              children: [
                Expanded(child: Text(_detailError!, style: SalesText.t4)),
                TextButton(
                  key: const Key('order-confirm-detail-retry'),
                  onPressed: _loadDetail,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: SalesColors.brand,
                  ),
                  child: const Text('重试'),
                ),
              ],
            )
          else
            Text(_customerMetaLine(), style: SalesText.t4),
          const Divider(height: 22, color: SalesColors.line2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _session.deliveryType == 'SELF_PICKUP' ? '提货仓' : '收货地址',
                style: SalesText.t4,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _deliveryLine(),
                  style: SalesText.t3.copyWith(fontSize: 12),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _customerMetaLine() {
    final d = _detail;
    final parts = <String>[_session.customerCode ?? ''];
    if (d != null) {
      final credit = d.availableCredit;
      parts.add(
        credit == null ? '可用信用 —' : '可用信用 ¥${formatMoneyCompact(credit)}',
      );
      final summary = settlementSummary(
        settlementType: d.settlementType,
        termType: d.termType,
        termDays: d.termDays,
      );
      parts.add(summary.isEmpty ? '账期 —' : summary);
    } else {
      parts.add('信用/账期 —');
    }
    return parts.join(' · ');
  }

  String _deliveryLine() {
    if (_session.deliveryType == 'SELF_PICKUP') {
      final wh = _session.warehouse ?? AuthService.instance.warehouseName;
      return '$wh · 提货时间以仓库通知为准';
    }
    final detail = _detail;
    if (detail != null) {
      // 地址簿已由服务端按默认地址、排序号排列，与订单详情保持同一回退口径。
      for (final address in detail.addresses) {
        final fullAddress = [
          address.province,
          address.city,
          address.district,
          address.detailAddress,
        ].where((part) => part != null && part.trim().isNotEmpty).join();
        if (fullAddress.isNotEmpty) return fullAddress;
      }
    }
    final addr = detail?.shippingAddress;
    final fallback = detail?.addressDetail;
    if (addr != null && addr.isNotEmpty) return addr;
    if (fallback != null && fallback.isNotEmpty) return fallback;
    return '—';
  }

  Widget _buildLinesCard() {
    final lines = _session.lines;
    return AppCard.p12(
      margin: const EdgeInsets.only(top: 2),
      child: Column(
        children: [
          for (var i = 0; i < lines.length; i++)
            _lineRow(lines[i], showDivider: i < lines.length - 1),
        ],
      ),
    );
  }

  Widget _lineRow(CartLine l, {required bool showDivider}) {
    return Container(
      key: Key('order-confirm-line-${l.goodsCode}@${l.unitLevel}'),
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: showDivider
            ? const Border(bottom: BorderSide(color: SalesColors.line2))
            : null,
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: SalesColors.brandSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: Text(
                l.goodsName.isEmpty ? '品' : l.goodsName.characters.first,
                style: const TextStyle(
                  fontSize: 14,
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
                  l.goodsName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t2,
                ),
                const SizedBox(height: 4),
                Text(
                  l.price == null
                      ? '—'
                      : '¥${formatMoneyCompact(l.price!)} × ${formatQty(l.qty)} ${l.unitName}',
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
          Text(
            l.lineAmount == null ? '—' : formatMoneyCompact(l.lineAmount!),
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: SalesColors.ink,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLowPriceWarn() {
    final line = _session.lines.firstWhere((l) => l.belowMinPrice);
    return AppCard.p12(
      key: const Key('order-confirm-low-price'),
      backgroundColor: const Color(0xFFFDF6E4),
      borderColor: const Color(0xFFF3D9AE),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('⚠️', style: TextStyle(fontSize: 14)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${line.goodsName} 成交价低于最低售价（¥${formatMoneyCompact(line.minPrice!)}），提交需主管授权。',
              style: SalesText.t3.copyWith(
                color: const Color(0xFF8A5D0C),
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeliveryCard() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _deliverySeg('DELIVERY', '物流配送'),
            const SizedBox(width: 10),
            _deliverySeg('SELF_PICKUP', '客户自提'),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            _session.deliveryType == 'SELF_PICKUP'
                ? '客户按仓库通知时间到仓提货，无需生成派单。'
                : '生成发货单后进入派单池，由调度分配司机并按路线送达。',
            style: SalesText.t4,
          ),
        ),
      ],
    );
  }

  Widget _deliverySeg(String value, String label) {
    final selected = _session.deliveryType == value;
    return Expanded(
      child: InkWell(
        key: Key('order-confirm-delivery-$value'),
        onTap: () => _session.setDeliveryType(value),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            color: selected ? SalesColors.brandSoft : SalesColors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? SalesColors.brand : SalesColors.line,
            ),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? SalesColors.brand : SalesColors.ink2,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettleCard() {
    final d = _detail;
    final wh = _session.warehouse ?? AuthService.instance.warehouseName;
    final user = AuthService.instance.current;
    final salesman = user == null
        ? '—'
        : '${user.displayName} ${user.employeeCode}';
    return AppCard.p12(
      child: Column(
        children: [
          _kvRow(
            '结算方式',
            d == null
                ? '—'
                : settlementSummary(
                    settlementType: d.settlementType,
                    termType: d.termType,
                    termDays: d.termDays,
                  ),
          ),
          _kvRow('发货仓库', wh.isEmpty ? '—' : wh),
          _kvRow('业务员', salesman),
        ],
      ),
    );
  }

  Widget _kvRow(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Text(k, style: SalesText.t4),
          const Spacer(),
          Flexible(
            child: Text(
              v.isEmpty ? '—' : v,
              textAlign: TextAlign.right,
              style: SalesText.t3.copyWith(fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRemark() {
    return Container(
      decoration: BoxDecoration(
        color: SalesColors.surface,
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
        border: Border.all(color: SalesColors.line),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: TextField(
        key: const Key('order-confirm-remark'),
        controller: _remarkCtrl,
        maxLines: 2,
        minLines: 2,
        onChanged: _session.setRemark,
        style: const TextStyle(fontSize: 14, color: SalesColors.ink),
        decoration: const InputDecoration(
          hintText: '给内勤或司机的备注（选填）',
          hintStyle: TextStyle(fontSize: 14, color: SalesColors.placeholder),
          border: InputBorder.none,
        ),
      ),
    );
  }

  Widget _buildErrorBanner() {
    return Container(
      key: const Key('order-confirm-error'),
      margin: const EdgeInsets.only(top: 12),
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
          // 重试同键提交：幂等键固定，弱网失败重试不会双单
          TextButton(
            key: const Key('order-confirm-retry'),
            onPressed: _submit,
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

  Widget _buildAmountCard() {
    final amount = _session.totalAmount;
    return AppCard.p12(
      child: Column(
        children: [
          _kvRow('商品金额', amount == null ? '¥—' : formatMoneySymbol(amount)),
          // 当前订单接口没有优惠字段，不能展示一行伪造的固定优惠金额。
          const Divider(height: 16, color: SalesColors.line2),
          _kvRow('含税合计', amount == null ? '¥—' : formatMoneySymbol(amount)),
        ],
      ),
    );
  }

  Widget _buildActionBar() {
    final amount = _session.totalAmount;
    final canSubmit = amount != null && !_busy;
    return Container(
      key: const Key('order-confirm-actionbar'),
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
                Text('合计', style: SalesText.t4),
                const SizedBox(height: 2),
                Text(
                  amount == null ? '¥—' : formatMoneySymbol(amount),
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.4,
                    color: SalesColors.ink,
                  ),
                  key: const Key('order-confirm-total'),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 128,
            child: AppButton(
              _session.editing ? '提交修改' : '提交订单',
              height: 44,
              busy: _busy,
              onPressed: canSubmit ? _submit : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// 主管授权账号/密码（仅当次内存，关闭即丢弃）。
class _ApprovalCreds {
  final String account;
  final String password;

  const _ApprovalCreds({required this.account, required this.password});
}

class _ApprovalDialog extends StatefulWidget {
  final ApprovalNeed need;

  const _ApprovalDialog({required this.need});

  @override
  State<_ApprovalDialog> createState() => _ApprovalDialogState();
}

class _ApprovalDialogState extends State<_ApprovalDialog> {
  final _accountCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _errorShown = false;

  @override
  void dispose() {
    // 密码仅当次内存：关闭即清空，不写日志/草稿/持久化
    _passwordCtrl.dispose();
    _accountCtrl.dispose();
    super.dispose();
  }

  void _confirm() {
    final account = _accountCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (account.isEmpty || password.isEmpty) {
      setState(() => _errorShown = true);
      return;
    }
    Navigator.pop(
      context,
      _ApprovalCreds(account: account, password: password),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('order-approval-dialog'),
      title: const Text('需要主管授权'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.need.message, style: SalesText.t3),
          const SizedBox(height: 14),
          TextField(
            key: const Key('order-approval-account'),
            controller: _accountCtrl,
            style: const TextStyle(fontSize: 14),
            decoration: const InputDecoration(
              labelText: '主管账号',
              hintText: '请输入授权账号',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('order-approval-password'),
            controller: _passwordCtrl,
            obscureText: true,
            style: const TextStyle(fontSize: 14),
            onSubmitted: (_) => _confirm(),
            decoration: const InputDecoration(
              labelText: '主管密码',
              hintText: '请输入授权密码',
              border: OutlineInputBorder(),
            ),
          ),
          if (_errorShown) ...[
            const SizedBox(height: 8),
            const Text(
              '账号与密码均必填',
              style: TextStyle(fontSize: 12, color: SalesColors.red),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          key: const Key('order-approval-cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('order-approval-confirm'),
          onPressed: _confirm,
          child: const Text('授权提交'),
        ),
      ],
    );
  }
}
