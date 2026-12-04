import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../models/order.dart';
import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/native_device_service.dart';
import '../../services/order_service.dart';
import '../../state/order_session.dart';
import '../../theme/sales_theme.dart';
import '../../utils/date_text.dart';
import '../../utils/document_share_text.dart';
import '../../utils/money.dart';
import '../../utils/uuid.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 订单详情（原型 14）：真实进度、订单信息、商品与后端允许动作。
class OrderDetailPage extends StatefulWidget {
  final String orderKey;
  final OrderService? service;
  final NativeDeviceService? deviceService;

  const OrderDetailPage({
    super.key,
    required this.orderKey,
    this.service,
    this.deviceService,
  });

  @override
  State<OrderDetailPage> createState() => _OrderDetailPageState();
}

class _OrderDetailPageState extends State<OrderDetailPage> {
  late final OrderService _service = widget.service ?? OrderService.instance;
  late final NativeDeviceService _device =
      widget.deviceService ?? NativeDeviceService.instance;
  OrderDetail? _detail;
  bool _loading = true;
  String? _error;
  bool _busy = false;

  /// 撤销的幂等键：每次成功刷新详情后重置，避免同一键被不同订单复用。
  String? _cancelRequestId;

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
    _cancelRequestId = null;
    try {
      final result = await _service.detail(widget.orderKey);
      if (!mounted) return;
      setState(() => _detail = result);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _back() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      context.go('/home');
    }
  }

  Future<void> _copyOrderNo() async {
    final orderNo = _detail?.orderNo ?? widget.orderKey;
    await Clipboard.setData(ClipboardData(text: orderNo));
    if (mounted) toast(context, '订单号已复制');
  }

  Future<void> _shareOrder(OrderDetail detail) async {
    try {
      await _device.shareText(
        text: orderShareText(detail),
        subject: '销售订单 ${detail.orderNo}',
      );
    } catch (e) {
      if (mounted) {
        toast(context, ApiService.friendlyError(e), error: true);
      }
    }
  }

  void _showShareSheet() {
    final detail = _detail;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('order-share-copy-no'),
              leading: const Icon(Icons.copy_outlined),
              title: const Text('复制订单号'),
              onTap: () {
                Navigator.pop(sheetContext);
                _copyOrderNo();
              },
            ),
            ListTile(
              key: const Key('order-share-system'),
              enabled: detail != null,
              leading: const Icon(Icons.ios_share),
              title: const Text('分享订单给客户'),
              subtitle: detail == null ? const Text('订单详情加载后可分享') : null,
              onTap: detail == null
                  ? null
                  : () {
                      Navigator.pop(sheetContext);
                      _shareOrder(detail);
                    },
            ),
          ],
        ),
      ),
    );
  }

  void _copyOrder(OrderDetail detail) {
    try {
      OrderSession.instance.startCopy(
        detail,
        warehouse: AuthService.instance.warehouseName,
      );
      context.push('/order/goods');
    } on ArgumentError catch (e) {
      toast(context, e.message?.toString() ?? '当前订单不可复制', error: true);
    }
  }

  /// 修改原单：进入现有选品/确认流程，但会话处于编辑模式，
  /// 确认页提交走 /sales/app/order/update，编辑的是原单而不是新建。
  void _startEdit(OrderDetail detail) {
    try {
      OrderSession.instance.startEdit(
        detail,
        warehouse: AuthService.instance.warehouseName,
      );
      context.push('/order/goods');
    } on ArgumentError catch (e) {
      toast(context, e.message?.toString() ?? '当前订单不可修改', error: true);
    }
  }

  /// 撤销订单：二次确认后以固定幂等键调真实关闭接口，成功用服务端
  /// 结果刷新详情（状态变已关闭、动作全禁）；失败只提示，不伪成功。
  Future<void> _cancelOrder(OrderDetail detail) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        key: const Key('order-cancel-dialog'),
        title: const Text('撤销订单'),
        content: Text(
          '确认撤销订单 ${detail.orderNo}？撤销后未出库部分的库存占用将立即释放，不可恢复。',
          style: SalesText.t3,
        ),
        actions: [
          TextButton(
            key: const Key('order-cancel-dismiss'),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('再想想'),
          ),
          FilledButton(
            key: const Key('order-cancel-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: SalesColors.red,
              foregroundColor: SalesColors.surface,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认撤销'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final result = await _service.close(
        clientRequestId: _cancelRequestId ??= uuidV4(),
        orderId: detail.orderNo,
      );
      if (!mounted) return;
      if (result.success) {
        toast(context, '订单已撤销');
        // 成功同样复位 busy：动作栏按钮的加载圈必须停，页面仍停留
        setState(() => _busy = false);
        await _load();
      } else {
        setState(() => _busy = false);
        toast(
          context,
          result.statusText.isEmpty ? '撤销失败' : result.statusText,
          error: true,
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      toast(context, ApiService.friendlyError(e), error: true);
    }
  }

  /// 改撤底部弹层：按 allowedActions 分别启用「修改订单 / 撤销订单」。
  void _showChangeSheet(OrderDetail detail) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SalesColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 14, bottom: 4),
              child: Text('订单操作', style: SalesText.t1),
            ),
            ListTile(
              key: const Key('order-change-edit'),
              leading: const Icon(
                Icons.edit_outlined,
                color: SalesColors.brand,
              ),
              title: const Text('修改订单', style: SalesText.t2),
              subtitle: detail.action('EDIT')?.enabled == true
                  ? null
                  : Text(
                      detail.action('EDIT')?.reason ?? '',
                      style: SalesText.t4,
                    ),
              enabled: detail.action('EDIT')?.enabled == true,
              onTap: detail.action('EDIT')?.enabled == true
                  ? () {
                      Navigator.pop(context);
                      _startEdit(detail);
                    }
                  : null,
            ),
            const Divider(height: 1, color: SalesColors.line2),
            ListTile(
              key: const Key('order-change-cancel'),
              leading: const Icon(Icons.block_outlined, color: SalesColors.red),
              title: const Text('撤销订单', style: SalesText.t2),
              subtitle: detail.action('CANCEL')?.enabled == true
                  ? null
                  : Text(
                      detail.action('CANCEL')?.reason ?? '',
                      style: SalesText.t4,
                    ),
              enabled: detail.action('CANCEL')?.enabled == true,
              onTap: detail.action('CANCEL')?.enabled == true
                  ? () {
                      Navigator.pop(context);
                      _cancelOrder(detail);
                    }
                  : null,
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    return Scaffold(
      backgroundColor: SalesColors.bg,
      bottomNavigationBar: detail == null || _loading
          ? null
          : _buildActionBar(detail),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: detail?.orderNo ?? widget.orderKey,
              onBack: _back,
              trailing: IconButton(
                key: const Key('order-detail-copy-no'),
                tooltip: '复制单号或分享订单',
                onPressed: _showShareSheet,
                icon: const Icon(
                  Icons.ios_share,
                  size: 19,
                  color: SalesColors.ink,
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

  Widget _buildBody(OrderDetail? detail) {
    if (_loading && detail == null) return const AppLoadingView();
    if (_error != null && detail == null) {
      return AppErrorView(message: _error!, onRetry: _load);
    }
    if (detail == null) {
      return const AppEmptyView(
        '订单不存在或当前账号不可见',
        icon: Icons.receipt_long_outlined,
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      color: SalesColors.brand,
      child: ListView(
        key: const Key('order-detail-scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: SalesColors.redSoft,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '刷新失败：$_error',
                style: SalesText.t4.copyWith(color: SalesColors.red),
              ),
            ),
          _buildHeader(detail),
          const AppSectionTitle('状态时间线'),
          _buildTimeline(detail),
          const AppSectionTitle('订单信息'),
          _buildInfo(detail),
          const AppSectionTitle('商品明细'),
          _buildDetails(detail),
        ],
      ),
    );
  }

  Widget _buildHeader(OrderDetail detail) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: AppCard(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppBadge(
                    detail.progressText.isEmpty
                        ? detail.progressCode
                        : detail.progressText,
                    kind: _badgeKind(detail.progressCode),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    detail.progressDescription.isEmpty
                        ? detail.progressText
                        : detail.progressDescription,
                    style: SalesText.t2.copyWith(fontSize: 15),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  detail.partialAmounts ? '可见含税金额' : '含税合计',
                  style: SalesText.t4,
                ),
                const SizedBox(height: 4),
                Text(
                  detail.amount == null
                      ? '¥—'
                      : formatMoneySymbol(detail.amount!),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: SalesColors.ink,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTimeline(OrderDetail detail) {
    if (detail.timeline.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16),
        child: AppCard.p12(
          margin: EdgeInsets.zero,
          child: AppEmptyView('暂无履约时间线'),
        ),
      );
    }
    // 后端按业务发生顺序返回，原型展示为当前/最近节点在上。
    final events = detail.timeline.reversed.toList(growable: false);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            for (var i = 0; i < events.length; i++)
              _TimelineRow(
                event: events[i],
                showConnector: i < events.length - 1,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfo(OrderDetail detail) {
    final salesman = [
      detail.salesman,
      detail.salesmanCode,
    ].where((part) => part.isNotEmpty).join(' ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: AppCard.p12(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            _kv('客户', detail.customerName),
            _kv('配送方式', detail.deliveryText),
            _kv('收货地址', detail.address),
            _kv('发货仓库', detail.warehouse),
            _kv('业务员', salesman),
            _kv('备注', detail.remark ?? ''),
          ],
        ),
      ),
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 72, child: Text(label, style: SalesText.t4)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value.isEmpty ? '—' : value,
              textAlign: TextAlign.right,
              style: SalesText.t3.copyWith(fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDetails(OrderDetail detail) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          if (detail.partialAmounts)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: SalesColors.amberSoft,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Text(
                '当前数据权限仅展示部分商品及可见金额，不能据此复制完整原单。',
                style: TextStyle(fontSize: 11.5, color: Color(0xFF8A5D0C)),
              ),
            ),
          AppCard.p12(
            margin: EdgeInsets.zero,
            child: detail.details.isEmpty
                ? const AppEmptyView('暂无可查看的商品明细')
                : Column(
                    children: [
                      for (var i = 0; i < detail.details.length; i++)
                        _detailLine(
                          detail.details[i],
                          showDivider: i < detail.details.length - 1,
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _detailLine(OrderDetailLine line, {required bool showDivider}) {
    final price = line.price == null ? '¥—' : formatMoneySymbol(line.price!);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: showDivider
            ? const Border(bottom: BorderSide(color: SalesColors.line2))
            : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: SalesColors.brandSoft,
              borderRadius: BorderRadius.circular(11),
            ),
            child: const Icon(
              Icons.inventory_2_outlined,
              size: 20,
              color: SalesColors.brand,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(line.goodsName, style: SalesText.t2),
                const SizedBox(height: 4),
                Text(
                  '$price × ${formatQty(line.qty)} ${line.unitName}'
                  '${line.remark?.isNotEmpty ?? false ? ' · ${line.remark}' : ''}',
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            line.amount == null ? '—' : formatMoney(line.amount!),
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: SalesColors.ink,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget? _buildActionBar(OrderDetail detail) {
    final copy = detail.action('COPY');
    final change = detail.action('CHANGE_OR_CANCEL');
    if (copy == null && change == null) return null;
    final canCopy =
        copy?.enabled == true &&
        !detail.partialAmounts &&
        detail.details.isNotEmpty;
    final copyReason = detail.partialAmounts
        ? '仅展示部分商品，不能完整复制原单'
        : detail.details.isEmpty
        ? '没有可复制的商品明细'
        : copy?.reason ?? '';
    final changeEnabled = change?.enabled == true;
    final changeReason = change?.reason ?? '';
    final reason = !canCopy && copyReason.isNotEmpty
        ? copyReason
        : changeReason;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 9, 16, 10),
        decoration: const BoxDecoration(
          color: SalesColors.surface,
          border: Border(top: BorderSide(color: SalesColors.line)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (reason.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Text(
                  reason,
                  textAlign: TextAlign.center,
                  style: SalesText.t4,
                ),
              ),
            Row(
              children: [
                if (copy != null)
                  Expanded(
                    child: AppButton(
                      '复制开单',
                      key: const Key('order-detail-copy'),
                      kind: AppButtonKind.line,
                      busy: _busy,
                      onPressed: canCopy ? () => _copyOrder(detail) : null,
                    ),
                  ),
                if (copy != null && change != null) const SizedBox(width: 10),
                if (change != null)
                  Expanded(
                    child: Tooltip(
                      message: changeReason,
                      child: AppButton(
                        '申请改撤',
                        key: const Key('order-detail-change'),
                        busy: _busy,
                        onPressed: changeEnabled && !_busy
                            ? () => _showChangeSheet(detail)
                            : null,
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

  BadgeKind _badgeKind(String code) => switch (code) {
    'PENDING' => BadgeKind.amber,
    'SIGNED' => BadgeKind.green,
    'PARTIAL_REJECT' => BadgeKind.amber,
    'REJECTED' || 'CANCELLED' => BadgeKind.gray,
    'DELIVERING' => BadgeKind.violet,
    _ => BadgeKind.blue,
  };
}

class _TimelineRow extends StatelessWidget {
  final OrderTimelineEvent event;
  final bool showConnector;

  const _TimelineRow({required this.event, required this.showConnector});

  @override
  Widget build(BuildContext context) {
    final current = event.state == 'CURRENT';
    final done = event.state == 'DONE';
    final color = current
        ? SalesColors.brand
        : done
        ? SalesColors.green
        : SalesColors.ink3;
    final time = formatTimelineTime(event.time);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 18,
            child: Column(
              children: [
                const SizedBox(height: 5),
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: current ? color : SalesColors.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: color, width: 2),
                  ),
                ),
                if (showConnector)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      margin: const EdgeInsets.symmetric(vertical: 3),
                      color: SalesColors.line,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: showConnector ? 18 : 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    event.title,
                    style: SalesText.t2.copyWith(
                      color: current ? SalesColors.brand : SalesColors.ink,
                      fontWeight: current ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  if (time.isNotEmpty || event.subtitle.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (time.isNotEmpty) time,
                        event.subtitle,
                      ].where((part) => part.isNotEmpty).join(' · '),
                      style: SalesText.t4.copyWith(
                        color: current ? SalesColors.ink2 : SalesColors.ink3,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
