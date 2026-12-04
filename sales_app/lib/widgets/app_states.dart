import 'package:flutter/material.dart';
import '../theme/sales_theme.dart';
import 'app_button.dart';

/// 加载中视图（原型无对应元素，骨架统一形态：圆角面板 + 居中转圈）。
class AppLoadingView extends StatelessWidget {
  final String message;
  const AppLoadingView({super.key, this.message = '加载中…'});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(
              strokeWidth: 2.6,
              color: SalesColors.brand,
            ),
          ),
          const SizedBox(height: 12),
          Text(message, style: SalesText.t3),
        ],
      ),
    );
  }
}

/// 错误视图：中文提示 + 重试按钮。
class AppErrorView extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  final String retryLabel;
  const AppErrorView({
    super.key,
    required this.message,
    this.onRetry,
    this.retryLabel = '重试',
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_outlined,
              size: 40,
              color: SalesColors.ink3,
            ),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center, style: SalesText.t3),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              SizedBox(
                width: 140,
                child: AppButton(
                  retryLabel,
                  kind: AppButtonKind.line,
                  onPressed: onRetry,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 空态视图（原型 .empty：居中弱化文本）。
class AppEmptyView extends StatelessWidget {
  final String message;
  final IconData icon;
  const AppEmptyView(
    this.message, {
    super.key,
    this.icon = Icons.inbox_outlined,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 34, color: SalesColors.ink3),
            const SizedBox(height: 10),
            Text(
              message,
              style: SalesText.t3.copyWith(color: SalesColors.ink3),
            ),
          ],
        ),
      ),
    );
  }
}
