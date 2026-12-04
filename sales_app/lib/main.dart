import 'package:flutter/material.dart';
import 'config/app_config.dart';
import 'router/app_router.dart';
import 'services/api_service.dart';
import 'services/auth_service.dart';
import 'services/order_draft_store.dart';
import 'services/return_bill_draft_store.dart';
import 'services/return_draft_store.dart';
import 'theme/sales_theme.dart';

/// 管理通 · 业务员端入口（第一阶段可运行骨架）。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 先载入运行时配置的服务端地址再做任何网络动作：dio 懒初始化，
  // 一旦被首个请求触发构造，baseUrl 就固化为默认地址了。
  await AppConfig.loadApiBaseOverride();
  ApiService.instance.applyBaseUrl();
  // 冷启动恢复会话（内部做 SALES_APP JWT 预校验 + 会话快照反序列化）。
  await AuthService.instance.restore();
  // 恢复开单草稿（幂等键 clientRequestId）：弱网/杀进程后继续开单
  // 必须沿用原键，防止换键重提造成双单。
  await OrderDraftStore.instance.loadFromDisk();
  // 恢复退货草稿（按单/按品两套独立存储）：冷启动继续退货沿用原幂等键，
  // 防止换键重提造成双单；与开单草稿互不覆盖。
  await ReturnDraftStore.instance.loadFromDisk();
  await ReturnBillDraftStore.instance.loadFromDisk();
  // 401（令牌过期/端类型不符）统一清会话，go_router 经 refreshListenable
  // 自动重定向到登录页，不依赖页面 context。
  ApiService.instance.onUnauthorized(() => AuthService.instance.forceLogout());
  runApp(const SalesApp());
}

class SalesApp extends StatelessWidget {
  const SalesApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: '管理通 · 业务员端',
      debugShowCheckedModeBanner: false,
      theme: SalesTheme.light,
      routerConfig: appRouter,
    );
  }
}
