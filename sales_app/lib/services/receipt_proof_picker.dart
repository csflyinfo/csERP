import 'dart:io';

import 'package:flutter/services.dart';

/// 原生相机/相册返回的临时图片。只保留文件，不在草稿中持久化二进制。
class ReceiptProofFile {
  final String path;
  final String name;

  const ReceiptProofFile({required this.path, required this.name});

  Future<Uint8List> readAsBytes() => File(path).readAsBytes();
}

/// 可替换的凭证采集边界，Widget 测试不依赖模拟器相机。
abstract class ReceiptProofPicker {
  Future<ReceiptProofFile?> pick({required bool fromCamera});
}

/// 不新增第三方插件，由 Android MainActivity 调系统相机/相册并压缩图片。
/// 权限只在业务员主动点击拍照时申请，不涉及后台采集或定位。
class MethodChannelReceiptProofPicker implements ReceiptProofPicker {
  static const _channel = MethodChannel('sales_app/receipt_proof');

  const MethodChannelReceiptProofPicker();

  @override
  Future<ReceiptProofFile?> pick({required bool fromCamera}) async {
    if (!Platform.isAndroid) {
      throw const FormatException('当前设备暂不支持系统相机/相册采集');
    }
    try {
      final path = await _channel.invokeMethod<String>('pickImage', {
        'fromCamera': fromCamera,
        'maxDimension': 1920,
        'quality': 85,
      });
      if (path == null || path.isEmpty) return null;
      return ReceiptProofFile(
        path: path,
        name: path.split(RegExp(r'[\\/]')).last,
      );
    } on PlatformException catch (e) {
      final message = switch (e.code) {
        'camera_access_denied' => '相机权限被拒绝，请到系统设置中允许管理通使用相机',
        'photo_access_denied' => '相册访问被拒绝，请重新选择并允许访问照片',
        'no_available_camera' => '设备没有可用相机，请改用相册上传付款截图',
        'already_active' => '上一次图片选择尚未结束，请稍候再试',
        _ => '无法获取凭证图片：${e.message ?? e.code}',
      };
      throw FormatException(message);
    } catch (e) {
      throw FormatException('无法获取凭证图片：$e');
    }
  }
}
