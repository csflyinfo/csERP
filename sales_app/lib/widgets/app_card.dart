import 'package:flutter/material.dart';
import '../theme/sales_theme.dart';

/// 通用卡片（原型 .card）：白底、16px 圆角、1px #EBEEF3 边框、16px 内边距。
///
/// - [highlight]：选中态，品牌描边 + 外圈 1px（原型选仓卡
///   `border-color:var(--brand);box-shadow:0 0 0 1px var(--brand)`）；
/// - [variant]：warn 米黄底 / soft 浅灰底；
/// - [padding]：.card.p12 用 `padding: EdgeInsets.fromLTRB(14,12,14,12)`。
class AppCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final Color? backgroundColor;
  final bool highlight;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? margin;

  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.borderColor,
    this.backgroundColor,
    this.highlight = false,
    this.onTap,
    this.margin,
  });

  const AppCard.p12({
    super.key,
    required this.child,
    this.borderColor,
    this.backgroundColor,
    this.highlight = false,
    this.onTap,
    this.margin,
  }) : padding = const EdgeInsets.fromLTRB(14, 12, 14, 12);

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: margin ?? const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(
        color: backgroundColor ?? SalesColors.surface,
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
        border: Border.all(
          color: highlight
              ? SalesColors.brand
              : (borderColor ?? SalesColors.line),
        ),
        boxShadow: highlight
            ? [
                BoxShadow(
                  color: SalesColors.brand.withValues(alpha: 0.28),
                  blurRadius: 0,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}
