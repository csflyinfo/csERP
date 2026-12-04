import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/receipt.dart';
import '../../theme/sales_theme.dart';
import '../../utils/money.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 收款结果（原型 17）：这里只确认“登记成功”，不是到账、审核或核销成功。
class ReceiptSuccessPage extends StatelessWidget {
  final ReceiptRecord? result;

  const ReceiptSuccessPage({super.key, this.result});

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
              title: '收款结果',
              trailing: IconButton(
                key: const Key('receipt-done-close'),
                onPressed: () => context.go('/home'),
                icon: const Icon(Icons.close, size: 18),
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
                        _buildHero(r),
                        _buildResultCard(r),
                        AppCard.p12(
                          backgroundColor: const Color(0xFFFFFBF2),
                          borderColor: const Color(0xFFF7E3C0),
                          child: Text(
                            r.cash
                                ? '所选应收已锁定为【结算中】。现金交账且财务确认后，才会进入自动审核、定向核销和客户账户更新；当前尚未完成这些步骤。'
                                : '所选应收已锁定为【结算中】。截图不代表到账；财务确认实际到账后，才会进入自动审核、定向核销和客户账户更新。',
                            style: const TextStyle(
                              fontSize: 12.5,
                              height: 1.55,
                              color: Color(0xFF8A5D0C),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: AppButton(
                                '收款记录',
                                key: const Key('receipt-done-records'),
                                kind: AppButtonKind.line,
                                onPressed: () => context.push('/receipts'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: r.cash
                                  ? AppButton(
                                      '去交账',
                                      key: const Key('receipt-done-handover'),
                                      onPressed: () =>
                                          context.push('/handover'),
                                    )
                                  : AppButton(
                                      '完成',
                                      key: const Key('receipt-done-finish'),
                                      onPressed: () => context.go('/home'),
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

  Widget _buildHero(ReceiptRecord r) {
    final title = switch (r.status) {
      'PENDING_HANDOVER' => '已登记 · 待交账',
      'PENDING_CONFIRM' => '已登记 · 待确认到账',
      _ => '已登记 · ${r.statusText.isEmpty ? r.status : r.statusText}',
    };
    return Padding(
      padding: const EdgeInsets.only(top: 26),
      child: Column(
        children: [
          Container(
            width: 66,
            height: 66,
            decoration: const BoxDecoration(
              color: SalesColors.amberSoft,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.schedule,
              size: 30,
              color: SalesColors.amber,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            key: const Key('receipt-done-title'),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            r.cash ? '现金在你手上，请提交交账并等待财务确认' : '等待财务核对实际到账，当前尚未核销',
            style: SalesText.t3,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildResultCard(ReceiptRecord r) {
    final arNos = r.arNos.isNotEmpty
        ? r.arNos
        : r.allocations
              .map((row) => row.arNo)
              .where((no) => no.isNotEmpty)
              .toList();
    return AppCard(
      key: const Key('receipt-done-card'),
      margin: const EdgeInsets.only(top: 24),
      child: Column(
        children: [
          _kv('收款单号', r.receiptNo),
          _kv('客户', r.customerName.isEmpty ? r.customerCode : r.customerName),
          _kv(
            '方式',
            r.paymentMethodText.isEmpty ? r.paymentMethod : r.paymentMethodText,
          ),
          _kv('本次锁定应收', arNos.isEmpty ? '—' : arNos.join('、')),
          const Divider(height: 18, color: SalesColors.line2),
          Row(
            children: [
              const Text('收款金额', style: SalesText.t4),
              const Spacer(),
              Text(
                r.amount == null ? '¥—' : formatMoneySymbol(r.amount!),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGuard(BuildContext context) {
    return Column(
      children: [
        const SizedBox(height: 90),
        const AppEmptyView('没有收款结果\n请从收款登记流程进入本页'),
        const SizedBox(height: 10),
        SizedBox(
          width: 170,
          child: AppButton(
            '收款记录',
            kind: AppButtonKind.line,
            onPressed: () => context.push('/receipts'),
          ),
        ),
      ],
    );
  }

  Widget _kv(String key, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(key, style: SalesText.t4),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value.isEmpty ? '—' : value,
              textAlign: TextAlign.right,
              style: SalesText.t3.copyWith(fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }
}
