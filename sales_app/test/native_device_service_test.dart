import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/services/native_device_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('sales_app/native_device');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  // 测试宿主非 Android，子类覆盖 isSupported 以通过平台闸门
  final service = _NativeDeviceServiceForTest(channel: channel);

  Future<Object?>? Function(MethodCall call)? handler;

  setUp(() {
    messenger.setMockMethodCallHandler(channel, (call) => handler?.call(call));
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    handler = null;
  });

  PlatformException error(String code, [String message = '']) =>
      PlatformException(code: code, message: message);

  group('DeviceLocation.tryParse 坐标解析', () {
    test('真实坐标完整解析', () {
      final loc = DeviceLocation.tryParse({
        'latitude': 31.2304,
        'longitude': 121.4737,
        'accuracy': 12.5,
        'provider': 'gps',
        'timestamp': 1700000000000,
      });
      expect(loc, isNotNull);
      expect(loc!.latitude, 31.2304);
      expect(loc.longitude, 121.4737);
      expect(loc.accuracy, 12.5);
      expect(loc.provider, 'gps');
      expect(loc.timestamp, DateTime.fromMillisecondsSinceEpoch(1700000000000));
    });

    test('缺失经纬度返回 null，不猜 0', () {
      expect(DeviceLocation.tryParse({'accuracy': 5}), isNull);
      expect(DeviceLocation.tryParse(const {}), isNull);
    });

    test('0,0 视为无效定位返回 null', () {
      expect(
        DeviceLocation.tryParse({'latitude': 0, 'longitude': 0, 'accuracy': 5}),
        isNull,
      );
    });

    test('非有限数值返回 null', () {
      expect(
        DeviceLocation.tryParse({'latitude': double.nan, 'longitude': 1.0}),
        isNull,
      );
      expect(
        DeviceLocation.tryParse({
          'latitude': double.infinity,
          'longitude': 1.0,
        }),
        isNull,
      );
    });

    test('精度缺失/<=0 为 null，不猜 0；时间戳缺失为 null，不猜当前时间', () {
      final loc = DeviceLocation.tryParse({
        'latitude': 31.0,
        'longitude': 121.0,
      });
      expect(loc, isNotNull);
      expect(loc!.accuracy, isNull);
      expect(loc.timestamp, isNull);
      expect(loc.provider, 'unknown');

      final loc2 = DeviceLocation.tryParse({
        'latitude': 31.0,
        'longitude': 121.0,
        'accuracy': 0,
      });
      expect(loc2!.accuracy, isNull);
    });
  });

  group('dial 拨号', () {
    test('合法号码：调用原生并返回 true', () async {
      handler = (call) async {
        expect(call.method, 'dial');
        expect(call.arguments, {'phone': '13800138000'});
        return true;
      };
      expect(await service.dial('13800138000'), isTrue);
    });

    test('非法号码（空/无数字）：本地校验抛 FormatException，不调用原生', () async {
      var called = false;
      handler = (call) async {
        called = true;
        return true;
      };
      for (final bad in ['', 'abc', '---', '   ']) {
        expect(() => service.dial(bad), throwsFormatException);
      }
      expect(called, isFalse);
    });

    test('无拨号应用：映射为 DeviceCapabilityUnavailable(no_dial_handler)', () async {
      handler = (call) async => throw error('no_dial_handler', '设备没有可用的拨号应用');
      expect(
        () => service.dial('13800138000'),
        throwsA(
          isA<DeviceCapabilityUnavailable>().having(
            (e) => e.code,
            'code',
            'no_dial_handler',
          ),
        ),
      );
    });

    test('原生 invalid_phone：映射为 FormatException', () async {
      handler = (call) async => throw error('invalid_phone');
      expect(() => service.dial('138'), throwsFormatException);
    });

    test('未知原生错误：映射为 DeviceCapabilityUnavailable 且透传 message', () async {
      handler = (call) async => throw error('dial_failed', '系统繁忙');
      expect(
        () => service.dial('13800138000'),
        throwsA(
          isA<DeviceCapabilityUnavailable>()
              .having((e) => e.code, 'code', 'dial_failed')
              .having((e) => e.message, 'message', contains('系统繁忙')),
        ),
      );
    });
  });

  group('openMapNavigation 外部导航', () {
    test('合法经纬度：调用原生并返回 true', () async {
      handler = (call) async {
        expect(call.method, 'openMapNavigation');
        expect(call.arguments['latitude'], 31.2304);
        expect(call.arguments['longitude'], 121.4737);
        expect(call.arguments['label'], '张记便利店');
        return true;
      };
      expect(
        await service.openMapNavigation(
          latitude: 31.2304,
          longitude: 121.4737,
          label: '张记便利店',
        ),
        isTrue,
      );
    });

    test('越界经纬度：本地校验抛 FormatException，不调用原生', () async {
      var called = false;
      handler = (call) async {
        called = true;
        return true;
      };
      expect(
        () => service.openMapNavigation(latitude: 91, longitude: 121),
        throwsFormatException,
      );
      expect(
        () => service.openMapNavigation(latitude: 31, longitude: -181),
        throwsFormatException,
      );
      expect(
        () => service.openMapNavigation(latitude: double.nan, longitude: 121),
        throwsFormatException,
      );
      expect(called, isFalse);
    });

    test('边界值 90/-180 合法', () async {
      handler = (call) async => true;
      expect(
        await service.openMapNavigation(latitude: 90, longitude: -180),
        isTrue,
      );
    });

    test('无地图应用：映射为 DeviceCapabilityUnavailable(no_map_handler)', () async {
      handler = (call) async => throw error('no_map_handler');
      expect(
        () => service.openMapNavigation(latitude: 31, longitude: 121),
        throwsA(
          isA<DeviceCapabilityUnavailable>().having(
            (e) => e.code,
            'code',
            'no_map_handler',
          ),
        ),
      );
    });

    test('未知错误：映射为 DeviceCapabilityUnavailable', () async {
      handler = (call) async => throw error('map_launch_failed', '启动失败');
      expect(
        () => service.openMapNavigation(latitude: 31, longitude: 121),
        throwsA(isA<DeviceCapabilityUnavailable>()),
      );
    });
  });

  group('shareText 系统分享', () {
    test('调用原生系统分享并透传真实单据文本', () async {
      handler = (call) async {
        expect(call.method, 'shareText');
        expect(call.arguments, {
          'text': '订单号：SO-1\n客户：门店一',
          'subject': '销售订单 SO-1',
        });
        return true;
      };
      expect(
        await service.shareText(text: '订单号：SO-1\n客户：门店一', subject: '销售订单 SO-1'),
        isTrue,
      );
    });

    test('空内容在本地拒绝，不调用原生', () async {
      var called = false;
      handler = (call) async {
        called = true;
        return true;
      };
      expect(() => service.shareText(text: '  '), throwsFormatException);
      expect(called, isFalse);
    });

    test('无分享应用返回明确能力错误，不伪报已分享', () async {
      handler = (call) async => throw error('no_share_handler');
      expect(
        () => service.shareText(text: 'SO-1'),
        throwsA(
          isA<DeviceCapabilityUnavailable>()
              .having((e) => e.code, 'code', 'no_share_handler')
              .having((e) => e.message, 'message', contains('没有可用的分享应用')),
        ),
      );
    });
  });

  group('getCurrentLocation 单次定位', () {
    test('成功：真实坐标 + 精度 + provider + 时间戳', () async {
      handler = (call) async {
        expect(call.method, 'getCurrentLocation');
        expect(call.arguments['timeoutSeconds'], 15.0);
        return {
          'latitude': 31.2304,
          'longitude': 121.4737,
          'accuracy': 8.0,
          'provider': 'gps',
          'timestamp': 1700000000000,
        };
      };
      final loc = await service.getCurrentLocation();
      expect(loc.latitude, 31.2304);
      expect(loc.longitude, 121.4737);
      expect(loc.accuracy, 8.0);
      expect(loc.provider, 'gps');
      expect(loc.timestamp, DateTime.fromMillisecondsSinceEpoch(1700000000000));
    });

    test('原生返回 0,0：解析拒绝，抛 LocationFailedException(invalid_fix)', () async {
      handler = (call) async => {'latitude': 0, 'longitude': 0, 'accuracy': 5};
      expect(
        () => service.getCurrentLocation(),
        throwsA(
          isA<LocationFailedException>().having(
            (e) => e.code,
            'code',
            'invalid_fix',
          ),
        ),
      );
    });

    test('原生返回空 map：抛 LocationFailedException，不猜 0', () async {
      handler = (call) async => const {};
      expect(
        () => service.getCurrentLocation(),
        throwsA(isA<LocationFailedException>()),
      );
    });

    test('permission_denied：映射为 LocationPermissionException(非永久)', () async {
      handler = (call) async => throw error('permission_denied');
      expect(
        () => service.getCurrentLocation(),
        throwsA(
          isA<LocationPermissionException>().having(
            (e) => e.permanentlyDenied,
            'permanentlyDenied',
            false,
          ),
        ),
      );
    });

    test('permission_denied_forever：映射为永久拒绝', () async {
      handler = (call) async => throw error('permission_denied_forever');
      expect(
        () => service.getCurrentLocation(),
        throwsA(
          isA<LocationPermissionException>().having(
            (e) => e.permanentlyDenied,
            'permanentlyDenied',
            true,
          ),
        ),
      );
    });

    test('location_disabled：映射为 LocationServiceDisabledException', () async {
      handler = (call) async => throw error('location_disabled');
      expect(
        () => service.getCurrentLocation(),
        throwsA(isA<LocationServiceDisabledException>()),
      );
    });

    test('timeout：映射为 LocationTimeoutException', () async {
      handler = (call) async => throw error('timeout');
      expect(
        () => service.getCurrentLocation(),
        throwsA(isA<LocationTimeoutException>()),
      );
    });

    test('no_provider：映射为 LocationFailedException(no_provider)', () async {
      handler = (call) async => throw error('no_provider');
      expect(
        () => service.getCurrentLocation(),
        throwsA(
          isA<LocationFailedException>().having(
            (e) => e.code,
            'code',
            'no_provider',
          ),
        ),
      );
    });

    test(
      'already_active：映射为 LocationFailedException(already_active)',
      () async {
        handler = (call) async => throw error('already_active');
        expect(
          () => service.getCurrentLocation(),
          throwsA(
            isA<LocationFailedException>().having(
              (e) => e.code,
              'code',
              'already_active',
            ),
          ),
        );
      },
    );

    test('未知错误：映射为 LocationFailedException 透传 code', () async {
      handler = (call) async => throw error('boom', '内部错误');
      expect(
        () => service.getCurrentLocation(),
        throwsA(
          isA<LocationFailedException>().having((e) => e.code, 'code', 'boom'),
        ),
      );
    });

    testWidgets('系统权限弹窗等待超过定位超时后仍采用真实拒绝结果', (tester) async {
      final nativeResult = Completer<Object?>();
      handler = (call) => nativeResult.future;

      final result = service.getCurrentLocation(
        timeout: const Duration(seconds: 3),
      );
      // 用户阅读系统权限弹窗不属于定位采集中，不能触发 Dart 的独立超时。
      await tester.pump(const Duration(seconds: 30));
      nativeResult.completeError(error('permission_denied'));

      await expectLater(
        result,
        throwsA(
          isA<LocationPermissionException>().having(
            (e) => e.permanentlyDenied,
            'permanentlyDenied',
            false,
          ),
        ),
      );
    });
  });
}

class _NativeDeviceServiceForTest extends NativeDeviceService {
  _NativeDeviceServiceForTest({required super.channel});

  @override
  bool get isSupported => true;
}
