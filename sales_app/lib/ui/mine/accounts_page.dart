import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/profile.dart';
import '../../services/api_service.dart';
import '../../services/profile_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/server_url.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 我的收款账户（原型 31）。
///
/// 复用 `/sales/app/profile/accounts` 只读真实数据（当前业务员正常绑定且
/// 账户启用的配置，不返回余额、不建自助绑定；按 sales_app_sort_order 升序）。
/// 后端返回完整账号（收款登记需快照），展示一律走掩码
/// [FundAccount.maskedAccountNo]（前 4 后 4），复制按钮才复制完整账号；
/// 二维码对象地址按当前 API 源解析（[resolveServerUrl]）。
class AccountsPage extends StatefulWidget {
  final ProfileService? service;

  const AccountsPage({super.key, this.service});

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  late final ProfileService _service =
      widget.service ?? ProfileService.instance;

  List<FundAccount> _accounts = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _service.accounts();
      if (!mounted) return;
      setState(() {
        _accounts = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ApiService.friendlyError(e);
        _loading = false;
      });
    }
  }

  Future<void> _copyAccountNo(FundAccount account) async {
    if (account.accountNo.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: account.accountNo));
    if (!mounted) return;
    toast(context, '账号已复制');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const AppNavBar(title: '我的收款账户'),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _fetch,
                color: SalesColors.brand,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
                  children: [
                    _buildBanner(),
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 60),
                        child: AppLoadingView(),
                      )
                    else if (_error != null)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: AppErrorView(message: _error!, onRetry: _fetch),
                      )
                    else if (_accounts.isEmpty)
                      const AppCard.p12(
                        child: AppEmptyView(
                          '暂无收款账户，请联系公司财务配置',
                          icon: Icons.account_balance_wallet_outlined,
                        ),
                      )
                    else ...[
                      _buildGroups(),
                      _buildFooterNote(),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: SalesColors.brandSoft,
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 16, color: SalesColors.brand),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              '收款账户由公司财务统一配置，请使用以下任一方式向客户收款。',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: SalesColors.brandDark,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 按 paymentMethodText 分组（保持后端返回顺序）。
  Widget _buildGroups() {
    final groups = <String, List<FundAccount>>{};
    for (final a in _accounts) {
      final key = a.paymentMethodText.isEmpty ? '其他方式' : a.paymentMethodText;
      groups.putIfAbsent(key, () => []).add(a);
    }
    final children = <Widget>[];
    for (final entry in groups.entries) {
      children.add(
        AppSectionTitle(
          entry.key,
          margin: const EdgeInsets.only(top: 6, bottom: 0),
        ),
      );
      for (final account in entry.value) {
        children.add(_accountCard(account));
      }
    }
    return Column(children: children);
  }

  Widget _accountCard(FundAccount account) {
    final qrUrl = resolveServerUrl(account.qrUrl);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (qrUrl.isNotEmpty)
                Container(
                  width: 76,
                  height: 76,
                  decoration: BoxDecoration(
                    color: SalesColors.fieldBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: SalesColors.line2),
                  ),
                  padding: const EdgeInsets.all(6),
                  clipBehavior: Clip.antiAlias,
                  child: Image.network(
                    qrUrl,
                    headers: serverImageHeaders(account.qrUrl),
                    key: const Key('accounts-qr'),
                    width: 64,
                    height: 64,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Icon(
                      Icons.qr_code_2,
                      size: 40,
                      color: SalesColors.ink3,
                    ),
                  ),
                )
              else
                Container(
                  width: 76,
                  height: 76,
                  decoration: BoxDecoration(
                    color: SalesColors.icoActive,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.account_balance_wallet_outlined,
                    size: 30,
                    color: SalesColors.ink3,
                  ),
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      account.fundAccountName.isEmpty
                          ? account.paymentMethodText
                          : account.fundAccountName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t2,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '户名 ${account.accountName.isEmpty ? '—' : account.accountName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SalesText.t4,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            account.maskedAccountNo,
                            style: SalesText.t4.copyWith(
                              color: SalesColors.ink2,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        if (account.accountNo.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          InkWell(
                            key: const Key('accounts-copy'),
                            onTap: () => _copyAccountNo(account),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.copy_rounded,
                                  size: 14,
                                  color: SalesColors.brand,
                                ),
                                SizedBox(width: 2),
                                Text(
                                  '复制',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: SalesColors.brand,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (account.bankName.isNotEmpty ||
              account.limitText.isNotEmpty ||
              account.proofRequired) ...[
            const SizedBox(height: 10),
            const Divider(color: SalesColors.line2, height: 1),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (account.bankName.isNotEmpty)
                  Text('开户行 ${account.bankName}', style: SalesText.t4),
                if (account.limitText.isNotEmpty)
                  Text(account.limitText, style: SalesText.t4),
                if (account.proofRequired) const AppBadge.amber('需上传凭证'),
              ],
            ),
          ],
          if (account.instruction.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFFAFBFD),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: SalesColors.line2),
              ),
              child: Text(
                account.instruction,
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.6,
                  color: SalesColors.ink2,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFooterNote() {
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFAFBFD),
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
        border: Border.all(color: SalesColors.line),
      ),
      child: const Text(
        '重要提示：二维码或截图都不能视为公司已到账，请以银行/平台实际到账记录为准；'
        '收到款项后请及时在「收款登记」中提交。',
        style: TextStyle(fontSize: 12.5, height: 1.7, color: SalesColors.ink2),
      ),
    );
  }
}
