import '../utils/uuid.dart';

/// 现金交账草稿只保存选择、实缴整数分和稳定幂等键，不自动重放金融交易。
class HandoverDraft {
  final String clientRequestId;
  List<String> receiptIds;
  int actualAmountCents;
  String remark;

  HandoverDraft({
    required this.clientRequestId,
    this.receiptIds = const [],
    this.actualAmountCents = 0,
    this.remark = '',
  });

  factory HandoverDraft.start() => HandoverDraft(clientRequestId: uuidV4());

  bool matchesSelection(Iterable<String> ids) {
    final expected = ids.toSet();
    return receiptIds.length == expected.length &&
        receiptIds.every(expected.contains);
  }

  Map<String, dynamic> toJson() => {
    'clientRequestId': clientRequestId,
    'receiptIds': receiptIds,
    'actualAmountCents': actualAmountCents,
    'remark': remark,
  };

  factory HandoverDraft.fromJson(Map<String, dynamic> json) {
    final clientRequestId = json['clientRequestId']?.toString().trim() ?? '';
    final ids = json['receiptIds'] is List
        ? (json['receiptIds'] as List)
              .map((value) => value.toString().trim())
              .where((value) => value.isNotEmpty)
              .toList()
        : <String>[];
    final actualAmountCents = json['actualAmountCents'];
    if (clientRequestId.isEmpty ||
        ids.length > 200 ||
        ids.toSet().length != ids.length ||
        actualAmountCents is! int ||
        actualAmountCents < 0 ||
        (json['remark']?.toString().length ?? 0) > 500) {
      throw const FormatException('交账草稿内容不完整');
    }
    return HandoverDraft(
      clientRequestId: clientRequestId,
      receiptIds: ids,
      actualAmountCents: actualAmountCents.toInt(),
      remark: json['remark']?.toString() ?? '',
    );
  }
}
