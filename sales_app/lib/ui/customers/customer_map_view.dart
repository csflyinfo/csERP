import 'package:flutter/material.dart';
import '../../models/customer.dart';
import '../../services/api_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_states.dart';

/// 原型轻量门店分布图：底图是自绘网格，图钉只按真实经纬度投影。
/// 它不是导航地图；路线导航通过 [onNavigate] 交给系统地图应用。
class CustomerMapView extends StatefulWidget {
  final Future<CustomerPageData> Function() loader;
  final ValueChanged<CustomerListItem> onDetail;
  final ValueChanged<CustomerListItem> onOrder;
  final ValueChanged<CustomerListItem> onNavigate;
  final ValueChanged<CustomerListItem> onAddVisit;
  final ValueChanged<CustomerPageData>? onData;

  const CustomerMapView({
    super.key,
    required this.loader,
    required this.onDetail,
    required this.onOrder,
    required this.onNavigate,
    required this.onAddVisit,
    this.onData,
  });

  @override
  State<CustomerMapView> createState() => _CustomerMapViewState();
}

class _CustomerMapViewState extends State<CustomerMapView> {
  final TransformationController _transform = TransformationController();
  CustomerPageData? _data;
  CustomerListItem? _selected;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _selected = null;
    });
    try {
      final data = await widget.loader();
      if (!mounted) return;
      setState(() => _data = data);
      widget.onData?.call(data);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = ApiService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _zoom(double factor) {
    final current = _transform.value.clone();
    final scale = current.getMaxScaleOnAxis();
    if ((factor > 1 && scale >= 3) || (factor < 1 && scale <= 0.8)) return;
    current.multiply(Matrix4.diagonal3Values(factor, factor, 1));
    _transform.value = current;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const AppLoadingView(message: '加载真实门店坐标…');
    if (_error != null) {
      return AppErrorView(message: _error!, onRetry: _load);
    }
    final data = _data;
    if (data == null) return const SizedBox.shrink();
    final located = data.records.where(_validLocation).toList(growable: false);
    final unlocated = data.summary.unlocated;
    return Stack(
      key: const Key('customer-map'),
      children: [
        Positioned.fill(
          child: located.isEmpty
              ? const AppEmptyView(
                  '当前筛选下没有已定位门店\n可回到列表查看客户档案',
                  icon: Icons.location_off_outlined,
                )
              : LayoutBuilder(
                  builder: (context, constraints) => InteractiveViewer(
                    transformationController: _transform,
                    minScale: 0.8,
                    maxScale: 3,
                    panEnabled: true,
                    scaleEnabled: true,
                    child: SizedBox(
                      width: constraints.maxWidth,
                      height: constraints.maxHeight,
                      child: CustomPaint(
                        painter: _MapCanvasPainter(),
                        child: Stack(
                          children: [
                            for (final customer in located)
                              _pin(customer, located, constraints.biggest),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        Positioned(
          top: 10,
          left: 12,
          right: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: const Color(0xF2FFFFFF),
              borderRadius: BorderRadius.circular(11),
              boxShadow: const [
                BoxShadow(color: Color(0x121E2A44), blurRadius: 10),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '显示 ${located.length} 家门店${unlocated > 0 ? ' · $unlocated 家未定位未显示' : ''}',
                  key: const Key('customer-map-stat'),
                  style: SalesText.t3,
                ),
                const SizedBox(height: 5),
                const Row(
                  children: [
                    _Legend(SalesColors.brand, '未拜访'),
                    SizedBox(width: 10),
                    _Legend(SalesColors.green, '已拜访'),
                    SizedBox(width: 10),
                    _Legend(SalesColors.red, '已下单'),
                  ],
                ),
              ],
            ),
          ),
        ),
        Positioned(
          right: 12,
          top: 94,
          child: Column(
            children: [
              _mapButton(Icons.add, '放大地图', () => _zoom(1.25)),
              const SizedBox(height: 6),
              _mapButton(Icons.remove, '缩小地图', () => _zoom(0.8)),
              const SizedBox(height: 6),
              _mapButton(Icons.center_focus_strong, '显示全部门店', () {
                _transform.value = Matrix4.identity();
              }),
            ],
          ),
        ),
        if (_selected != null)
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: _CustomerMapCard(
              customer: _selected!,
              onClose: () => setState(() => _selected = null),
              onDetail: () => widget.onDetail(_selected!),
              onOrder: () => widget.onOrder(_selected!),
              onNavigate: () => widget.onNavigate(_selected!),
              onAddVisit: () => widget.onAddVisit(_selected!),
            ),
          ),
      ],
    );
  }

  static bool _validLocation(CustomerListItem c) {
    final lng = c.longitude;
    final lat = c.latitude;
    return c.hasLocation &&
        lng != null &&
        lat != null &&
        lng.isFinite &&
        lat.isFinite &&
        lng >= -180 &&
        lng <= 180 &&
        lat >= -90 &&
        lat <= 90;
  }

  Widget _pin(
    CustomerListItem customer,
    List<CustomerListItem> all,
    Size size,
  ) {
    final lngs = all.map((c) => c.longitude!).toList();
    final lats = all.map((c) => c.latitude!).toList();
    var minLng = lngs.reduce((a, b) => a < b ? a : b);
    var maxLng = lngs.reduce((a, b) => a > b ? a : b);
    var minLat = lats.reduce((a, b) => a < b ? a : b);
    var maxLat = lats.reduce((a, b) => a > b ? a : b);
    if (maxLng - minLng < 0.002) {
      minLng -= 0.001;
      maxLng += 0.001;
    }
    if (maxLat - minLat < 0.002) {
      minLat -= 0.001;
      maxLat += 0.001;
    }
    final horizontalSpace = (size.width - 96).clamp(1.0, double.infinity);
    final verticalSpace = (size.height - 220).clamp(80.0, double.infinity);
    final x =
        42 +
        (customer.longitude! - minLng) / (maxLng - minLng) * horizontalSpace;
    final y =
        82 + (maxLat - customer.latitude!) / (maxLat - minLat) * verticalSpace;
    final color = customer.todayOrdered
        ? SalesColors.red
        : customer.visitedToday
        ? SalesColors.green
        : SalesColors.brand;
    final selected = _selected?.customerCode == customer.customerCode;
    return Positioned(
      left: x - 18,
      top: y - 30,
      width: 36,
      height: 44,
      child: GestureDetector(
        key: Key('customer-map-pin-${customer.customerCode}'),
        onTap: () => setState(() => _selected = customer),
        behavior: HitTestBehavior.opaque,
        child: Column(
          children: [
            Icon(
              Icons.location_on,
              size: selected ? 38 : 32,
              color: color,
              shadows: const [Shadow(color: Color(0x33000000), blurRadius: 4)],
            ),
            if (selected)
              Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
          ],
        ),
      ),
    );
  }

  Widget _mapButton(IconData icon, String tooltip, VoidCallback onTap) {
    return Material(
      color: const Color(0xF2FFFFFF),
      borderRadius: BorderRadius.circular(10),
      child: IconButton(
        onPressed: onTap,
        tooltip: tooltip,
        icon: Icon(icon, size: 19, color: SalesColors.ink2),
      ),
    );
  }
}

class _CustomerMapCard extends StatelessWidget {
  final CustomerListItem customer;
  final VoidCallback onClose;
  final VoidCallback onDetail;
  final VoidCallback onOrder;
  final VoidCallback onNavigate;
  final VoidCallback onAddVisit;

  const _CustomerMapCard({
    required this.customer,
    required this.onClose,
    required this.onDetail,
    required this.onOrder,
    required this.onNavigate,
    required this.onAddVisit,
  });

  @override
  Widget build(BuildContext context) {
    final address =
        customer.shippingAddress ?? customer.addressDetail ?? '地址未维护';
    return Material(
      color: SalesColors.surface,
      borderRadius: BorderRadius.circular(16),
      elevation: 8,
      child: Padding(
        padding: const EdgeInsets.all(13),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    customer.customerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SalesText.lg,
                  ),
                ),
                if (customer.customerLevel != null)
                  AppBadge.violet(customer.customerLevel!),
                IconButton(
                  onPressed: onClose,
                  icon: const Icon(Icons.close, size: 18),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            Text(
              address,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: SalesText.t4,
            ),
            const SizedBox(height: 5),
            Text(
              '${customer.contactName ?? '联系人未维护'} · ${customer.mobile ?? '电话未维护'}',
              style: SalesText.t4,
            ),
            const SizedBox(height: 5),
            Text(
              '最近下单 ${customer.lastOrderDate ?? '暂无'} · 本月 ${customer.monthOrderAmount == null ? '—' : formatMoneyCompactSymbol(customer.monthOrderAmount!)}'
              ' · 欠款 ${customer.arBalance == null ? '—' : formatMoneyCompactSymbol(customer.arBalance!)}',
              style: SalesText.t4,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _action('导航', Icons.navigation_outlined, onNavigate),
                ),
                Expanded(
                  child: _action(
                    '加入拜访',
                    Icons.event_available_outlined,
                    onAddVisit,
                  ),
                ),
                Expanded(child: _action('详情', Icons.person_outline, onDetail)),
                Expanded(child: _action('开单', Icons.add, onOrder)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _action(String label, IconData icon, VoidCallback onTap) {
    return InkWell(
      key: Key('customer-map-action-$label'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Column(
          children: [
            Icon(icon, size: 19, color: SalesColors.brand),
            const SizedBox(height: 3),
            Text(label, style: const TextStyle(fontSize: 11.5)),
          ],
        ),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  final Color color;
  final String label;
  const _Legend(this.color, this.label);

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 4),
      Text(label, style: SalesText.t4),
    ],
  );
}

class _MapCanvasPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFEEF1EC),
    );
    final block = Paint()..color = const Color(0xFFE2E6DF);
    final road = Paint()..color = const Color(0xFFF9FAF7);
    final roadLine = Paint()
      ..color = const Color(0xFFD6DDD4)
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 96) {
      for (var y = 0.0; y < size.height; y += 92) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x + 8, y + 8, 63, 54),
            const Radius.circular(6),
          ),
          block,
        );
      }
    }
    for (var x = size.width * 0.32; x < size.width; x += size.width * 0.36) {
      canvas.drawRect(Rect.fromLTWH(x, 0, 15, size.height), road);
      canvas.drawLine(Offset(x + 7, 0), Offset(x + 7, size.height), roadLine);
    }
    for (var y = size.height * 0.35; y < size.height; y += size.height * 0.34) {
      canvas.drawRect(Rect.fromLTWH(0, y, size.width, 16), road);
      canvas.drawLine(Offset(0, y + 8), Offset(size.width, y + 8), roadLine);
    }
    canvas.drawRect(
      Rect.fromLTWH(0, size.height * 0.87, size.width, size.height * 0.13),
      Paint()..color = const Color(0xFFD9EBF3),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
