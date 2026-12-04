import 'package:flutter/material.dart';
import '../theme/sales_theme.dart';

/// 分区标题（原型 .sec：12px、ink3、600、0.04em 字距、20/8 外边距）。
class AppSectionTitle extends StatelessWidget {
  final String text;
  final EdgeInsetsGeometry margin;

  const AppSectionTitle(
    this.text, {
    super.key,
    this.margin = const EdgeInsets.only(left: 2, right: 2, top: 20, bottom: 8),
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: margin,
      child: Text(text, style: SalesText.sec),
    );
  }
}
