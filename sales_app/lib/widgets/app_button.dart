import 'package:flutter/material.dart';
import '../theme/sales_theme.dart';

/// 业务按钮（原型 .btn）：统一 46px 高、12px 圆角、15px 粗体。
///
/// primary 品牌蓝（点击压暗为 brand-dark）、ghost 浅蓝底蓝字、
/// line 白底线框、danger 红字红框。block 撑满整行；sm/xs 缩小档位。
class AppButton extends StatelessWidget {
  final String text;
  final AppButtonKind kind;
  final bool block;
  final bool busy;
  final VoidCallback? onPressed;
  final double? height;
  final double? fontSize;

  const AppButton(
    this.text, {
    super.key,
    this.kind = AppButtonKind.primary,
    this.block = false,
    this.busy = false,
    this.onPressed,
    this.height,
    this.fontSize,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    final Widget child = busy
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2.2,
              color: Colors.white,
            ),
          )
        : Text(
            text,
            style: TextStyle(
              fontSize: fontSize ?? 15,
              fontWeight: FontWeight.w600,
              letterSpacing: 1,
              color: switch (kind) {
                AppButtonKind.primary => Colors.white,
                AppButtonKind.ghost => SalesColors.brand,
                AppButtonKind.line => SalesColors.ink,
                AppButtonKind.danger => SalesColors.red,
              },
            ),
          );

    final ButtonStyle style = switch (kind) {
      AppButtonKind.primary => FilledButton.styleFrom(
        minimumSize: Size(64, height ?? SalesTheme.buttonHeight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        backgroundColor: SalesColors.brand,
        disabledBackgroundColor: SalesColors.brand.withValues(alpha: 0.45),
      ),
      AppButtonKind.ghost => FilledButton.styleFrom(
        minimumSize: Size(64, height ?? SalesTheme.buttonHeight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        backgroundColor: SalesColors.brandSoft,
        disabledBackgroundColor: SalesColors.brandSoft.withValues(alpha: 0.45),
      ),
      AppButtonKind.line => OutlinedButton.styleFrom(
        minimumSize: Size(64, height ?? SalesTheme.buttonHeight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: const BorderSide(color: SalesColors.btnLineBorder),
        foregroundColor: SalesColors.ink,
      ),
      AppButtonKind.danger => OutlinedButton.styleFrom(
        minimumSize: Size(64, height ?? SalesTheme.buttonHeight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: const BorderSide(color: Color(0xFFF3D4D6)),
        foregroundColor: SalesColors.red,
      ),
    };

    final button = switch (kind) {
      AppButtonKind.primary || AppButtonKind.ghost => FilledButton(
        style: style,
        onPressed: enabled ? onPressed : null,
        child: child,
      ),
      AppButtonKind.line || AppButtonKind.danger => OutlinedButton(
        style: style,
        onPressed: enabled ? onPressed : null,
        child: child,
      ),
    };

    if (block) {
      return SizedBox(width: double.infinity, child: button);
    }
    return button;
  }
}

enum AppButtonKind { primary, ghost, line, danger }
