import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/services/native_device_service.dart';
import 'package:sales_app/services/visit_location_gateway.dart';

void main() {
  group('NativeVisitLocationGateway', () {
    test('透传真实坐标精度和原生采集时间', () async {
      final timestamp = DateTime.now();
      final gateway = NativeVisitLocationGateway(
        devices: _FakeDeviceService(
          fix: DeviceLocation(
            latitude: 30.2,
            longitude: 120.1,
            accuracy: 12.5,
            provider: 'gps',
            timestamp: timestamp,
          ),
        ),
      );

      final location = await gateway.locate();

      expect(location.latitude, 30.2);
      expect(location.longitude, 120.1);
      expect(location.accuracy, 12.5);
      expect(location.referenceTime, timestamp.toIso8601String());
    });

    test('九小时前的系统缓存定位必须拒绝，不能作为本次签到坐标', () async {
      final gateway = NativeVisitLocationGateway(
        devices: _FakeDeviceService(
          fix: DeviceLocation(
            latitude: 31.24,
            longitude: 121.48,
            accuracy: 1,
            provider: 'gps',
            timestamp: DateTime.now().subtract(const Duration(hours: 9)),
          ),
        ),
      );

      await expectLater(
        gateway.locate(),
        throwsA(
          isA<VisitLocationException>()
              .having((e) => e.kind, 'kind', VisitLocationFailure.timeout)
              .having((e) => e.message, 'message', contains('已过期')),
        ),
      );
    });

    test('明显晚于设备当前时间的定位必须拒绝', () async {
      final gateway = NativeVisitLocationGateway(
        devices: _FakeDeviceService(
          fix: DeviceLocation(
            latitude: 31.24,
            longitude: 121.48,
            accuracy: 1,
            provider: 'gps',
            timestamp: DateTime.now().add(const Duration(hours: 1)),
          ),
        ),
      );

      await expectLater(
        gateway.locate(),
        throwsA(
          isA<VisitLocationException>()
              .having((e) => e.kind, 'kind', VisitLocationFailure.timeout)
              .having((e) => e.message, 'message', contains('时间异常')),
        ),
      );
    });

    test('原生缺少采集时间时明确失败，不用当前时间补齐', () async {
      final gateway = NativeVisitLocationGateway(
        devices: _FakeDeviceService(
          fix: const DeviceLocation(
            latitude: 30.2,
            longitude: 120.1,
            provider: 'gps',
          ),
        ),
      );

      await expectLater(
        gateway.locate(),
        throwsA(
          isA<VisitLocationException>()
              .having((e) => e.kind, 'kind', VisitLocationFailure.timeout)
              .having((e) => e.message, 'message', contains('缺少采集时间')),
        ),
      );
    });

    test('权限拒绝、服务关闭、超时、定位失败映射为可辨识异常', () async {
      final cases = <(Object, VisitLocationFailure)>[
        (
          const LocationPermissionException(
            permanentlyDenied: false,
            message: '定位权限被拒绝',
          ),
          VisitLocationFailure.permissionDenied,
        ),
        (
          const LocationServiceDisabledException('系统定位已关闭'),
          VisitLocationFailure.serviceDisabled,
        ),
        (const LocationTimeoutException('定位超时'), VisitLocationFailure.timeout),
        (
          const LocationFailedException('no_provider', '没有定位提供者'),
          VisitLocationFailure.timeout,
        ),
        (const FormatException('当前平台不支持定位'), VisitLocationFailure.unavailable),
      ];
      for (final (error, expected) in cases) {
        final gateway = NativeVisitLocationGateway(
          devices: _FakeDeviceService(error: error),
        );
        await expectLater(
          gateway.locate(),
          throwsA(
            isA<VisitLocationException>().having(
              (e) => e.kind,
              'kind',
              expected,
            ),
          ),
        );
      }
    });
  });
}

class _FakeDeviceService extends NativeDeviceService {
  final DeviceLocation? fix;
  final Object? error;

  _FakeDeviceService({this.fix, this.error});

  @override
  Future<DeviceLocation> getCurrentLocation({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (error != null) throw error!;
    return fix!;
  }
}
