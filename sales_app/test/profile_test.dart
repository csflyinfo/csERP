import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/profile.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/profile_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/mine/accounts_page.dart';
import 'package:sales_app/ui/mine/change_password_page.dart';
import 'package:sales_app/ui/mine/profile_page.dart';

void main() {
  late HttpClientAdapter originalAdapter;

  setUp(() {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    final view = binding.platformDispatcher.views.first;
    view.physicalSize = const Size(390, 844);
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
    // 测试环境没有真实剪贴板宿主，Clipboard.setData 会挂起；mock platform
    // channel 让复制立即完成（屏31 复制完整账号依赖此通路）
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
  });

  tearDown(() {
    ApiService.instance.dio.httpClientAdapter = originalAdapter;
  });

  group('模型', () {
    test('个人资料解析：主管、角色、空仓兜底', () {
      final p = SalesProfile.fromJson(profileJson());
      expect(p.employeeCode, 'S001');
      expect(p.employeeName, '张三');
      expect(p.mobile, '13800000000');
      expect(p.department, '销售一部');
      expect(p.position, '业务员');
      expect(p.supervisorName, '李四');
      expect(p.supervisorCode, 'S000');
      expect(p.hasSupervisor, isTrue);
      expect(p.warehouseName, '华东中心仓');
      expect(p.roleCodes, ['SALES', 'DISPATCHER']);
      expect(p.primaryRoleCode, 'SALES');

      final bare = SalesProfile.fromJson({
        'employeeId': 'E1',
        'employeeCode': 'S001',
        'employeeName': '张三',
      });
      expect(bare.supervisorName, isNull);
      expect(bare.hasSupervisor, isFalse);
      expect(bare.warehouseName, isNull);
      expect(bare.roleCodes, isEmpty);
    });

    test('收款账户掩码与限额文案', () {
      final a = FundAccount.fromJson(accountJson());
      expect(a.paymentMethodText, '微信收款');
      expect(a.maskedAccountNo, '3301 **** **** 8821');
      expect(a.limitText, '单笔 ≤ ¥50,000');
      expect(a.proofRequired, isTrue);
      // 短账号/无限额
      final short = FundAccount.fromJson(
        accountJson(accountNo: '12345', perSingleLimit: null),
      );
      expect(short.maskedAccountNo, '12345');
      expect(short.limitText, '');
      final empty = FundAccount.fromJson(accountJson(accountNo: ''));
      expect(empty.maskedAccountNo, '—');
      // 字符串数字也解析
      final str = FundAccount.fromJson(
        accountJson(perSingleLimit: '20000', proofRequired: '1'),
      );
      expect(str.limitText, '单笔 ≤ ¥20,000');
      expect(str.proofRequired, isTrue);
    });
  });

  group('服务', () {
    test('详情/改密/账户请求体与解析', () async {
      final adapter = _RecordingAdapter([
        profileJson(),
        {'success': true},
        [accountJson(), accountJson(method: 'BANK', text: '银行卡转账')],
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = ProfileService(ApiService.instance);

      final p = await service.detail();
      expect(p.employeeName, '张三');
      await service.changePassword(
        oldPassword: 'OldP@ss1',
        newPassword: 'NewP@ss9',
      );
      final accounts = await service.accounts();
      expect(accounts, hasLength(2));
      expect(accounts.first.paymentMethod, 'WECHAT');

      expect(adapter.requests.map((r) => r.path), [
        '/sales/app/profile/detail',
        '/sales/app/profile/change-password',
        '/sales/app/profile/accounts',
      ]);
      expect(adapter.requests[1].data, {
        'oldPassword': 'OldP@ss1',
        'newPassword': 'NewP@ss9',
      });
      expect(adapter.requests[2].data, {});
    });
  });

  group('个人资料页', () {
    testWidgets('屏30渲染真实字段，点修改密码进路由', (tester) async {
      final router = GoRouter(
        initialLocation: '/profile',
        routes: [
          GoRoute(
            path: '/profile',
            builder: (_, __) => ProfilePage(service: _FakeProfileService()),
          ),
          GoRoute(
            path: '/profile/change-password',
            builder: (_, __) =>
                const Scaffold(body: Center(child: Text('修改密码页'))),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await _pumpAsync(tester);

      expect(find.text('张三'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_ios_new), findsOneWidget);
      expect(find.text('工号 S001'), findsOneWidget);
      expect(find.text('13800000000'), findsOneWidget);
      expect(find.text('销售一部'), findsOneWidget);
      expect(find.text('业务员'), findsOneWidget);
      expect(find.text('李四 · S000'), findsOneWidget);
      expect(find.text('华东中心仓'), findsOneWidget);
      expect(find.text('SALES、DISPATCHER'), findsOneWidget);
      expect(find.text('SALES'), findsOneWidget); // 主角色徽标
      expect(find.textContaining('工号、姓名、手机号等档案信息由人事档案统一维护'), findsOneWidget);

      await tester.tap(find.byKey(const Key('profile-change-password')));
      await _pumpAsync(tester);
      expect(find.text('修改密码页'), findsOneWidget);
    });

    testWidgets('主管缺失显示「—」，加载失败可重试', (tester) async {
      final service = _FakeProfileService(
        json: profileJson(supervisor: null, warehouseName: null),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ProfilePage(service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('—'), findsWidgets);

      service.error = DioException(
        requestOptions: RequestOptions(path: '/sales/app/profile/detail'),
        type: DioExceptionType.unknown,
        message: '网络异常',
      );
      // 同位置同类型重挂载会保留 State 不重新加载，先卸载再挂载触发重新走 initState
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ProfilePage(service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('网络异常'), findsOneWidget);
      service.error = null;
      await tester.tap(find.text('重试'));
      await _pumpAsync(tester);
      expect(find.text('张三'), findsOneWidget);
    });
  });

  group('修改密码页', () {
    Future<void> pump(WidgetTester tester, _FakeProfileService service) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: ChangePasswordPage(service: service),
        ),
      );
      await _pumpAsync(tester);
    }

    Future<void> fill(
      WidgetTester tester, {
      required String oldPwd,
      required String newPwd,
      required String confirm,
    }) async {
      await tester.enterText(find.byType(TextField).at(0), oldPwd);
      await tester.enterText(find.byType(TextField).at(1), newPwd);
      await tester.enterText(find.byType(TextField).at(2), confirm);
      await tester.tap(find.byKey(const Key('change-password-submit')));
      await _pumpAsync(tester);
    }

    testWidgets('客户端校验：空、弱、相同、不一致逐项拦截', (tester) async {
      final service = _FakeProfileService();
      await pump(tester, service);
      expect(find.byIcon(Icons.arrow_back_ios_new), findsOneWidget);

      await tester.tap(find.byKey(const Key('change-password-submit')));
      await _pumpAsync(tester);
      expect(find.text('请输入原密码'), findsOneWidget);

      await fill(tester, oldPwd: 'x', newPwd: 'abc', confirm: 'abc');
      expect(find.text('新密码长度需在 8–50 位之间'), findsOneWidget);

      await fill(
        tester,
        oldPwd: 'OldP@ss1',
        newPwd: 'abcdefgh',
        confirm: 'abcdefgh',
      );
      expect(find.text('新密码需包含大小写字母、数字、特殊符号中的至少 3 类'), findsOneWidget);

      await fill(
        tester,
        oldPwd: 'OldP@ss1',
        newPwd: 'OldP@ss1',
        confirm: 'OldP@ss1',
      );
      expect(find.text('新密码不能与原密码相同'), findsOneWidget);

      await fill(
        tester,
        oldPwd: 'OldP@ss1',
        newPwd: 'NewP@ss9',
        confirm: 'NewP@ss8',
      );
      expect(find.text('两次输入的新密码不一致'), findsOneWidget);

      expect(service.changeCalls, isEmpty);
    });

    testWidgets('成功：真实请求体、清空敏感输入、弹成功框', (tester) async {
      final service = _FakeProfileService();
      await pump(tester, service);
      await fill(
        tester,
        oldPwd: 'OldP@ss1',
        newPwd: 'NewP@ss9',
        confirm: 'NewP@ss9',
      );

      expect(service.changeCalls.single, {
        'oldPassword': 'OldP@ss1',
        'newPassword': 'NewP@ss9',
      });
      expect(find.text('修改成功'), findsOneWidget);
      // 敏感输入已清空
      for (final field in tester.widgetList<TextField>(
        find.byType(TextField),
      )) {
        expect(field.controller?.text, isEmpty);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('服务端拒绝展示真实中文文案，不伪造成功', (tester) async {
      final service = _FakeProfileService(
        error: DioException(
          requestOptions: RequestOptions(
            path: '/sales/app/profile/change-password',
          ),
          type: DioExceptionType.badResponse,
          response: Response(
            requestOptions: RequestOptions(
              path: '/sales/app/profile/change-password',
            ),
            data: {'message': '原密码不正确'},
          ),
        ),
      );
      await pump(tester, service);
      await fill(
        tester,
        oldPwd: 'Wrong@ss1',
        newPwd: 'NewP@ss9',
        confirm: 'NewP@ss9',
      );
      expect(find.text('原密码不正确'), findsOneWidget);
      expect(find.text('修改成功'), findsNothing);
    });
  });

  group('我的收款账户页', () {
    testWidgets('屏31分组展示掩码账号，复制完整账号', (tester) async {
      final service = _FakeProfileService(
        accounts: [
          accountJson(),
          accountJson(
            method: 'BANK',
            text: '银行卡转账',
            fundAccountName: '公司对公账户',
            accountName: '中科商软科技',
            accountNo: '6222021234567890',
            bankName: '工商银行',
            perSingleLimit: null,
            proofRequired: false,
            instruction: '',
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: AccountsPage(service: service),
        ),
      );
      await _pumpAsync(tester);

      // 分组标题
      expect(find.text('微信收款'), findsWidgets);
      expect(find.text('银行卡转账'), findsOneWidget);
      // 掩码展示
      expect(find.text('3301 **** **** 8821'), findsOneWidget);
      expect(find.text('6222 **** **** 7890'), findsOneWidget);
      // 户名/开户行/限额/凭证徽标
      expect(find.text('户名 张三'), findsOneWidget);
      expect(find.text('户名 中科商软科技'), findsOneWidget);
      expect(find.text('开户行 工商银行'), findsOneWidget);
      expect(find.text('单笔 ≤ ¥50,000'), findsOneWidget);
      expect(find.text('需上传凭证'), findsOneWidget);
      // 说明
      expect(find.text('转账时请备注客户名称'), findsOneWidget);
      expect(find.textContaining('二维码或截图都不能视为公司已到账'), findsOneWidget);

      await tester.tap(find.byKey(const Key('accounts-copy')).first);
      await _pumpAsync(tester);
      expect(find.text('账号已复制'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('空账户提示联系财务，错误可重试', (tester) async {
      final service = _FakeProfileService(accounts: const []);
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: AccountsPage(service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('暂无收款账户，请联系公司财务配置'), findsOneWidget);

      service.error = DioException(
        requestOptions: RequestOptions(path: '/sales/app/profile/accounts'),
        type: DioExceptionType.unknown,
        message: '网络异常',
      );
      // 同位置同类型重挂载会保留 State 不重新加载，先卸载再挂载触发重新走 initState
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: AccountsPage(service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('网络异常'), findsOneWidget);
    });
  });
}

Future<void> _pumpAsync(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Map<String, dynamic> profileJson({
  Map<String, dynamic>? supervisor = const {'name': '李四', 'code': 'S000'},
  String? warehouseName = '华东中心仓',
}) => {
  'employeeId': 'E1',
  'employeeCode': 'S001',
  'employeeName': '张三',
  'mobile': '13800000000',
  'department': '销售一部',
  'position': '业务员',
  'supervisor': supervisor,
  'warehouseId': 'W1',
  'warehouseName': warehouseName,
  'roleCodes': ['SALES', 'DISPATCHER'],
  'primaryRoleCode': 'SALES',
};

Map<String, dynamic> accountJson({
  String method = 'WECHAT',
  String text = '微信收款',
  String fundAccountName = '微信收款（张三）',
  String accountName = '张三',
  String accountNo = '3301009988668821',
  String? bankName = '',
  Object? perSingleLimit = 50000,
  Object? proofRequired = true,
  String instruction = '转账时请备注客户名称',
}) => {
  'fundAccountId': 'FA1',
  'fundAccountCode': 'WX-001',
  'fundAccountName': fundAccountName,
  'paymentMethod': method,
  'paymentMethodText': text,
  'qrUrl': '',
  'accountName': accountName,
  'accountNo': accountNo,
  'instruction': instruction,
  'proofRequired': proofRequired,
  'bankName': bankName,
  'perSingleLimit': perSingleLimit,
};

class _FakeProfileService implements ProfileService {
  Object? error;
  final List<Map<String, dynamic>> accountRows;
  final changeCalls = <Map<String, dynamic>>[];
  final Map<String, dynamic>? profile;

  _FakeProfileService({
    Map<String, dynamic>? json,
    List<Map<String, dynamic>>? accounts,
    this.error,
  }) : profile = json,
       accountRows = accounts ?? [accountJson()];

  @override
  Future<SalesProfile> detail() async {
    if (error != null) throw error!;
    return SalesProfile.fromJson(profile ?? profileJson());
  }

  @override
  Future<void> changePassword({
    required String oldPassword,
    required String newPassword,
  }) async {
    if (error != null) throw error!;
    changeCalls.add({'oldPassword': oldPassword, 'newPassword': newPassword});
  }

  @override
  Future<List<FundAccount>> accounts() async {
    if (error != null) throw error!;
    return accountRows
        .map((e) => FundAccount.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }
}

class _RecordedRequest {
  final String path;
  final dynamic data;
  const _RecordedRequest(this.path, this.data);
}

class _RecordingAdapter implements HttpClientAdapter {
  final List<Object> responses;
  final List<_RecordedRequest> requests = [];

  _RecordingAdapter(this.responses);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (responses.isEmpty) throw StateError('没有预置响应');
    requests.add(_RecordedRequest(options.path, options.data));
    final next = responses.removeAt(0);
    if (next is Exception) throw next;
    return ResponseBody.fromString(
      jsonEncode({'code': 0, 'message': 'success', 'data': next}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
