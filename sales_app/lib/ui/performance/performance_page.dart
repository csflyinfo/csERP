import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../models/performance.dart';
import '../../services/api_service.dart';
import '../../services/performance_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';

/// 业绩 Tab（原型 28 我的业绩）。
///
/// 严格还原原型布局：期间分段器（本月/上月/本季/本年）→ 蓝色净销售卡（含环比）
/// → 三口径明细 6 格 → 近 6 个月订单额自绘柱状图（CustomPaint，无第三方图表依赖）
/// → 客户 Top 5 → 商品 Top 5 → 口径说明。
///
/// 数据全部来自 `POST /sales/app/performance/summary` 真实接口（SalesAppPerformance
/// Controller/Service）：订单按审核业务日期、签收按签收日且拒收不计、退货按实际入库
/// 日期、净销售=签收−退货允许负、回款按核销日期、应收为当前快照；环比在上一期为 0
/// 时后端返回 null，页面显示「环比 —」；金额被字段权限脱敏为 null 时显示「¥—」。
class PerformancePage extends StatefulWidget {
  final PerformanceService? service;

  const PerformancePage({super.key, this.service});

  @override
  State<PerformancePage> createState() => _PerformancePageState();
}

class _PerformancePageState extends State<PerformancePage> {
  late final PerformanceService _service =
      widget.service ?? PerformanceService.instance;

  String _period = PerformancePeriod.month;
  PerformanceSummary? _summary;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _service.summary(period: _period);
      if (!mounted) return;
      setState(() {
        _summary = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ApiService.friendlyError(e);
        _loading = false;
      });
    }
  }

  void _select(String period) {
    if (period == _period) return;
    _period = period;
    _fetch();
  }

  void _showCaliberHelp() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('口径说明'),
        content: const Text(
          '订单额按订单业务日期归属；签收销售额按签收日期，拒收不计；'
          '退货金额按实际入库日期，跨期退货扣当期不回溯；拒收不再重复扣减。',
          style: TextStyle(fontSize: 13.5, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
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
              title: '我的业绩',
              trailing: IconButton(
                key: const Key('performance-caliber-help'),
                onPressed: _showCaliberHelp,
                icon: const Icon(
                  Icons.info_outline,
                  size: 18,
                  color: SalesColors.ink2,
                ),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _fetch,
                color: SalesColors.brand,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 26),
                  children: [
                    _buildSegmented(),
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 80),
                        child: AppLoadingView(),
                      )
                    else if (_error != null)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: AppErrorView(message: _error!, onRetry: _fetch),
                      )
                    else ...[
                      _buildHeroCard(),
                      const AppSectionTitle('三口径明细'),
                      _buildTiles(),
                      const AppSectionTitle('近 6 个月订单额'),
                      _buildTrendCard(),
                      const AppSectionTitle('客户 Top 5'),
                      _buildCustomerTop(),
                      const AppSectionTitle('商品 Top 5'),
                      _buildGoodsTop(),
                      _buildCaliberNote(),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============ 期间分段器（原型 .seg） ============

  Widget _buildSegmented() {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: const Color(0xFFEFF1F5),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Row(
          children: [
            for (final option in PerformancePeriod.options)
              Expanded(
                child: GestureDetector(
                  key: Key('performance-period-${option.value}'),
                  onTap: () => _select(option.value),
                  child: Container(
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: option.value == _period
                          ? Colors.white
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(9),
                      boxShadow: option.value == _period
                          ? const [
                              BoxShadow(
                                color: Color(0x1F101830),
                                blurRadius: 3,
                                offset: Offset(0, 1),
                              ),
                            ]
                          : null,
                    ),
                    child: Text(
                      option.label,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: option.value == _period
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: option.value == _period
                            ? SalesColors.ink
                            : SalesColors.ink2,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ============ 蓝色净销售卡（原型 .card.blue） ============

  Widget _buildHeroCard() {
    final s = _summary;
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: SalesTheme.blueCardGradient,
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
        boxShadow: [
          BoxShadow(
            color: SalesColors.brandDark.withValues(alpha: 0.55),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '净销售额',
            style: TextStyle(fontSize: 11.5, color: Color(0x9EFFFFFF)),
          ),
          const SizedBox(height: 6),
          Text(
            _money(s?.netSales),
            key: const Key('performance-net-sales'),
            style: const TextStyle(
              fontSize: 31,
              fontWeight: FontWeight.w700,
              letterSpacing: -1.1,
              height: 1.08,
              color: Colors.white,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  '签收 ${_money(s?.signedSales)} − 退货 ${_money(s?.returnAmount)}',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: Color(0x9EFFFFFF),
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              _buildGrowthBadge(s?.growthRate),
            ],
          ),
        ],
      ),
    );
  }

  /// 环比徽标：上期为 0 时后端返回 null → 「环比 —」；正增长白底、负增长红底。
  Widget _buildGrowthBadge(double? growthRate) {
    final String text;
    final Color bg;
    if (growthRate == null) {
      text = '环比 —';
      bg = const Color(0x2EFFFFFF);
    } else {
      final pct = (growthRate * 100).toStringAsFixed(1);
      text = '环比 ${growthRate >= 0 ? '+' : ''}$pct%';
      bg = growthRate >= 0 ? const Color(0x2EFFFFFF) : const Color(0x52DC3B43);
    }
    return Container(
      key: const Key('performance-growth-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: Colors.white,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  // ============ 三口径明细 6 格（原型 .grid2 .tile） ============

  Widget _buildTiles() {
    final s = _summary;
    return Column(
      children: [
        Row(
          children: [
            _tile('订单额', _compact(s?.orderAmount), '按订单业务日期'),
            const SizedBox(width: 8),
            _tile('签收销售额', _compact(s?.signedSales), '拒收已排除'),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _tile(
              '退货金额',
              _returnCompact(s?.returnAmount),
              '按实际入库日期',
              valueColor: SalesColors.red,
            ),
            const SizedBox(width: 8),
            _tile('净销售额', _compact(s?.netSales), '签收 − 退货'),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _tile('回款金额', _compact(s?.receiptAmount), '已核销收款'),
            const SizedBox(width: 8),
            _tile(
              '应收余额',
              _compact(s?.arBalance),
              _overdueCaption(s?.overdueArBalance),
              valueColor: SalesColors.amber,
            ),
          ],
        ),
      ],
    );
  }

  Widget _tile(
    String label,
    String value,
    String caption, {
    Color valueColor = SalesColors.ink,
  }) {
    return Expanded(
      child: AppCard(
        key: Key('performance-tile-$label'),
        padding: const EdgeInsets.all(14),
        margin: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: SalesText.t4),
            const SizedBox(height: 6),
            Text(
              value,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.36,
                color: valueColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 4),
            Text(caption, style: SalesText.t4),
          ],
        ),
      ),
    );
  }

  // ============ 近 6 个月订单额柱状图（原型 .bars，CustomPaint 自绘） ============

  Widget _buildTrendCard() {
    final trend = _summary?.trend ?? const <TrendPoint>[];
    if (trend.isEmpty) {
      return const AppCard.p12(
        child: AppEmptyView('暂无趋势数据', icon: Icons.bar_chart_outlined),
      );
    }
    final hasMaskedAmounts = trend.any((point) => point.orderAmount == null);
    final values = trend.map((p) => p.orderAmount ?? 0).toList();
    final maxValue = values.isEmpty ? 0.0 : values.reduce(math.max);
    final double? average = hasMaskedAmounts
        ? null
        : values.isEmpty
        ? 0.0
        : values.reduce((a, b) => a + b) / values.length;
    final maxIndex = hasMaskedAmounts || values.isEmpty
        ? -1
        : values.indexOf(values.reduce(math.max));

    return AppCard(
      child: Column(
        children: [
          SizedBox(
            height: 132,
            width: double.infinity,
            child: CustomPaint(
              key: const Key('performance-trend-chart'),
              painter: _TrendBarPainter(
                points: trend,
                maxValue: maxValue,
                currentIndex: values.length - 1,
                highlightIndex: maxIndex,
              ),
            ),
          ),
          const SizedBox(height: 8),
          const Divider(color: SalesColors.line, height: 1),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  '月均 ${_money(average)}',
                  key: const Key('performance-trend-average'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t4.copyWith(
                    color: SalesColors.ink3,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (hasMaskedAmounts)
                Expanded(
                  child: Text(
                    '最高 ¥—',
                    key: const Key('performance-trend-highest'),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SalesText.t4.copyWith(
                      color: SalesColors.ink3,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                )
              else if (maxIndex >= 0)
                Expanded(
                  child: Text(
                    '最高 ${trend[maxIndex].monthLabel} ${_money(values[maxIndex])}',
                    key: const Key('performance-trend-highest'),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SalesText.t4.copyWith(
                      color: SalesColors.ink3,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // ============ 客户 Top 5（原型 .li + .ava） ============

  Widget _buildCustomerTop() {
    final top = _summary?.customerTop5 ?? const <CustomerTop>[];
    if (top.isEmpty) {
      return const AppCard.p12(
        child: AppEmptyView('本期间暂无客户业绩', icon: Icons.people_outline),
      );
    }
    return AppCard.p12(
      child: Column(
        children: [
          for (var i = 0; i < top.length; i++)
            Padding(
              padding: EdgeInsets.only(
                top: i == 0 ? 2 : 0,
                bottom: i == top.length - 1 ? 2 : 0,
              ),
              child: _customerRow(top[i], i),
            ),
        ],
      ),
    );
  }

  Widget _customerRow(CustomerTop item, int index) {
    final name = item.customerName.isEmpty
        ? item.customerCode
        : item.customerName;
    final avatarText = name.isEmpty ? '客户' : name.characters.take(2).toString();
    const palettes = [
      (background: SalesColors.brandSoft, foreground: SalesColors.brand),
      (background: SalesColors.amberSoft, foreground: SalesColors.amber),
      (background: SalesColors.violetSoft, foreground: SalesColors.violet),
      (background: Color(0xFFF1F3F7), foreground: Color(0xFF67707E)),
      (background: Color(0xFFF1F3F7), foreground: Color(0xFF67707E)),
    ];
    final palette = palettes[index % palettes.length];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            key: Key('performance-customer-avatar-${item.customerCode}'),
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: palette.background,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              avatarText,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: palette.foreground,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t2,
                ),
                const SizedBox(height: 4),
                Text(
                  '订单额 ${_money(item.amount)} · ${item.orderCount} 单',
                  style: SalesText.t4.copyWith(
                    color: SalesColors.ink3,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _compact(item.amount),
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: SalesColors.ink,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  // ============ 商品 Top 5（原型 .kv） ============

  Widget _buildGoodsTop() {
    final top = _summary?.goodsTop5 ?? const <GoodsTop>[];
    if (top.isEmpty) {
      return const AppCard.p12(
        child: AppEmptyView('本期间暂无商品业绩', icon: Icons.inventory_2_outlined),
      );
    }
    return AppCard.p12(
      child: Column(
        children: [
          for (var i = 0; i < top.length; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i == top.length - 1 ? 0 : 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      top[i].goodsName.isEmpty
                          ? top[i].goodsCode
                          : top[i].goodsName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t2,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    _money(top[i].amount),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: SalesColors.ink,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ============ 口径说明（原型底部说明卡） ============

  Widget _buildCaliberNote() {
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFAFBFD),
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
        border: Border.all(color: SalesColors.line),
      ),
      child: const Text(
        '口径：订单额按订单业务日期归属；签收销售额按签收日期，拒收不计；'
        '退货金额按实际入库日期，跨期退货扣当期不回溯；拒收不再重复扣减。',
        style: TextStyle(fontSize: 12.5, height: 1.7, color: SalesColors.ink2),
      ),
    );
  }

  // ============ 工具 ============

  /// 金额展示：原型大数字为紧凑千分位（318,200 不带小数）；null 显示「¥—」。
  static String _money(double? v) =>
      v == null ? '¥—' : formatMoneyCompactSymbol(v);

  static String _compact(double? v) => v == null ? '¥—' : formatMoneyCompact(v);

  static String _returnCompact(double? v) {
    if (v == null) return '¥—';
    return v > 0 ? '–${formatMoneyCompact(v)}' : formatMoneyCompact(v);
  }

  static String _overdueCaption(double? v) => '含逾期 ${_compact(v)}';
}

/// 近 6 个月订单额自绘柱状图（原型 .bars）：当月品牌蓝、最高月加亮，其余浅蓝。
class _TrendBarPainter extends CustomPainter {
  final List<TrendPoint> points;
  final double maxValue;
  final int currentIndex;
  final int highlightIndex;

  _TrendBarPainter({
    required this.points,
    required this.maxValue,
    required this.currentIndex,
    required this.highlightIndex,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || maxValue <= 0) {
      _paintZeroState(canvas, size);
      return;
    }
    const baseColor = Color(0xFFD4E4FD);
    const currentColor = Color(0xFF1667E8);
    final n = points.length;
    final slot = size.width / n;
    final barWidth = math.min(slot * 0.5, 30.0);
    final chartHeight = size.height - 18; // 底部留月份标签
    for (var i = 0; i < n; i++) {
      final value = points[i].orderAmount ?? 0;
      final ratio = value / maxValue;
      final barHeight = math.max(ratio * (chartHeight - 4), 2.0);
      final left = slot * i + (slot - barWidth) / 2;
      final top = chartHeight - barHeight;
      final color = i == currentIndex
          ? currentColor
          : (i == highlightIndex ? const Color(0xFF3E86F0) : baseColor);
      final rrect = RRect.fromRectAndCorners(
        Rect.fromLTWH(left, top, barWidth, barHeight),
        topLeft: const Radius.circular(5),
        topRight: const Radius.circular(5),
      );
      canvas.drawRRect(rrect, Paint()..color = color);
      _paintMonthLabel(
        canvas,
        points[i].monthLabel,
        Offset(slot * i + slot / 2, chartHeight + 12),
      );
    }
  }

  void _paintZeroState(Canvas canvas, Size size) {
    const color = Color(0xFFD4E4FD);
    final n = points.length;
    final slot = size.width / n;
    final barWidth = math.min(slot * 0.5, 30.0);
    for (var i = 0; i < n; i++) {
      final left = slot * i + (slot - barWidth) / 2;
      final rrect = RRect.fromRectAndCorners(
        Rect.fromLTWH(left, size.height - 20, barWidth, 2),
        topLeft: const Radius.circular(1),
        topRight: const Radius.circular(1),
      );
      canvas.drawRRect(rrect, Paint()..color = color);
      _paintMonthLabel(
        canvas,
        points[i].monthLabel,
        Offset(slot * i + slot / 2, size.height - 6),
      );
    }
  }

  void _paintMonthLabel(Canvas canvas, String label, Offset center) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(fontSize: 10.5, color: SalesColors.ink3),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(
      canvas,
      center - Offset(painter.width / 2, painter.height / 2),
    );
  }

  @override
  bool shouldRepaint(covariant _TrendBarPainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.maxValue != maxValue ||
      oldDelegate.currentIndex != currentIndex ||
      oldDelegate.highlightIndex != highlightIndex;
}
