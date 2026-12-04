import 'package:flutter/material.dart';

/// 轻提示（原型 .toast：深色浮条、居中、约 1.9s 自动消失）。
void toast(BuildContext context, String message, {bool error = false}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          message,
          textAlign: TextAlign.center,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        duration: const Duration(milliseconds: 1900),
        margin: const EdgeInsets.fromLTRB(32, 0, 32, 110),
        backgroundColor: error
            ? const Color(0xEEDC3B43)
            : const Color(0xEE131721),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
}
