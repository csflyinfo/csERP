import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/config/app_config.dart';
import 'package:sales_app/main.dart';
import 'package:sales_app/models/auth_models.dart';
import 'package:sales_app/services/auth_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/login/login_page.dart';
import 'package:sales_app/ui/login/warehouse_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 关键 Widget 冒烟测试：登录页渲染、五 Tab 壳、选仓页（切换模式）、
/// 登录态重定向（登出自动回登录页）。
void main() {
  String buildToken({String appType = 'SALES_APP', int? exp}) {
    String enc(Object o) =>
        base64UrlEncode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final header = enc({'alg': 'HS256'});
    final payload = enc({
      'userId': 'u1',
      'username': 'yg1024',
      'appType': appType,
      if (exp != null) 'exp': exp,
    });
    return '$header.$payload.sig';
  }

  /// 预置已登录会话。
  Future<void> seedLoggedIn() async {
    final session = SalesSession(
      user: const SalesUser(
        userId: 'u1',
        username: 'yg1024',
        displayName: '张建国',
        employeeId: 'emp7',
        employeeCode: 'YG1024',
        roleCodes: ['SALESMAN'],
        primaryRoleCode: 'SALESMAN',
        roleName: '业务员',
        warehouseId: 'wh1',
        warehouseCode: 'WH001',
        warehouseName: '华东中心仓',
        regionName: '城东片区',
        mustChangePwd: false,
      ),
      warehouses: const [
        WarehouseOption(
          warehouseId: 'wh1',
          warehouseCode: 'WH001',
          warehouseName: '华东中心仓',
          isPrimary: true,
        ),
        WarehouseOption(
          warehouseId: 'wh2',
          warehouseCode: 'WH007',
          warehouseName: '城东前置仓',
        ),
      ],
      superAdmin: false,
    );
    SharedPreferences.setMockInitialValues({
      AppConfig.tokenKey: buildToken(
        exp: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
      ),
      AppConfig.sessionKey: session.encode(),
    });
    await AuthService.instance.restore();
  }

  testWidgets('登录页渲染：Logo、两个输入框、登录按钮、页脚', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.logout();
    await tester.pumpWidget(const MaterialApp(home: LoginPage()));
    await tester.pump();
    expect(find.text('管理通 · 业务员端'), findsOneWidget);
    expect(find.text('工号 / 手机号'), findsOneWidget);
    expect(find.text('密码'), findsOneWidget);
    expect(find.text('记住工号'), findsOneWidget);
    expect(find.text('登 录'), findsOneWidget);
    expect(find.textContaining('v1.0.0'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
  });

  testWidgets('登录页记住工号回填', (tester) async {
    SharedPreferences.setMockInitialValues({
      AppConfig.rememberedUsernameKey: 'yg1024',
    });
    await AuthService.instance.logout();
    await tester.pumpWidget(const MaterialApp(home: LoginPage()));
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.controller?.text, 'yg1024');
  });

  testWidgets('忘记密码展示管理员重置指引，不伪造自助找回', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.logout();
    await tester.pumpWidget(const MaterialApp(home: LoginPage()));
    await tester.pump();

    await tester.tap(find.byKey(const Key('login-forgot-password')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        '当前未开放业务员自助找回密码。请联系统管理员在「系统管理 → 用户管理」中重置密码，再使用新密码登录。\n\n请勿向他人透露密码或短信验证码。',
      ),
      findsOneWidget,
    );
    expect(find.text('知道了'), findsOneWidget);
  });

  for (final entry in const {
    '使用协议': '本地草稿不代表业务已生效',
    '隐私政策': '不进行全天候轨迹采集',
  }.entries) {
    testWidgets('登录页可打开${entry.key}真实说明', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await AuthService.instance.logout();
      await tester.pumpWidget(const MaterialApp(home: LoginPage()));
      await tester.pump();

      final link = find.byKey(Key('login-legal-${entry.key}'));
      await tester.ensureVisible(link);
      await tester.tap(link);
      await tester.pumpAndSettle();

      expect(find.text(entry.key), findsOneWidget);
      expect(find.textContaining(entry.value), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);
    });
  }

  testWidgets('已登录：AppShell 渲染五个 Tab，中央为开单', (tester) async {
    await seedLoggedIn();
    await tester.pumpWidget(const SalesApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    // 五个 Tab 标签都在底部导航栏内
    final tabBar = find.byKey(const Key('sales-tabbar'));
    for (final label in ['工作台', '客户', '开单', '业绩', '我的']) {
      expect(
        find.descendant(of: tabBar, matching: find.text(label)),
        findsOneWidget,
        reason: 'Tab 标签 $label 应在底部导航栏',
      );
    }
    // 工作台头部问候与当前仓胶囊（真实登录态数据）
    expect(find.textContaining('张建国'), findsOneWidget);
    expect(find.text('华东中心仓'), findsWidgets);
    // 中央开单按钮为 42×42 渐变块
    expect(
      find.descendant(of: tabBar, matching: find.byIcon(Icons.add)),
      findsOneWidget,
    );
  });

  testWidgets('Tab 切换：点「客户」进入客户页', (tester) async {
    await seedLoggedIn();
    await tester.pumpWidget(const SalesApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    // 点击底部导航栏的「客户」标签（页面导航标题与标签同文案，限定在 tabbar 内找）
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('sales-tabbar')),
        matching: find.text('客户'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('搜客户名称 / 编码 / 电话 / 联系人'), findsOneWidget);
  });

  testWidgets('未登录直接进壳路由 → 重定向到登录页', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.logout();
    await tester.pumpWidget(const SalesApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('登 录'), findsOneWidget);
  });

  testWidgets('登出后自动回登录页（refreshListenable 重定向）', (tester) async {
    await seedLoggedIn();
    await tester.pumpWidget(const SalesApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('工作台'), findsOneWidget);
    await AuthService.instance.logout();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('登 录'), findsOneWidget);
  });

  testWidgets('选仓页（切换模式）：标题、仓库卡片、主仓徽标', (tester) async {
    await seedLoggedIn();
    await tester.pumpWidget(const MaterialApp(home: WarehousePage()));
    await tester.pump();
    expect(find.text('切换仓库'), findsOneWidget);
    expect(find.text('华东中心仓'), findsOneWidget);
    expect(find.text('城东前置仓'), findsOneWidget);
    expect(find.text('主仓'), findsOneWidget);
    expect(find.text('2 个可用'), findsOneWidget);
    expect(find.text('确认切换'), findsOneWidget);
    expect(find.text('进入工作台'), findsNothing);
    // 切换模式需重新输入密码确认
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('主题 token：品牌色与背景色', (tester) async {
    final theme = SalesTheme.light;
    expect(theme.colorScheme.primary, const Color(0xFF1667E8));
    expect(theme.scaffoldBackgroundColor, const Color(0xFFF4F6F9));
    expect(SalesColors.ink, const Color(0xFF131721));
    expect(SalesColors.ink2, const Color(0xFF5B6472));
    expect(SalesColors.ink3, const Color(0xFF98A1AF));
    expect(SalesColors.line, const Color(0xFFEBEEF3));
    expect(SalesColors.brandDark, const Color(0xFF0E4FBC));
    expect(SalesColors.brandSoft, const Color(0xFFEAF1FE));
    expect(SalesTheme.cardRadius, 16);
    expect(SalesTheme.buttonHeight, 46);
    expect(SalesTheme.tabBarHeight, 78);
    expect(SalesTheme.centerButtonSize, 42);
  });
}
