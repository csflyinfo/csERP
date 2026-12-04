import 'dart:io';

import 'package:flutter/services.dart';

class BiometricStatus {
  final bool available;
  final String reason;

  const BiometricStatus({required this.available, this.reason = ''});
}

class BiometricAuthException implements Exception {
  final String code;
  final String message;

  const BiometricAuthException(this.code, this.message);

  @override
  String toString() => message;
}

/// Android 系统指纹能力。生物特征只由系统安全组件处理，本端不读取、
/// 不保存指纹模板，也不以指纹替代服务端 JWT 有效期与权限校验。
class BiometricAuthService {
  BiometricAuthService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('sales_app/native_device');

  static final BiometricAuthService instance = BiometricAuthService();

  final MethodChannel _channel;

  bool get isSupported => Platform.isAndroid;

  Future<BiometricStatus> status() async {
    if (!isSupported) {
      return const BiometricStatus(available: false, reason: '当前设备不支持系统指纹登录');
    }
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getBiometricStatus',
      );
      return BiometricStatus(
        available: raw?['available'] == true,
        reason: raw?['reason']?.toString() ?? '',
      );
    } on PlatformException catch (e) {
      return BiometricStatus(
        available: false,
        reason: e.message ?? '无法读取设备指纹能力',
      );
    }
  }

  /// 返回 true 仅表示系统已验证指纹；用户主动取消返回 false。
  Future<bool> authenticate({String reason = '验证指纹以恢复本机登录会话'}) async {
    if (!isSupported) {
      throw const BiometricAuthException('unsupported', '当前设备不支持系统指纹登录');
    }
    try {
      return await _channel.invokeMethod<bool>('authenticateBiometric', {
            'reason': reason,
          }) ??
          false;
    } on PlatformException catch (e) {
      throw BiometricAuthException(e.code, e.message ?? '指纹验证失败，请重试');
    }
  }
}
