/// 定位能力抽象边界。
///
/// 签到/拓店定位只认 VisitLocationGateway 给出的真实坐标（含精度与
/// 采集时间）；默认实现 UnavailableVisitLocationGateway 仅声明接口、
/// 明确抛「定位能力待接入」异常，绝不伪造 0,0 坐标。
/// 原生实现（高德/系统定位）由主线程接入后在构造处注入。
library;

import 'native_device_service.dart';

/// 一次真实定位结果。accuracy 单位米；referenceTime 为采集时刻
/// （ISO-8601），服务端以此判断定位是否新鲜，页面不得自行生成。
class VisitLocation {
  final double longitude;
  final double latitude;
  final double? accuracy;
  final String referenceTime;

  const VisitLocation({
    required this.longitude,
    required this.latitude,
    this.accuracy,
    this.referenceTime = '',
  });
}

enum VisitLocationFailure {
  /// 能力未接入（默认实现即此态）。
  unavailable,

  /// 用户拒绝定位权限。
  permissionDenied,

  /// 系统定位服务被关闭。
  serviceDisabled,

  /// 定位超时/失败。
  timeout,
}

class VisitLocationException implements Exception {
  final VisitLocationFailure kind;
  final String message;

  const VisitLocationException(this.kind, this.message);

  @override
  String toString() => 'VisitLocationException($kind): $message';
}

/// 可注入的定位边界：页面/服务只依赖此抽象，便于测试注入假定位。
abstract class VisitLocationGateway {
  Future<VisitLocation> locate();
}

/// 生产环境单次定位适配器：只在用户主动签到、离店或维护门店坐标时调用。
/// 不读取后台轨迹，不把系统缓存时间替换为当前时间。
class NativeVisitLocationGateway implements VisitLocationGateway {
  NativeVisitLocationGateway({NativeDeviceService? devices})
    : _devices = devices ?? NativeDeviceService.instance;

  static final NativeVisitLocationGateway instance =
      NativeVisitLocationGateway();

  final NativeDeviceService _devices;

  @override
  Future<VisitLocation> locate() async {
    try {
      final fix = await _devices.getCurrentLocation();
      final timestamp = fix.timestamp;
      if (timestamp == null) {
        throw const VisitLocationException(
          VisitLocationFailure.timeout,
          '定位结果缺少采集时间，请重新定位',
        );
      }
      final age = DateTime.now().difference(timestamp);
      if (age > const Duration(minutes: 2)) {
        throw const VisitLocationException(
          VisitLocationFailure.timeout,
          '定位结果已过期，请重新定位',
        );
      }
      if (age < const Duration(minutes: -1)) {
        throw const VisitLocationException(
          VisitLocationFailure.timeout,
          '定位时间异常，请检查设备时间后重试',
        );
      }
      return VisitLocation(
        longitude: fix.longitude,
        latitude: fix.latitude,
        accuracy: fix.accuracy,
        referenceTime: timestamp.toIso8601String(),
      );
    } on VisitLocationException {
      rethrow;
    } on LocationPermissionException catch (e) {
      throw VisitLocationException(
        VisitLocationFailure.permissionDenied,
        e.message,
      );
    } on LocationServiceDisabledException catch (e) {
      throw VisitLocationException(
        VisitLocationFailure.serviceDisabled,
        e.message,
      );
    } on LocationTimeoutException catch (e) {
      throw VisitLocationException(VisitLocationFailure.timeout, e.message);
    } on LocationFailedException catch (e) {
      throw VisitLocationException(VisitLocationFailure.timeout, e.message);
    } on FormatException catch (e) {
      throw VisitLocationException(VisitLocationFailure.unavailable, e.message);
    }
  }
}

/// 默认实现：不接入原生定位前只声明能力，禁止伪签到。
class UnavailableVisitLocationGateway implements VisitLocationGateway {
  const UnavailableVisitLocationGateway();

  @override
  Future<VisitLocation> locate() async {
    throw const VisitLocationException(
      VisitLocationFailure.unavailable,
      '定位能力待接入，请升级客户端后重试',
    );
  }
}

/// 把任意异常归一为 VisitLocationException（权限/关闭/超时细分），
/// 未知异常归 unavailable 之外的 timeout，避免页面吞 Raw 异常。
VisitLocationException normalizeLocationError(Object error) {
  if (error is VisitLocationException) return error;
  final message = error.toString();
  if (message.contains('permission') || message.contains('权限')) {
    return const VisitLocationException(
      VisitLocationFailure.permissionDenied,
      '定位权限被拒绝，请在系统设置中允许管理通使用位置',
    );
  }
  if (message.contains('disabled') || message.contains('关闭')) {
    return const VisitLocationException(
      VisitLocationFailure.serviceDisabled,
      '系统定位服务已关闭，请开启后重试',
    );
  }
  return const VisitLocationException(
    VisitLocationFailure.timeout,
    '定位超时或失败，请稍后重试',
  );
}
