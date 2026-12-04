import 'package:flutter/material.dart';
import '../theme/sales_theme.dart';

/// 底部弹层（原型 .sheet）：顶部 22px 圆角、拖拽柄、内容区可滚动。
///
/// 骨架阶段通用承载：消息筛选、选仓确认等轻交互；页面级弹层各页自建。
Future<T?> showAppBottomSheet<T>(
  BuildContext context, {
  required Widget title,
  required Widget child,
  Widget? footer,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (context) => SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 拖拽柄
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: SalesColors.line,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: DefaultTextStyle(
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: SalesColors.ink,
                    ),
                    child: title,
                  ),
                ),
                InkWell(
                  onTap: () => Navigator.of(context).pop(),
                  borderRadius: BorderRadius.circular(9),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: SalesColors.icoActive,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: const Icon(
                      Icons.close,
                      size: 15,
                      color: SalesColors.ink,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Flexible(child: SingleChildScrollView(child: child)),
            if (footer != null) ...[const SizedBox(height: 12), footer],
          ],
        ),
      ),
    ),
  );
}
