import 'package:flutter/material.dart';

import '../../theme/sales_theme.dart';

/// 定位能力不可用提示条：原生定位（VisitLocationGateway）未接入时
/// 页面必须展示该提示并禁止伪签到（不得用 0,0 坐标顶替）。
class LocationUnavailableBanner extends StatelessWidget {
  final String message;

  const LocationUnavailableBanner({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('location-unavailable-banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: SalesColors.amberSoft,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.location_disabled_outlined,
            size: 18,
            color: SalesColors.amber,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: SalesText.t3.copyWith(
                color: SalesColors.amber,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
