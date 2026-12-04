import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/order.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 提交成功页（原型 12 开单成功）。
///
/// 展示服务端返回的权威数据（订单号/金额/仓库）；「查看订单」进入真实详情。
class OrderSuccessPage extends StatelessWidget {
  final OrderCreateResult? result;

  const OrderSuccessPage({super.key, this.result});

  @override
  Widget build(BuildContext context) {
    final r = result;
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: '提交结果',
              trailing: IconButton(
                key: const Key('order-done-close'),
                onPressed: () => context.go('/home'),
                icon: const Icon(Icons.close, size: 18, color: SalesColors.ink),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
            ),
            Expanded(
              child: r == null
                  ? _buildGuard(context)
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      children: [
                        _buildHero(),
                        _buildResultCard(r),
                        const SizedBox(height: 12),
                        const AppCard.p12(
                          backgroundColor: Color(0xFFF2F7FF),
                          borderColor: Color(0xFFDCE8FD),
                          child: Text(
                            '审核通过后自动生成发货单。你可以在「我的单据」里查看完整状态时间线。',
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.55,
                              color: Color(0xFF2C5DA8),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: AppButton(
                                '查看订单',
                                kind: AppButtonKind.line,
                                onPressed: () => context.push(
                                  '/orders/${Uri.encodeComponent(r.orderNo)}',
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: AppButton(
                                '继续开单',
                                onPressed: () => context.go('/order'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGuard(BuildContext context) {
    return Column(
      children: [
        const SizedBox(height: 90),
        const AppEmptyView(
          '没有提交结果\n请从开单流程进入本页',
          icon: Icons.receipt_long_outlined,
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: 170,
          child: AppButton(
            '返回开单',
            kind: AppButtonKind.line,
            onPressed: () => context.go('/order'),
          ),
        ),
      ],
    );
  }

  Widget _buildHero() {
    return Padding(
      padding: const EdgeInsets.only(top: 26),
      child: Column(
        children: [
          Container(
            width: 66,
            height: 66,
            decoration: const BoxDecoration(
              color: SalesColors.greenSoft,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.check, size: 30, color: SalesColors.green),
          ),
          const SizedBox(height: 16),
          const Text(
            '订单已提交',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
              color: SalesColors.ink,
            ),
          ),
          const SizedBox(height: 6),
          const Text('已锁定库存，等待内勤审核', style: SalesText.t3),
        ],
      ),
    );
  }

  Widget _buildResultCard(OrderCreateResult r) {
    return AppCard(
      key: const Key('order-done-card'),
      margin: const EdgeInsets.only(top: 24),
      child: Column(
        children: [
          _kv('订单号', r.orderNo),
          _kv('客户', r.customerName),
          _kv('配送方式', _deliveryText(r.deliveryType)),
          _kv('发货仓库', r.warehouse),
          const Divider(height: 18, color: SalesColors.line2),
          Row(
            children: [
              const Text('含税合计', style: SalesText.t4),
              const Spacer(),
              Text(
                r.amount == null ? '¥—' : formatMoneySymbol(r.amount!),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: SalesColors.ink,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _deliveryText(String deliveryType) {
    switch (deliveryType) {
      case 'DELIVERY':
        return '物流配送';
      case 'SELF_PICKUP':
        return '客户自提';
      case '':
        return '—';
      default:
        return deliveryType;
    }
  }

  Widget _kv(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Text(k, style: SalesText.t4),
          const Spacer(),
          Flexible(
            child: Text(
              v.isEmpty ? '—' : v,
              textAlign: TextAlign.right,
              style: SalesText.t3.copyWith(fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }
}
