import 'package:dio/dio.dart';

import '../models/receipt.dart';
import 'api_service.dart';
import 'receipt_proof_picker.dart';

/// 收款登记只调用真实服务端；二维码、凭证和金额均不代表已到账或已核销。
class ReceiptService {
  final ApiService _api;

  ReceiptService(this._api);
  static final ReceiptService instance = ReceiptService(ApiService.instance);

  Future<List<ReceiptAccount>> accounts() async {
    final data = await _api.post('/sales/app/receipt/accounts', body: {});
    if (data is! List) throw const FormatException('收款账户响应格式不正确');
    return data
        .whereType<Map>()
        .map((row) => ReceiptAccount.fromJson(Map<String, dynamic>.from(row)))
        .toList(growable: false);
  }

  Future<ReceiptProof> uploadProof(ReceiptProofFile file) async {
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) throw const FormatException('凭证图片为空，请重新拍摄');
    if (bytes.length > 5 * 1024 * 1024) {
      throw const FormatException('凭证图片不能超过 5MB');
    }
    final extension = file.name.toLowerCase().split('.').last;
    final subtype = switch (extension) {
      'jpg' || 'jpeg' => 'jpeg',
      'png' => 'png',
      'gif' => 'gif',
      'webp' => 'webp',
      _ => throw const FormatException('仅支持 JPG、PNG、GIF 或 WebP 凭证'),
    };
    final form = FormData.fromMap({
      'bizType': 'RECEIPT',
      'file': MultipartFile.fromBytes(
        bytes,
        filename: file.name,
        contentType: DioMediaType('image', subtype),
      ),
    });
    final data = await _api.upload('/sales/app/upload/image', form);
    if (data is! Map) throw const FormatException('凭证上传响应格式不正确');
    final proof = ReceiptProof.fromJson(Map<String, dynamic>.from(data));
    if (proof.url.isEmpty || proof.objectKey.isEmpty) {
      throw const FormatException('凭证上传未返回对象地址');
    }
    return proof;
  }

  Future<ReceiptRecord> create({
    required String clientRequestId,
    required String customerCode,
    required String fundAccountId,
    required int amountCents,
    required List<ReceiptAllocationInput> allocations,
    required List<ReceiptProof> proofs,
    required String remark,
  }) async {
    final data = await _api.post(
      '/sales/app/receipt/create',
      body: {
        'clientRequestId': clientRequestId,
        'customerCode': customerCode,
        'fundAccountId': fundAccountId,
        'amount': _centsText(amountCents),
        'allocations': allocations.map((row) => row.toJson()).toList(),
        'proofs': proofs.map((row) => row.toJson()).toList(),
        'remark': remark,
      },
    );
    if (data is! Map) throw const FormatException('收款登记响应格式不正确');
    return ReceiptRecord.fromJson(Map<String, dynamic>.from(data));
  }

  /// 待处理收款撤销：客户端只提交原因和稳定幂等键，状态、锁与权限由服务端裁决。
  Future<ReceiptCancellationResult> cancel({
    required String clientRequestId,
    required String receiptNo,
    required String reason,
  }) async {
    final data = await _api.post(
      '/sales/app/receipt/cancel',
      body: {
        'clientRequestId': clientRequestId,
        'receiptNo': receiptNo,
        'reason': reason.trim(),
      },
    );
    if (data is! Map) throw const FormatException('收款撤销响应格式不正确');
    return ReceiptCancellationResult.fromJson(Map<String, dynamic>.from(data));
  }

  Future<ReceiptPageData> page({
    required int pageNo,
    int pageSize = 20,
    String status = '',
    String keyword = '',
  }) async {
    final data = await _api.post(
      '/sales/app/receipt/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        'filters': {
          if (status.isNotEmpty) 'status': status,
          if (keyword.trim().isNotEmpty) 'keyword': keyword.trim(),
        },
      },
    );
    if (data is! Map) throw const FormatException('收款记录响应格式不正确');
    return ReceiptPageData.fromJson(Map<String, dynamic>.from(data));
  }

  Future<ReceiptRecord> detail(String receiptNo) async {
    final data = await _api.post(
      '/sales/app/receipt/detail',
      body: {'receiptNo': receiptNo},
    );
    if (data is! Map) throw const FormatException('收款详情响应格式不正确');
    return ReceiptRecord.fromJson(Map<String, dynamic>.from(data));
  }
}

String _centsText(int cents) {
  final abs = cents.abs();
  return '${cents < 0 ? '-' : ''}${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
}
