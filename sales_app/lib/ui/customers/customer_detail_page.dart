import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/customer_detail.dart';
import '../../models/order.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/customer_service.dart';
import '../../services/goods_service.dart';
import '../../services/native_device_service.dart';
import '../../state/order_session.dart';
import '../../theme/sales_theme.dart';
import '../return/return_list_page.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 客户 360（原型 06 客户 360），数据全部来自真实接口
/// POST /sales/app/customer/detail，不复制原型静态数据。
///
/// 金额字段无字段权限时服务端脱敏为 null，一律显示「—」，绝不当作 0。
/// 电话与导航调用 Android 系统能力；常购再买只预填商品和单位，
/// 进入选品后仍重新取价、校验可售单位与库存，历史均价不参与本次定价。
class CustomerDetailPage extends StatefulWidget {
  final String customerCode;
  final String? customerName;
  final CustomerService? service;
  final GoodsService? goodsService;
  final NativeDeviceService? devices;

  const CustomerDetailPage({
    super.key,
    required this.customerCode,
    this.customerName,
    this.service,
    this.goodsService,
    this.devices,
  });

  @override
  State<CustomerDetailPage> createState() => _CustomerDetailPageState();
}

class _CustomerDetailPageState extends State<CustomerDetailPage> {
  late final CustomerService _service =
      widget.service ?? CustomerService.instance;
  late final GoodsService _goodsService =
      widget.goodsService ?? GoodsService.instance;
  late final NativeDeviceService _devices =
      widget.devices ?? NativeDeviceService.instance;

  CustomerDetail? _detail;
  bool _loading = true;
  String? _error;
  String? _rebuyingGoodsCode;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await _service.detail(widget.customerCode);
      if (!mounted) return;
      setState(() => _detail = detail);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _dial(CustomerDetail detail) async {
    final phone = detail.mobile?.trim() ?? '';
    if (phone.isEmpty) {
      toast(context, '该客户未维护联系电话或当前账号无权查看');
      return;
    }
    try {
      await _devices.dial(phone);
    } catch (e) {
      if (mounted) toast(context, _deviceError(e));
    }
  }

  Future<void> _navigate(CustomerDetail detail) async {
    final latitude = detail.latitude;
    final longitude = detail.longitude;
    if (latitude == null ||
        longitude == null ||
        !latitude.isFinite ||
        !longitude.isFinite ||
        (latitude == 0 && longitude == 0)) {
      toast(context, '该客户未维护有效门店坐标，可点击纠错补充');
      return;
    }
    try {
      await _devices.openMapNavigation(
        latitude: latitude,
        longitude: longitude,
        label: detail.customerName,
      );
    } catch (e) {
      if (mounted) toast(context, _deviceError(e));
    }
  }

  String _deviceError(Object error) {
    if (error is DeviceCapabilityUnavailable) return error.message;
    if (error is FormatException) return error.message;
    return ApiService.friendlyError(error);
  }

  void _correct(CustomerDetail detail) {
    context.push(
      '/customer-change/${Uri.encodeComponent(detail.customerCode)}'
      '?customerName=${Uri.encodeComponent(detail.customerName)}',
    );
  }

  void _checkin(CustomerDetail detail) {
    context.push(
      '/visit/checkin'
      '?customerCode=${Uri.encodeComponent(detail.customerCode)}'
      '&customerName=${Uri.encodeComponent(detail.customerName)}',
    );
  }

  Future<void> _rebuy(CustomerDetail detail, FrequentGoods favorite) async {
    if (_rebuyingGoodsCode != null) return;
    setState(() => _rebuyingGoodsCode = favorite.goodsCode);
    try {
      final page = await _goodsService.page(
        pageNo: 1,
        pageSize: 20,
        customerCode: detail.customerCode,
        keyword: favorite.goodsCode,
      );
      final matches = page.records
          .where((item) => item.goodsCode == favorite.goodsCode)
          .toList(growable: false);
      if (matches.length != 1) {
        throw const FormatException('未找到该常购商品，请进入开单重新选择');
      }
      final goods = matches.single;
      final expectedUnit = favorite.unitName?.trim() ?? '';
      final unit = expectedUnit.isEmpty
          ? goods.mainUnit
          : goods.units
                .where((item) => item.unitName == expectedUnit)
                .firstOrNull;
      if (unit == null || !unit.canOrder) {
        throw const FormatException('该商品常购单位当前不可下单，请进入开单重新选择');
      }
      final minimum = unit.minOrderQty;
      final quantity = minimum != null && minimum > 0 ? minimum : 1.0;
      OrderSession.instance.start(
        customerCode: detail.customerCode,
        customerName: detail.customerName,
        customerLevel: detail.customerLevel,
        warehouse: AuthService.instance.warehouseName,
        initialDetails: [
          DraftDetail(
            goodsCode: goods.goodsCode,
            unitLevel: unit.unitLevel,
            qty: quantity,
          ),
        ],
      );
      if (mounted) await context.push('/order/goods');
    } catch (e) {
      if (mounted) toast(context, ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _rebuyingGoodsCode = null);
    }
  }

  Future<void> _showMore() async {
    final destination = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: SalesColors.surface,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('customer-more-visits'),
              leading: const Icon(Icons.fact_check_outlined),
              title: const Text('拜访记录'),
              onTap: () => Navigator.of(sheetContext).pop('/visit/records'),
            ),
            ListTile(
              key: const Key('customer-more-changes'),
              leading: const Icon(Icons.manage_accounts_outlined),
              title: const Text('档案变更进度'),
              onTap: () =>
                  Navigator.of(sheetContext).pop('/customer-change/list'),
            ),
            ListTile(
              key: const Key('customer-more-applications'),
              leading: const Icon(Icons.playlist_add_check_outlined),
              title: const Text('拓店申请进度'),
              onTap: () => Navigator.of(sheetContext).pop('/customer-applies'),
            ),
          ],
        ),
      ),
    );
    if (destination != null && mounted) await context.push(destination);
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: _title(detail),
              onBack: () => context.pop(),
              trailing: IconButton(
                key: const Key('customer-detail-more'),
                onPressed: _showMore,
                icon: const Icon(
                  Icons.more_horiz,
                  size: 20,
                  color: SalesColors.ink2,
                ),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
            ),
            Expanded(child: _buildBody(detail)),
          ],
        ),
      ),
    );
  }

  String _title(CustomerDetail? detail) {
    final name = detail?.customerName ?? widget.customerName;
    return name == null || name.isEmpty ? '客户详情' : name;
  }

  Widget _buildBody(CustomerDetail? detail) {
    if (_loading && detail == null) {
      return const Padding(
        padding: EdgeInsets.only(top: 150),
        child: AppLoadingView(message: '加载客户详情…'),
      );
    }
    if (_error != null && detail == null) {
      return AppErrorView(message: _error!, onRetry: _load);
    }
    if (detail == null) return const SizedBox.shrink();
    return RefreshIndicator(
      onRefresh: _load,
      color: SalesColors.brand,
      child: ListView(
        key: const Key('customer-detail-scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 26),
        children: [
          if (_error != null) _errorBanner(),
          _buildHeaderCard(detail),
          _buildAccountCard(detail),
          _buildQuickActions(detail),
          const AppSectionTitle('常购商品'),
          _buildFrequentGoods(detail),
          const AppSectionTitle('最近往来'),
          _buildRecentActivities(detail),
        ],
      ),
    );
  }

  Widget _errorBanner() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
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
          TextButton(onPressed: _load, child: const Text('重试')),
        ],
      ),
    );
  }

  // ---------- 头部卡（原型：大号头像 + 名称/级别 + 编码·片区·业务员） ----------

  Widget _buildHeaderCard(CustomerDetail d) {
    final subtitleParts = [
      d.customerCode,
      if (d.territory != null) d.territory!,
      if (d.salesman != null) d.salesman!,
      if (d.mobile != null) d.mobile!,
    ];
    return AppCard.p12(
      key: const Key('customer-detail-header'),
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  gradient: SalesTheme.brandGradient,
                  borderRadius: BorderRadius.circular(19),
                ),
                alignment: Alignment.center,
                child: Text(
                  _avatar(d.customerName),
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            d.customerName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SalesText.lg,
                          ),
                        ),
                        if (d.customerLevel != null) ...[
                          const SizedBox(width: 6),
                          AppBadge.violet(d.customerLevel!),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitleParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t4,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _actionButton(
                  '电话${d.mobile != null ? ' ${_maskPhone(d.mobile!)}' : ' —'}',
                  key: 'customer-call',
                  onPressed: () => _dial(d),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _actionButton(
                  '导航',
                  key: 'customer-navigate',
                  onPressed: () => _navigate(d),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _actionButton(
                  '纠错',
                  key: 'customer-correct',
                  onPressed: () => _correct(d),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _actionButton(
    String label, {
    required String key,
    required VoidCallback onPressed,
  }) {
    return OutlinedButton(
      key: Key(key),
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(32),
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        side: const BorderSide(color: SalesColors.btnLineBorder),
        foregroundColor: SalesColors.ink,
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
      ),
      child: Text(label),
    );
  }

  // ---------- 应收/逾期/信用/预收卡 ----------

  Widget _buildAccountCard(CustomerDetail d) {
    return AppCard(
      key: const Key('customer-detail-account'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('应收余额', style: SalesText.t4),
                    const SizedBox(height: 6),
                    _amountText(
                      d.arBalance,
                      key: 'customer-ar-balance',
                      style: SalesText.xl,
                      color: d.arBalance == null
                          ? SalesColors.ink3
                          : (d.arBalance! > 0
                                ? SalesColors.red
                                : SalesColors.green),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Text('其中逾期', style: SalesText.t4),
                  const SizedBox(height: 6),
                  _amountText(
                    d.overdueAmount,
                    key: 'customer-overdue',
                    style: SalesText.t2,
                    color: d.overdueAmount == null
                        ? SalesColors.ink3
                        : (d.overdueAmount! > 0
                              ? SalesColors.red
                              : SalesColors.ink2),
                  ),
                ],
              ),
            ],
          ),
          Container(
            height: 1,
            margin: const EdgeInsets.symmetric(vertical: 14),
            color: SalesColors.line,
          ),
          Row(
            children: [
              const Text('信用额度', style: SalesText.t3),
              const SizedBox(width: 4),
              Text(
                d.creditLimit == null ? '—' : _moneyCompact(d.creditLimit!),
                style: _creditNumStyle,
              ),
              const Spacer(),
              const Text('可用', style: SalesText.t3),
              const SizedBox(width: 4),
              Text(
                d.availableCredit == null
                    ? '—'
                    : _moneyCompact(d.availableCredit!, symbol: true),
                style: _creditNumStyle,
              ),
            ],
          ),
          _creditBar(_creditUsedRatio(d)),
          const SizedBox(height: 10),
          Row(
            children: [
              Text(_settlementLine(d), style: SalesText.t4),
              const Spacer(),
              AppBadge.gray(
                d.advanceBalance == null
                    ? '预收 —'
                    : '预收 ${_moneyCompact(d.advanceBalance!, symbol: true)}',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _amountText(
    double? value, {
    required String key,
    required TextStyle style,
    required Color color,
  }) {
    return Text(
      value == null ? '—' : _money(value, symbol: true),
      key: Key(key),
      style: style.copyWith(
        color: color,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }

  /// 授信使用率：可用=额度-应收，优先用「可用」计算；无 VIEW_CREDIT_LIMIT
  /// 权限（creditLimit 被脱敏）或未设正数授信时返回 null（不渲染填充条，
  /// 只留空轨道，绝不臆造使用比例）。
  double? _creditUsedRatio(CustomerDetail d) {
    final limit = d.creditLimit;
    if (limit == null || limit <= 0) return null;
    final used = d.availableCredit != null
        ? (limit - d.availableCredit!)
        : d.arBalance;
    if (used == null || used <= 0) return null;
    return used / limit;
  }

  Widget _creditBar(double? usedRatio) {
    return Container(
      height: 6,
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF2F7),
        borderRadius: BorderRadius.circular(3),
      ),
      child: usedRatio == null
          ? null
          : FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: usedRatio.clamp(0.0, 1.0),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  gradient: const LinearGradient(
                    colors: [Color(0xFFF3B14A), Color(0xFFE08A12)],
                  ),
                ),
              ),
            ),
    );
  }

  String _settlementLine(CustomerDetail d) {
    final summary = settlementSummary(
      settlementType: d.settlementType,
      termType: d.termType,
      termDays: d.termDays,
    );
    return summary.isEmpty ? '账期 —' : summary;
  }

  // ---------- 快捷操作 ----------

  /// 开单、收款、退货和拜访均进入各自真实业务流程。
  Widget _buildQuickActions(CustomerDetail d) {
    return AppCard.p12(
      key: const Key('customer-quick-actions'),
      child: Row(
        children: [
          _quickItem(
            '开单',
            Icons.add,
            SalesColors.green,
            SalesColors.greenSoft,
            'customer-quick-order',
            onTap: () {
              // 启动开单会话：clientRequestId 稳定生成并落草稿，
              // 进选品页；返回本页时会话未提交则开单 Tab 有草稿入口。
              OrderSession.instance.start(
                customerCode: d.customerCode,
                customerName: d.customerName,
                customerLevel: d.customerLevel,
                warehouse: AuthService.instance.warehouseName,
              );
              context.push('/order/goods');
            },
          ),
          _quickItem(
            '收款',
            Icons.payments_outlined,
            const Color(0xFFB8780C),
            SalesColors.amberSoft,
            'customer-quick-receipt',
            onTap: () => context.push(
              '/receivables/${Uri.encodeComponent(d.customerCode)}',
              extra: d.customerName,
            ),
          ),
          _quickItem(
            '退货',
            Icons.undo,
            SalesColors.red,
            SalesColors.redSoft,
            'customer-quick-return',
            onTap: () => context.push(
              '/returns',
              extra: ReturnEntryCustomer(
                customerCode: d.customerCode,
                customerName: d.customerName,
                customerLevel: d.customerLevel,
              ),
            ),
          ),
          _quickItem(
            '拜访',
            Icons.place_outlined,
            SalesColors.violet,
            SalesColors.violetSoft,
            'customer-quick-visit',
            onTap: () => _checkin(d),
          ),
        ],
      ),
    );
  }

  Widget _quickItem(
    String label,
    IconData icon,
    Color fg,
    Color bg,
    String key, {
    VoidCallback? onTap,
  }) {
    return Expanded(
      child: Opacity(
        opacity: onTap == null ? 0.45 : 1,
        child: InkWell(
          key: Key(key),
          onTap: onTap, // null=禁用：切片未实现，见 _buildQuickActions 注释
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(icon, size: 20, color: fg),
                ),
                const SizedBox(height: 7),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: SalesColors.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------- 常购商品 ----------

  Widget _buildFrequentGoods(CustomerDetail d) {
    if (d.frequentGoods.isEmpty) {
      return const AppCard.p12(
        child: AppEmptyView(
          '近 90 天暂无购买记录',
          icon: Icons.shopping_basket_outlined,
        ),
      );
    }
    return AppCard.p12(
      child: Column(
        children: [
          for (var i = 0; i < d.frequentGoods.length; i++)
            _goodsRow(
              d,
              d.frequentGoods[i],
              showDivider: i < d.frequentGoods.length - 1,
            ),
        ],
      ),
    );
  }

  Widget _goodsRow(
    CustomerDetail detail,
    FrequentGoods g, {
    required bool showDivider,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: showDivider
            ? const Border(bottom: BorderSide(color: SalesColors.line2))
            : null,
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: const Color(0xFFF3F5F9),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: SalesColors.line2),
            ),
            alignment: Alignment.center,
            child: Text(
              _goodsAvatar(g.goodsName),
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: SalesColors.ink2,
              ),
            ),
          ),
          const SizedBox(width: 12),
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
                const SizedBox(height: 4),
                Text(
                  _goodsSummary(g),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          OutlinedButton(
            key: Key('customer-rebuy-${g.goodsCode}'),
            onPressed: _rebuyingGoodsCode == null
                ? () => _rebuy(detail, g)
                : null,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(52, 28),
              padding: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              side: const BorderSide(color: SalesColors.btnLineBorder),
              foregroundColor: SalesColors.brand,
              textStyle: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
            child: _rebuyingGoodsCode == g.goodsCode
                ? const SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(strokeWidth: 1.8),
                  )
                : const Text('再买'),
          ),
        ],
      ),
    );
  }

  String _goodsSummary(FrequentGoods g) {
    final qty = g.totalQty == null ? '—' : _qty(g.totalQty!);
    final unit = g.unitName ?? '';
    final avg = g.averagePrice == null
        ? '均价 —'
        : '均价 ${_money(g.averagePrice!, symbol: true)}';
    return '近 90 天购 $qty $unit · $avg';
  }

  // ---------- 最近往来（原型：销售订单/现金收款/销售退货混合列表） ----------

  /// 订单、收款、退货三条真实查询合并，按登记时间倒序，最多 5 条。
  /// 金额无权限时服务端脱敏为 null，一律显示「—」。
  Widget _buildRecentActivities(CustomerDetail d) {
    final activities = _mergeActivities(d);
    if (activities.isEmpty) {
      return const AppCard.p12(
        child: AppEmptyView('暂无往来单据', icon: Icons.receipt_long_outlined),
      );
    }
    return AppCard.p12(
      child: Column(
        children: [
          for (var i = 0; i < activities.length; i++)
            _activityRow(activities[i], showDivider: i < activities.length - 1),
        ],
      ),
    );
  }

  List<_RecentActivity> _mergeActivities(CustomerDetail d) {
    final items = <_RecentActivity>[
      for (final o in d.recentOrders) _RecentActivity.order(o),
      for (final r in d.recentReceipts) _RecentActivity.receipt(r),
      for (final r in d.recentReturns) _RecentActivity.return_(r),
    ];
    items.sort((a, b) => b.sortKey.compareTo(a.sortKey));
    return items.take(5).toList(growable: false);
  }

  Widget _activityRow(_RecentActivity a, {required bool showDivider}) {
    final key = 'customer-recent-${a.kind.keyWord}-${a.no}';
    return InkWell(
      key: Key(key),
      onTap: () {
        switch (a.kind) {
          case _ActivityKind.order:
            context.push('/orders/${Uri.encodeComponent(a.no)}');
          case _ActivityKind.receipt:
            // 原型收款行进「收款记录」列表（本人+当前仓，含凭证详情）
            context.push('/receipts');
          case _ActivityKind.return_:
            context.push('/return/${Uri.encodeComponent(a.no)}');
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          border: showDivider
              ? const Border(bottom: BorderSide(color: SalesColors.line2))
              : null,
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: const Color(0xFFF3F5F9),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: SalesColors.line2),
              ),
              child: Icon(a.kind.icon, size: 18, color: SalesColors.ink2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          a.no,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SalesText.t2,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        a.amount == null
                            ? '—'
                            : _money(a.amount!, symbol: true),
                        style: SalesText.t4.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    a.summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SalesText.t4,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- 小工具 ----------

  static const TextStyle _creditNumStyle = TextStyle(
    fontWeight: FontWeight.w700,
    fontFeatures: [FontFeature.tabularFigures()],
    fontSize: 12.5,
    color: SalesColors.ink,
  );

  /// 整数金额不带小数点（原型「信用额度 30,000」「预收 ¥0」）。
  static String _moneyCompact(num value, {bool symbol = false}) {
    final text = _money(value, symbol: symbol);
    return text.endsWith('.00') ? text.substring(0, text.length - 3) : text;
  }

  static String _avatar(String name) {
    if (name.isEmpty) return '客';
    return String.fromCharCodes(name.runes.take(1));
  }

  static String _goodsAvatar(String name) {
    if (name.isEmpty) return '商';
    return String.fromCharCodes(name.runes.take(1));
  }

  static String _maskPhone(String mobile) {
    if (mobile.length != 11) return mobile;
    return '${mobile.substring(0, 3)}****${mobile.substring(7)}';
  }

  static String _qty(num value) {
    if (value == value.roundToDouble()) return value.toInt().toString();
    return value.toStringAsFixed(2);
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

// ---------- 最近往来行（订单/收款/退货统一行模型） ----------

enum _ActivityKind {
  order('order', Icons.receipt_long_outlined),
  receipt('receipt', Icons.payments_outlined),
  return_('return', Icons.undo);

  const _ActivityKind(this.keyWord, this.icon);
  final String keyWord;
  final IconData icon;
}

class _RecentActivity {
  final _ActivityKind kind;
  final String no;
  final double? amount;
  final String summary;
  final String sortKey;

  const _RecentActivity({
    required this.kind,
    required this.no,
    required this.amount,
    required this.summary,
    required this.sortKey,
  });

  factory _RecentActivity.order(RecentOrder o) {
    final parts = [
      _short(o.billDate, o.createdAt),
      o.statusText,
      o.outboundStatus ?? '',
      o.deliveryText,
    ].where((p) => p.isNotEmpty);
    return _RecentActivity(
      kind: _ActivityKind.order,
      no: o.orderNo,
      amount: o.amount,
      summary: parts.join(' · '),
      sortKey: o.createdAt ?? o.billDate ?? '',
    );
  }

  factory _RecentActivity.receipt(RecentReceipt r) {
    final parts = [
      _short(r.receiptDate, r.createdAt),
      r.paymentMethodText,
      r.statusText,
    ].where((p) => p.isNotEmpty);
    return _RecentActivity(
      kind: _ActivityKind.receipt,
      no: r.receiptNo,
      amount: r.amount,
      summary: parts.join(' · '),
      sortKey: r.createdAt ?? r.receiptDate ?? '',
    );
  }

  factory _RecentActivity.return_(RecentReturn r) {
    final parts = [
      _short(null, r.createdAt),
      r.statusText,
    ].where((p) => p.isNotEmpty);
    return _RecentActivity(
      kind: _ActivityKind.return_,
      no: r.applyNo,
      amount: r.amount,
      summary: parts.join(' · '),
      sortKey: r.createdAt ?? '',
    );
  }

  static String _short(String? billDate, String? createdAt) {
    if (billDate != null && billDate.length >= 10) {
      return billDate.substring(5, 10);
    }
    if (createdAt != null && createdAt.length >= 10) {
      return createdAt.substring(5, 10);
    }
    return billDate ?? createdAt ?? '';
  }
}
