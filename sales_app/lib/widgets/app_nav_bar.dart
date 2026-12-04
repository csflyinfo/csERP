import 'package:flutter/material.dart';
import '../theme/sales_theme.dart';

/// 页面导航栏（原型 .nav）：44px 图标位 + 居中 16.5px 标题 + 44px 尾部位。
///
/// 默认白底无分割线；[bordered] 时底部加 1px #EBEEF3。
class AppNavBar extends StatelessWidget {
  final String title;
  final VoidCallback? onBack;
  final Widget? trailing;
  final double trailingWidth;
  final bool bordered;

  const AppNavBar({
    super.key,
    required this.title,
    this.onBack,
    this.trailing,
    this.trailingWidth = 44,
    this.bordered = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: SalesColors.surface,
        border: bordered
            ? const Border(bottom: BorderSide(color: SalesColors.line))
            : null,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      height: 52,
      child: Row(
        children: [
          SizedBox(
            width: 44,
            height: 44,
            child: onBack == null
                ? null
                : IconButton(
                    onPressed: onBack,
                    icon: const Icon(
                      Icons.arrow_back_ios_new,
                      size: 17,
                      color: SalesColors.ink,
                    ),
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                  ),
          ),
          Expanded(
            child: Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.2,
                color: SalesColors.ink,
              ),
            ),
          ),
          SizedBox(
            width: trailingWidth,
            height: 44,
            child: trailing ?? const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}
