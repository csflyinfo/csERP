import 'dart:io';

import 'package:flutter/services.dart';

/// 业务员端原生设备能力：拨号 / 外部地图导航 / 单次定位。
///
/// 不新增第三方插件：全部委托 [sales_app/native_device] MethodChannel，
/// 由 Android MainActivity 用系统 API 实现（ACTION_DIAL / geo Intent /
/// LocationManager 单次请求）。不可用一律抛可辨识异常，绝不伪成功。

/// 单次定位结果（真实坐标与精度，非法/空定位在解析层被拒绝，不猜 0）。
class DeviceLocation {
  const DeviceLocation({
    required this.latitude,
    required this.longitude,
    this.accuracy,
    required this.provider,
    this.timestamp,
  });

  final double latitude;
  final double longitude;

  /// 精度半径（米）。原生未返回（<=0/缺失）时为 null，不伪造 0。
  final double? accuracy;

  /// 定位方式，如 gps / network / fused / passive。
  final String provider;

  /// 定位时刻（原生 epoch 毫秒）。缺失时为 null，不猜当前时间。
  final DateTime? timestamp;

  /// 解析原生返回 map；经纬度缺失、非有限数或 (0,0) 均视为无效返回 null。
  static DeviceLocation? tryParse(Map<Object?, Object?> raw) {
    final lat = raw['latitude'];
    final lng = raw['longitude'];
    if (lat is! num || lng is! num) return null;
    final latD = lat.toDouble();
    final lngD = lng.toDouble();
    if (!latD.isFinite || !lngD.isFinite) return null;
    if (latD == 0.0 && lngD == 0.0) return null; // 0,0 是无效定位，不是真实坐标
    final accuracy = raw['accuracy'];
    final provider = raw['provider'];
    final timestamp = raw['timestamp'];
    return DeviceLocation(
      latitude: latD,
      longitude: lngD,
      accuracy: accuracy is num && accuracy.toDouble() > 0
          ? accuracy.toDouble()
          : null,
      provider: provider is String && provider.isNotEmpty
          ? provider
          : 'unknown',
      timestamp: timestamp is num
          ? DateTime.fromMillisecondsSinceEpoch(timestamp.toInt())
          : null,
    );
  }
}

/// 设备缺少对应外部应用（拨号器 / 地图），能力不可用。
class DeviceCapabilityUnavailable implements Exception {
  const DeviceCapabilityUnavailable(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'DeviceCapabilityUnavailable($code): $message';
}

/// 定位权限被拒绝。permanentlyDenied=true 表示「不再询问」/永久拒绝，
/// 需用户到系统设置里手动开启。
class LocationPermissionException implements Exception {
  const LocationPermissionException({
    required this.permanentlyDenied,
    required this.message,
  });

  final bool permanentlyDenied;
  final String message;

  @override
  String toString() => message;
}

/// 系统定位服务（GPS/网络开关）未开启。
class LocationServiceDisabledException implements Exception {
  const LocationServiceDisabledException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 单次定位超时未拿到真实 fix。
class LocationTimeoutException implements Exception {
  const LocationTimeoutException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 其他定位失败（无 provider、解析无效、请求冲突等）。
class LocationFailedException implements Exception {
  const LocationFailedException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 设备能力服务入口。Android 原生实现；非 Android 平台直接抛 [FormatException]。
class NativeDeviceService {
  NativeDeviceService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('sales_app/native_device');

  static final NativeDeviceService instance = NativeDeviceService();

  final MethodChannel _channel;

  /// 原生能力是否可用（仅 Android 实现）。单元测试可子类覆盖为 true。
  bool get isSupported => Platform.isAndroid;

  /// 打开系统拨号盘（不直接拨号，无需 CALL_PHONE 权限）。
  ///
  /// 号码非法抛 [FormatException]；设备无拨号应用抛
  /// [DeviceCapabilityUnavailable]（code=no_dial_handler）。
  Future<bool> dial(String phone) async {
    _ensureAndroid();
    final clean = phone.replaceAll(RegExp(r'[^0-9+#*;,]'), '');
    if (clean.isEmpty || !clean.contains(RegExp(r'\d'))) {
      throw const FormatException('号码无效，无法拨号');
    }
    try {
      return await _channel.invokeMethod<bool>('dial', {'phone': clean}) ??
          false;
    } on PlatformException catch (e) {
      throw switch (e.code) {
        'invalid_phone' => const FormatException('号码无效，无法拨号'),
        'no_dial_handler' => const DeviceCapabilityUnavailable(
          'no_dial_handler',
          '设备没有可用的拨号应用',
        ),
        _ => DeviceCapabilityUnavailable(
          e.code,
          '无法打开拨号盘：${e.message ?? e.code}',
        ),
      };
    }
  }

  /// 调用系统地图（geo: Intent）导航到真实经纬度。
  ///
  /// 经纬度超出合法范围抛 [FormatException]；设备无地图应用抛
  /// [DeviceCapabilityUnavailable]（code=no_map_handler）。
  Future<bool> openMapNavigation({
    required double latitude,
    required double longitude,
    String label = '',
  }) async {
    _ensureAndroid();
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180) {
      throw const FormatException('经纬度超出合法范围，无法导航');
    }
    try {
      return await _channel.invokeMethod<bool>('openMapNavigation', {
            'latitude': latitude,
            'longitude': longitude,
            'label': label,
          }) ??
          false;
    } on PlatformException catch (e) {
      throw switch (e.code) {
        'invalid_coordinates' => const FormatException('经纬度超出合法范围，无法导航'),
        'no_map_handler' => const DeviceCapabilityUnavailable(
          'no_map_handler',
          '设备没有可用的地图应用，无法导航',
        ),
        _ => DeviceCapabilityUnavailable(
          e.code,
          '无法打开地图导航：${e.message ?? e.code}',
        ),
      };
    }
  }

  /// 打开 Android 系统分享面板。返回 true 仅表示面板已成功调出，
  /// 不代表接收方已经收到内容。
  Future<bool> shareText({required String text, String subject = ''}) async {
    _ensureAndroid();
    final content = text.trim();
    if (content.isEmpty) throw const FormatException('分享内容不能为空');
    try {
      return await _channel.invokeMethod<bool>('shareText', {
            'text': content,
            'subject': subject.trim(),
          }) ??
          false;
    } on PlatformException catch (e) {
      throw DeviceCapabilityUnavailable(
        e.code,
        e.code == 'no_share_handler'
            ? '设备没有可用的分享应用'
            : '无法打开系统分享：${e.message ?? e.code}',
      );
    }
  }

  /// 单次定位：仅在本方法被显式调用时才请求权限并采集一次。
  ///
  /// 可区分错误：
  /// - [LocationPermissionException]：权限拒绝 / 永久拒绝
  /// - [LocationServiceDisabledException]：系统定位开关关闭
  /// - [LocationTimeoutException]：超时
  /// - [LocationFailedException]：无 provider / 请求冲突 / 原生异常
  Future<DeviceLocation> getCurrentLocation({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    _ensureAndroid();
    final seconds = timeout.inSeconds.clamp(3, 60).toDouble();
    try {
      // 原生只在权限授予、真正开始采集后计时。这里不能再加独立 deadline，
      // 否则用户阅读系统权限弹窗时会被误报成定位超时。
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getCurrentLocation',
        {'timeoutSeconds': seconds},
      );
      final location = DeviceLocation.tryParse(raw ?? const {});
      if (location == null) {
        throw const LocationFailedException('invalid_fix', '定位结果无效，请重试');
      }
      return location;
    } on PlatformException catch (e) {
      throw switch (e.code) {
        'permission_denied' => const LocationPermissionException(
          permanentlyDenied: false,
          message: '定位权限被拒绝，请允许管理通使用定位',
        ),
        'permission_denied_forever' => const LocationPermissionException(
          permanentlyDenied: true,
          message: '定位权限已被永久拒绝，请到系统设置中开启定位权限',
        ),
        'location_disabled' => const LocationServiceDisabledException(
          '系统定位服务未开启，请打开定位后重试',
        ),
        'timeout' => const LocationTimeoutException('定位超时，请到开阔地带或检查定位开关后重试'),
        'no_provider' => const LocationFailedException(
          'no_provider',
          '设备当前没有可用的定位方式',
        ),
        'already_active' => const LocationFailedException(
          'already_active',
          '上一次定位请求尚未结束',
        ),
        _ => LocationFailedException(e.code, '定位失败：${e.message ?? e.code}'),
      };
    }
  }

  void _ensureAndroid() {
    if (!isSupported) {
      throw const FormatException('当前设备不支持该能力');
    }
  }
}
