import 'package:dio/dio.dart';

import '../models/visit_record.dart';
import 'api_service.dart';
import 'receipt_proof_picker.dart';

/// 通用图片上传：POST /sales/app/upload/image，bizType 由服务端限定
/// （CUSTOMER/VISIT/RECEIPT/RETURN）。返回真实 url 与 objectKey，
/// objectKey 由服务端按人员/类型限定命名空间。
class SalesAppPhotoUploader {
  final ApiService _api;

  SalesAppPhotoUploader(this._api);
  static final SalesAppPhotoUploader instance = SalesAppPhotoUploader(
    ApiService.instance,
  );

  Future<VisitPhoto> upload({
    required String bizType,
    required ReceiptProofFile file,
  }) async {
    if (bizType.isEmpty) throw const FormatException('上传类型不能为空');
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) throw const FormatException('图片为空，请重新拍摄');
    if (bytes.length > 5 * 1024 * 1024) {
      throw const FormatException('图片不能超过 5MB');
    }
    final extension = file.name.toLowerCase().split('.').last;
    final subtype = switch (extension) {
      'jpg' || 'jpeg' => 'jpeg',
      'png' => 'png',
      'gif' => 'gif',
      'webp' => 'webp',
      _ => throw const FormatException('仅支持 JPG、PNG、GIF 或 WebP 图片'),
    };
    final form = FormData.fromMap({
      'bizType': bizType,
      'file': MultipartFile.fromBytes(
        bytes,
        filename: file.name,
        contentType: DioMediaType('image', subtype),
      ),
    });
    final data = await _api.upload('/sales/app/upload/image', form);
    if (data is! Map) throw const FormatException('图片上传响应格式不正确');
    final photo = VisitPhoto.fromJson(Map<String, dynamic>.from(data));
    if (photo.url.isEmpty || photo.objectKey.isEmpty) {
      throw const FormatException('图片上传未返回对象地址');
    }
    return photo;
  }
}
