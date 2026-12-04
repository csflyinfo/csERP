import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sales_app/models/message_push_settings.dart';
import 'package:sales_app/models/sales_message.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/services/message_service.dart';
import 'package:sales_app/theme/sales_theme.dart';
import 'package:sales_app/ui/message/message_detail_page.dart';
import 'package:sales_app/ui/message/message_settings_page.dart';
import 'package:sales_app/ui/message/messages_page.dart';
import 'package:sales_app/widgets/app_nav_bar.dart';

void main() {
  late HttpClientAdapter originalAdapter;

  setUp(() {
    originalAdapter = ApiService.instance.dio.httpClientAdapter;
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(390, 844);
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
  });

  tearDown(() {
    ApiService.instance.dio.httpClientAdapter = originalAdapter;
  });

  group('模型', () {
    test('消息字段解析（ISO 与 epoch 毫秒时间、已读态、推送状态）', () {
      final m = SalesMessage.fromJson(messageJson(id: 'SN1234567890AB'));
      expect(m.messageId, 'SN1234567890AB');
      expect(m.notifyType, 'ORDER');
      expect(m.title, '订单审核通过');
      expect(m.content, '您的订单 SO-001 已审核通过');
      expect(m.linkType, 'ORDER');
      expect(m.linkId, 'SO-001');
      expect(m.isRead, isFalse);
      expect(m.pushStatus, 'SENT');
      expect(m.createTime, isNotNull);
      final byMillis = SalesMessage.fromJson(
        messageJson(createTime: 1730000000000),
      );
      expect(byMillis.createTime?.millisecondsSinceEpoch, 1730000000000);
      expect(byMillis.isRead, isFalse);
    });

    test('消息类型白名单深链：只解析白名单 + 带 linkId', () {
      expect(
        MessageDestination.parse('ORDER', 'SO-1')?.routePath,
        '/orders/SO-1',
      );
      expect(
        MessageDestination.parse('HANDOVER', 'JZ1')?.routePath,
        '/handover/JZ1',
      );
      expect(
        MessageDestination.parse('RETURN', 'TH1')?.routePath,
        '/return/TH1',
      );
      expect(MessageDestination.parse('RECEIPT', 'R1')?.routePath, '/receipts');
      expect(
        MessageDestination.parse('CUSTOMER_APPLICATION', 'CA1')?.routePath,
        '/customer-applies',
      );
      expect(
        MessageDestination.parse('CUSTOMER_CHANGE', 'CC1')?.routePath,
        '/customer-change/list',
      );
      expect(
        MessageDestination.parse('VISIT', 'VP1')?.routePath,
        '/visit/plan?planId=VP1',
      );
      // 白名单外类型 / 空 linkId → 不跳转只展示
      expect(MessageDestination.parse('SYSTEM', 'X'), isNull);
      expect(MessageDestination.parse('FOO', 'X'), isNull);
      expect(MessageDestination.parse('ORDER', ''), isNull);
      expect(MessageDestination.parse(null, 'X'), isNull);
      // 大小写不敏感、linkId 带空格裁剪
      expect(MessageDestination.parse('order', ' SO-2 ')?.linkId, 'SO-2');
    });

    test('类型中文名与列表时间展示', () {
      expect(MessageDestination.typeLabel('ORDER'), '订单');
      expect(MessageDestination.typeLabel('HANDOVER'), '交账');
      expect(MessageDestination.typeLabel('RECEIPT'), '收款');
      expect(MessageDestination.typeLabel('RETURN'), '退货');
      expect(MessageDestination.typeLabel('CUSTOMER_APPLICATION'), '客户申请');
      expect(MessageDestination.typeLabel('CUSTOMER_CHANGE'), '档案变更');
      expect(MessageDestination.typeLabel('VISIT'), '拜访');
      expect(MessageDestination.typeLabel('SYSTEM'), '系统');
      expect(MessageDestination.typeLabel('UNKNOWN'), '通知');

      final now = DateTime(2026, 10, 31, 12, 0);
      expect(
        formatMessageTime(DateTime(2026, 10, 31, 10, 2), now: now),
        '今天 10:02',
      );
      expect(
        formatMessageTime(DateTime(2026, 10, 30, 9, 5), now: now),
        '昨天 09:05',
      );
      expect(
        formatMessageTime(DateTime(2026, 8, 1, 8, 30), now: now),
        '08-01 08:30',
      );
      expect(
        formatMessageTime(DateTime(2025, 12, 31, 7, 0), now: now),
        '2025-12-31 07:00',
      );
      expect(
        formatMessageDetailTime(DateTime(2026, 10, 31, 10, 2)),
        '2026-10-31 10:02',
      );
    });

    test('推送设置解析：未保存的分类默认开启，公司推送状态独立', () {
      final settings = MessagePushSettings.fromJson({
        'pushEnabled': false,
        'typeSettings': {'ORDER': false, 'SYSTEM': true},
        'providerReady': false,
      });
      expect(settings.pushEnabled, isFalse);
      expect(settings.providerReady, isFalse);
      expect(settings.enabledFor('ORDER'), isFalse);
      expect(settings.enabledFor('SYSTEM'), isTrue);
      expect(settings.enabledFor('RECEIPT'), isTrue);
      expect(settings.copyWith(pushEnabled: true).pushEnabled, isTrue);
    });

    test('分页响应解析', () {
      final p = MessagePageData.fromJson({
        'records': [messageJson(), messageJson(isRead: true)],
        'total': 2,
        'unreadCount': 1,
        'pageNo': 1,
        'pageSize': 20,
      });
      expect(p.records, hasLength(2));
      expect(p.total, 2);
      expect(p.unreadCount, 1);
      expect(p.records[1].isRead, isTrue);
    });
  });

  group('服务', () {
    test('分页/未读/已读/详情请求体与响应解析', () async {
      final adapter = _RecordingAdapter([
        {
          'records': [messageJson(id: 'SN1234567890AB')],
          'total': 1,
          'unreadCount': 3,
          'pageNo': 1,
          'pageSize': 20,
        },
        {'unreadCount': 3},
        {'updated': 1, 'unreadCount': 2},
        {'updated': 3, 'unreadCount': 0},
        messageJson(),
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = MessageService(ApiService.instance);

      final page = await service.page(pageNo: 1, pageSize: 20, type: 'ORDER');
      expect(page.records.single.messageId, 'SN1234567890AB');
      expect(page.unreadCount, 3);
      expect(await service.unreadCount(), 3);
      expect(await service.read(['SN1', 'SN2']), 1);
      expect(await service.readAll(), 3);
      expect((await service.detail('SN1')).title, '订单审核通过');

      expect(adapter.requests.map((r) => r.path), [
        '/sales/app/message/page',
        '/sales/app/message/unread-count',
        '/sales/app/message/read',
        '/sales/app/message/read-all',
        '/sales/app/message/detail',
      ]);
      expect(adapter.requests[0].data, {
        'pageNo': 1,
        'pageSize': 20,
        'filters': {'type': 'ORDER'},
      });
      expect(adapter.requests[2].data, {
        'messageIds': ['SN1', 'SN2'],
      });
      expect(adapter.requests[4].data, {'messageId': 'SN1'});
    });

    test('未读筛选与推送令牌请求体', () async {
      final adapter = _RecordingAdapter([
        {
          'records': [messageJson()],
          'total': 1,
          'unreadCount': 1,
          'pageNo': 1,
          'pageSize': 20,
        },
        {'tokenId': 'PT1', 'pushEnabled': true},
        {'disabled': true},
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = MessageService(ApiService.instance);

      await service.page(pageNo: 1, unreadOnly: true);
      final reg = await service.registerToken(
        deviceId: 'DEV-1',
        platform: 'ANDROID',
        token: 'getui-token-abc123',
      );
      expect(reg['tokenId'], 'PT1');
      await service.disableToken(deviceId: 'DEV-1');

      expect(adapter.requests[0].data, {
        'pageNo': 1,
        'pageSize': 20,
        'filters': {'unreadOnly': true},
      });
      expect(adapter.requests[1].data, {
        'deviceId': 'DEV-1',
        'platform': 'ANDROID',
        'token': 'getui-token-abc123',
      });
      expect(adapter.requests[2].data, {'deviceId': 'DEV-1'});
    });

    test('推送设置查询与部分更新不传员工 ID', () async {
      final adapter = _RecordingAdapter([
        {
          'pushEnabled': true,
          'typeSettings': {'ORDER': true, 'SYSTEM': true},
          'providerReady': false,
        },
        {
          'pushEnabled': true,
          'typeSettings': {'ORDER': false, 'SYSTEM': true},
          'providerReady': false,
        },
      ]);
      ApiService.instance.dio.httpClientAdapter = adapter;
      final service = MessageService(ApiService.instance);

      final initial = await service.pushSettings();
      expect(initial.enabledFor('ORDER'), isTrue);
      expect(initial.providerReady, isFalse);
      final saved = await service.updatePushSettings(
        typeSettings: {'ORDER': false},
      );
      expect(saved.enabledFor('ORDER'), isFalse);

      expect(adapter.requests.map((r) => r.path), [
        '/sales/app/message/push-settings',
        '/sales/app/message/push-settings/update',
      ]);
      expect(adapter.requests[0].data, isEmpty);
      expect(adapter.requests[1].data, {
        'typeSettings': {'ORDER': false},
      });
      expect(adapter.requests[1].data, isNot(contains('employeeId')));
    });
  });

  group('消息设置', () {
    testWidgets('加载真实偏好，未开通推送有说明，分类保存成功', (tester) async {
      final service = _FakeMessageService();
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessageSettingsPage(service: service),
        ),
      );
      await _pumpAsync(tester);

      expect(find.text('消息设置'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_ios_new), findsOneWidget);
      expect(find.textContaining('公司尚未开通'), findsOneWidget);
      expect(find.textContaining('站内消息不受影响'), findsOneWidget);
      expect(
        tester
            .widget<Switch>(find.byKey(const Key('message-settings-master')))
            .value,
        isTrue,
      );

      await tester.tap(find.byKey(const Key('message-settings-type-ORDER')));
      await _pumpAsync(tester);
      expect(service.settingUpdates.single, {
        'typeSettings': {'ORDER': false},
      });
      expect(
        tester
            .widget<Switch>(
              find.byKey(const Key('message-settings-type-ORDER')),
            )
            .value,
        isFalse,
      );
      expect(service.settings.enabledFor('ORDER'), isFalse);
      expect(find.text('设置已保存'), findsOneWidget);
    });

    testWidgets('保存失败回滚 optimistic 开关并显示真实错误', (tester) async {
      final service = _FakeMessageService();
      service.settingsUpdateError = DioException(
        requestOptions: RequestOptions(
          path: '/sales/app/message/push-settings/update',
        ),
        type: DioExceptionType.unknown,
        message: '保存时断网',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessageSettingsPage(service: service),
        ),
      );
      await _pumpAsync(tester);

      await tester.tap(find.byKey(const Key('message-settings-master')));
      await _pumpAsync(tester);
      expect(
        tester
            .widget<Switch>(find.byKey(const Key('message-settings-master')))
            .value,
        isTrue,
      );
      expect(service.settings.pushEnabled, isTrue);
      expect(find.text('保存时断网'), findsOneWidget);
      expect(find.text('设置已保存'), findsNothing);
    });

    testWidgets('设置加载失败不伪造默认值，可重试恢复', (tester) async {
      final service = _FakeMessageService();
      service.settingsLoadError = StateError('读取设置失败');
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessageSettingsPage(service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.textContaining('读取设置失败'), findsOneWidget);
      expect(find.byKey(const Key('message-settings-master')), findsNothing);

      service.settingsLoadError = null;
      await tester.tap(find.text('重试'));
      await _pumpAsync(tester);
      expect(find.byKey(const Key('message-settings-master')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('消息中心列表', () {
    testWidgets('真实列表渲染：未读点、时间、筛选 chips 与全部未读数', (tester) async {
      final service = _FakeMessageService();
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessagesPage(service: service),
        ),
      );
      await _pumpAsync(tester);

      expect(find.text('订单审核通过'), findsOneWidget);
      expect(find.text('交账已确认'), findsOneWidget);
      // 两条消息时间不同（今天/昨天两个桶），各自只出现一次
      expect(find.text('今天 10:02'), findsOneWidget);
      expect(find.text('昨天 09:05'), findsOneWidget);
      // 全部 chip 未读数角标
      expect(find.text('5'), findsOneWidget);
      // 未读消息标题粗体
      final title = tester.widget<Text>(find.text('订单审核通过'));
      expect(title.style?.fontWeight, FontWeight.w600);

      // 筛选 chip → 真实 type 参数
      await tester.tap(find.byKey(const Key('messages-filter-ORDER')));
      await _pumpAsync(tester);
      expect(service.lastFilterType, 'ORDER');
      expect(service.pageNoCalls, [1, 1]);
    });

    testWidgets('点击未读消息回调 + 本地标记已读并扣减角标', (tester) async {
      final service = _FakeMessageService();
      final opened = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessagesPage(
            service: service,
            onOpenDetail: (id) async => opened.add(id),
          ),
        ),
      );
      await _pumpAsync(tester);

      await tester.tap(find.text('订单审核通过'));
      await _pumpAsync(tester);
      expect(opened, ['SN1']);
      // 未读角标 5 → 4；标题变已读态
      expect(find.text('4'), findsOneWidget);
      final title = tester.widget<Text>(find.text('订单审核通过'));
      expect(title.style?.fontWeight, FontWeight.w500);
    });

    testWidgets('全部已读：请求真实接口并清空角标', (tester) async {
      final service = _FakeMessageService();
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessagesPage(service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('5'), findsOneWidget);

      await tester.tap(find.byKey(const Key('messages-read-all')));
      await _pumpAsync(tester);
      expect(service.readAllCalled, isTrue);
      expect(find.text('5'), findsNothing);
      expect(find.text('已全部标记为已读'), findsOneWidget);
    });

    testWidgets('下拉触底加载下一页', (tester) async {
      final service = _FakeMessageService(
        records1: List.generate(
          20,
          (i) => messageJson(id: 'P1-$i', title: '第一页消息 $i', isRead: true),
        ),
        page2Count: 5,
        total: 25,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessagesPage(service: service),
        ),
      );
      await _pumpAsync(tester);
      await tester.drag(find.byType(ListView), const Offset(0, -2500));
      await _pumpAsync(tester);
      expect(service.pageNoCalls, contains(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('空态与错误重试', (tester) async {
      final service = _FakeMessageService(records1: const []);
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessagesPage(service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('暂无消息'), findsOneWidget);

      service.error = DioException(
        requestOptions: RequestOptions(path: '/sales/app/message/page'),
        type: DioExceptionType.unknown,
        message: '网络异常',
      );
      service.records1 = [messageJson()];
      // 同位置同类型重挂载会保留 State 不重新加载，先卸载再挂载触发重新走 initState
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessagesPage(service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('网络异常'), findsOneWidget);
      service.error = null;
      await tester.tap(find.text('重试'));
      await _pumpAsync(tester);
      expect(find.text('订单审核通过'), findsOneWidget);
    });

    testWidgets('默认入口经 GoRouter 进入 /message/:messageId', (tester) async {
      final service = _FakeMessageService();
      final router = GoRouter(
        initialLocation: '/messages',
        routes: [
          GoRoute(
            path: '/messages',
            builder: (_, __) => MessagesPage(service: service),
          ),
          GoRoute(
            path: '/message/:messageId',
            builder: (_, state) => Scaffold(
              body: Text('详情页 ${state.pathParameters['messageId']}'),
            ),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await _pumpAsync(tester);
      await tester.tap(find.text('订单审核通过'));
      await _pumpAsync(tester);
      expect(find.text('详情页 SN1'), findsOneWidget);
    });
  });

  group('消息详情', () {
    testWidgets('白名单深链展示「查看关联单据」并回调目标', (tester) async {
      MessageDestination? navigated;
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessageDetailPage(
            messageId: 'SN1',
            service: _FakeMessageService(),
            onNavigate: (d) => navigated = d,
          ),
        ),
      );
      await _pumpAsync(tester);

      expect(find.text('订单审核通过'), findsOneWidget);
      expect(find.textContaining('查看关联单据'), findsOneWidget);
      await tester.tap(find.byKey(const Key('message-detail-navigate')));
      expect(navigated?.linkType, 'ORDER');
      expect(navigated?.linkId, 'SO-001');
      expect(navigated?.routePath, '/orders/SO-001');
    });

    testWidgets('档案变更按深链显示编辑图标且消息分类不变', (tester) async {
      final json = messageJson(
        type: 'CUSTOMER_APPLICATION',
        title: '客户档案变更审核通过',
        linkType: 'CUSTOMER_CHANGE',
        linkId: 'CC1',
        isRead: true,
      );
      final service = _FakeMessageService(
        records1: [json],
        total: 1,
        json: json,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessagesPage(service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.byIcon(Icons.edit_note_outlined), findsOneWidget);
      expect(find.byIcon(Icons.person_add_alt_outlined), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessageDetailPage(
            messageId: 'SN1',
            service: service,
            onNavigate: (_) {},
          ),
        ),
      );
      await _pumpAsync(tester);
      expect(find.byIcon(Icons.edit_note_outlined), findsOneWidget);
      expect(find.byIcon(Icons.person_add_alt_outlined), findsNothing);
      expect(find.textContaining('客户申请 ·'), findsOneWidget);
      expect(find.text('查看关联单据（档案变更）'), findsOneWidget);
    });

    testWidgets('未识别深链（系统消息）只展示详情，不出现跳转按钮', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessageDetailPage(
            messageId: 'SN2',
            service: _FakeMessageService(
              json: messageJson(
                id: 'SN2',
                type: 'SYSTEM',
                title: '系统维护通知',
                linkType: null,
                linkId: null,
                isRead: true,
              ),
            ),
            onNavigate: (_) {},
          ),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('系统维护通知'), findsOneWidget);
      expect(find.textContaining('查看关联单据'), findsNothing);
    });

    testWidgets('深链根页面返回消息中心，再返回工作台，不 pop 空栈', (tester) async {
      final service = _FakeMessageService();
      final router = GoRouter(
        initialLocation: '/message/SN1',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, __) => const Scaffold(body: Text('工作台')),
          ),
          GoRoute(
            path: '/messages',
            builder: (_, __) => MessagesPage(service: service),
          ),
          GoRoute(
            path: '/message/:messageId',
            builder: (_, state) => MessageDetailPage(
              messageId: state.pathParameters['messageId']!,
              service: service,
            ),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(routerConfig: router, theme: SalesTheme.light),
      );
      await _pumpAsync(tester);
      expect(find.text('消息详情'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
      await tester.pumpAndSettle();
      expect(find.text('消息中心'), findsOneWidget);
      expect(find.byType(MessagesPage), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_ios_new).last);
      await tester.pumpAndSettle();
      expect(find.text('工作台'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('消息列表、详情、关联单据之间可逐层返回', (tester) async {
      final service = _FakeMessageService();
      final router = GoRouter(
        initialLocation: '/messages',
        routes: [
          GoRoute(
            path: '/messages',
            builder: (_, __) => MessagesPage(service: service),
          ),
          GoRoute(
            path: '/message/:messageId',
            builder: (context, state) => MessageDetailPage(
              messageId: state.pathParameters['messageId']!,
              service: service,
              onNavigate: (destination) => context.push(destination.routePath!),
            ),
          ),
          GoRoute(
            path: '/orders/:orderId',
            builder: (context, state) => Scaffold(
              body: AppNavBar(
                title: '订单详情 ${state.pathParameters['orderId']}',
                onBack: context.pop,
              ),
            ),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(routerConfig: router, theme: SalesTheme.light),
      );
      await _pumpAsync(tester);

      await tester.tap(find.text('订单审核通过'));
      await _pumpAsync(tester);
      expect(find.text('消息详情'), findsOneWidget);
      await tester.tap(find.byKey(const Key('message-detail-navigate')));
      await _pumpAsync(tester);
      expect(find.text('订单详情 SO-001'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_ios_new).last);
      await tester.pumpAndSettle();
      expect(find.text('消息详情'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new).last);
      await tester.pumpAndSettle();
      expect(find.text('消息中心'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('详情加载失败可重试', (tester) async {
      final service = _FakeMessageService();
      service.error = DioException(
        requestOptions: RequestOptions(path: '/sales/app/message/detail'),
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: RequestOptions(path: '/sales/app/message/detail'),
          data: {'message': '消息不存在'},
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SalesTheme.light,
          home: MessageDetailPage(messageId: 'SN9', service: service),
        ),
      );
      await _pumpAsync(tester);
      expect(find.text('消息不存在'), findsOneWidget);
      service.error = null;
      await tester.tap(find.text('重试'));
      await _pumpAsync(tester);
      expect(find.text('订单审核通过'), findsOneWidget);
    });
  });
}

Future<void> _pumpAsync(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Map<String, dynamic> messageJson({
  String id = 'SN1',
  String type = 'ORDER',
  String title = '订单审核通过',
  Object? createTime = '2026-10-31T10:02:00',
  String? linkType = 'ORDER',
  String? linkId = 'SO-001',
  bool isRead = false,
}) => {
  'messageId': id,
  'notifyType': type,
  'title': title,
  'content': '您的订单 SO-001 已审核通过',
  'linkType': linkType,
  'linkId': linkId,
  'isRead': isRead,
  'readAt': isRead ? '2026-10-31T10:05:00' : null,
  'pushStatus': 'SENT',
  'pushChannel': 'GETUI',
  'pushedAt': '2026-10-31T10:02:01',
  'pushError': null,
  'createTime': createTime,
  'remark': null,
};

class _FakeMessageService implements MessageService {
  Object? error;
  bool readAllCalled = false;
  String? lastFilterType;
  final List<int> pageNoCalls = [];
  List<Map<String, dynamic>> records1;
  int page2Count;
  int total;
  final Map<String, dynamic>? json;
  MessagePushSettings settings = const MessagePushSettings();
  Object? settingsLoadError;
  Object? settingsUpdateError;
  final List<Map<String, dynamic>> settingUpdates = [];

  _FakeMessageService({
    List<Map<String, dynamic>>? records1,
    this.page2Count = 1,
    int? total,
    this.json,
  }) : records1 =
           records1 ??
           [
             // 时间相对当天/前一天生成，保证「今天/昨天」桶断言与运行日期无关
             messageJson(createTime: _todayAt(hour: 10, minute: 2)),
             messageJson(
               id: 'SN2',
               type: 'HANDOVER',
               title: '交账已确认',
               isRead: true,
               createTime: _yesterdayAt(hour: 9, minute: 5),
             ),
           ],
       total = total ?? 2;

  @override
  Future<MessagePageData> page({
    int pageNo = 1,
    int pageSize = 20,
    bool unreadOnly = false,
    String type = '',
  }) async {
    if (error != null) throw error!;
    pageNoCalls.add(pageNo);
    lastFilterType = type;
    if (pageNo == 1) {
      return MessagePageData.fromJson({
        'records': records1,
        'total': total,
        'unreadCount': 5,
        'pageNo': 1,
        'pageSize': 20,
      });
    }
    final more = List.generate(
      page2Count,
      (i) => messageJson(
        id: 'M$pageNo-$i',
        title: '更多消息 $pageNo-$i',
        isRead: true,
      ),
    );
    return MessagePageData.fromJson({
      'records': more,
      'total': total,
      'unreadCount': 0,
      'pageNo': pageNo,
      'pageSize': 20,
    });
  }

  @override
  Future<int> unreadCount() async => 5;

  @override
  Future<int> read(List<String> messageIds) async => messageIds.length;

  @override
  Future<int> readAll() async {
    readAllCalled = true;
    return 0;
  }

  @override
  Future<SalesMessage> detail(String messageId) async {
    if (error != null) throw error!;
    return SalesMessage.fromJson(json ?? messageJson());
  }

  @override
  Future<MessagePushSettings> pushSettings() async {
    if (settingsLoadError != null) throw settingsLoadError!;
    return settings;
  }

  @override
  Future<MessagePushSettings> updatePushSettings({
    bool? pushEnabled,
    Map<String, bool>? typeSettings,
  }) async {
    settingUpdates.add({
      if (pushEnabled != null) 'pushEnabled': pushEnabled,
      if (typeSettings != null) 'typeSettings': typeSettings,
    });
    if (settingsUpdateError != null) throw settingsUpdateError!;
    settings = settings.copyWith(
      pushEnabled: pushEnabled,
      typeSettings: typeSettings == null
          ? null
          : {...settings.typeSettings, ...typeSettings},
    );
    return settings;
  }

  @override
  Future<Map<String, dynamic>> registerToken({
    required String deviceId,
    required String platform,
    required String token,
  }) async {
    return {'tokenId': 'PT1', 'pushEnabled': false};
  }

  @override
  Future<void> disableToken({required String deviceId}) async {}
}

/// 当天/前一天固定时刻的本地 ISO 时间（列表「今天/昨天」桶断言不受运行日期影响）。
String _todayAt({required int hour, required int minute}) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day, hour, minute).toIso8601String();
}

String _yesterdayAt({required int hour, required int minute}) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day - 1, hour, minute).toIso8601String();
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
