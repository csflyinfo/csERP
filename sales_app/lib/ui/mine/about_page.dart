import 'package:flutter/material.dart';
import '../../config/app_config.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';

/// 关于（原型 29 关于）。
///
/// 真实信息页：应用名/版本取 [AppConfig.appVersion]，服务器地址取当前生效的
/// [AppConfig.apiBase]（含运行时手工配置），系统要求为真实发布约定
/// [AppConfig.minAndroidHint]；不虚构版本号或备案信息。
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
          children: [
            const AppNavBar(title: '关于'),
            const SizedBox(height: 18),
            Center(
              child: Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  gradient: SalesTheme.brandGradient,
                  borderRadius: BorderRadius.circular(24),
                ),
                alignment: Alignment.center,
                child: const Text(
                  '管',
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            const Center(
              child: Text(
                '管理通 · 业务员端',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: SalesColors.ink,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Center(
              child: Text('版本 ${AppConfig.appVersion}', style: SalesText.t4),
            ),
            const AppSectionTitle('应用信息'),
            AppCard.p12(
              child: Column(
                children: [
                  _kv('当前版本', AppConfig.appVersion),
                  _kv('服务器地址', AppConfig.apiBase),
                  _kv('系统要求', AppConfig.minAndroidHint),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '管理通 · 业务员端是 ERP 管理通的移动端组成部分，'
              '数据与 ERP 后台实时同步，服务端地址由管理员统一配置。',
              textAlign: TextAlign.center,
              style: SalesText.t4,
            ),
          ],
        ),
      ),
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 92, child: Text(label, style: SalesText.t4)),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: SalesColors.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
