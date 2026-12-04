import 'package:flutter/material.dart';
import '../theme/sales_theme.dart';

/// 徽标（原型 .badge）：高 20、6px 圆角、11px 粗体，语义色各一档。
class AppBadge extends StatelessWidget {
  final String text;
  final BadgeKind kind;
  final bool withDot;

  const AppBadge(
    this.text, {
    super.key,
    this.kind = BadgeKind.blue,
    this.withDot = false,
  });

  const AppBadge.blue(this.text, {super.key, this.withDot = false})
    : kind = BadgeKind.blue;
  const AppBadge.green(this.text, {super.key, this.withDot = false})
    : kind = BadgeKind.green;
  const AppBadge.amber(this.text, {super.key, this.withDot = false})
    : kind = BadgeKind.amber;
  const AppBadge.red(this.text, {super.key, this.withDot = false})
    : kind = BadgeKind.red;
  const AppBadge.gray(this.text, {super.key, this.withDot = false})
    : kind = BadgeKind.gray;
  const AppBadge.violet(this.text, {super.key, this.withDot = false})
    : kind = BadgeKind.violet;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (kind) {
      BadgeKind.blue => (SalesColors.brandSoft, SalesColors.brand),
      BadgeKind.green => (SalesColors.greenSoft, SalesColors.green),
      BadgeKind.amber => (SalesColors.amberSoft, SalesColors.amber),
      BadgeKind.red => (SalesColors.redSoft, SalesColors.red),
      BadgeKind.gray => (SalesColors.badgeGrayBg, SalesColors.badgeGrayFg),
      BadgeKind.violet => (SalesColors.violetSoft, SalesColors.violet),
    };
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (withDot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.1,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}

enum BadgeKind { blue, green, amber, red, gray, violet }
