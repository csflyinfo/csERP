import 'receipt.dart';
import 'receivable.dart';
import '../utils/uuid.dart';

/// 一笔收款草稿及其稳定幂等键。只保存应收快照和已上传对象元数据，
/// 不保存图片二进制、账号密码，也不在恢复网络后自动提交。
class ReceiptDraft {
  final String clientRequestId;
  final String customerCode;
  final String customerName;
  final List<ReceiptDraftAr> receivables;
  List<int> allocationCents;
  String fundAccountId;
  String remark;
  List<ReceiptProof> proofs;

  ReceiptDraft({
    required this.clientRequestId,
    required this.customerCode,
    required this.customerName,
    required this.receivables,
    required this.allocationCents,
    this.fundAccountId = '',
    this.remark = '',
    this.proofs = const [],
  }) : assert(receivables.length == allocationCents.length);

  factory ReceiptDraft.start(
    String customerCode,
    String customerName,
    List<ReceivableItem> selected,
  ) {
    final rows = selected
        .map(
          (row) => ReceiptDraftAr(
            arNo: row.arNo,
            sourceBill: row.sourceBill,
            unreceivedCents: ((row.unreceivedAmount ?? 0) * 100).round(),
          ),
        )
        .toList(growable: false);
    return ReceiptDraft(
      clientRequestId: uuidV4(),
      customerCode: customerCode,
      customerName: customerName,
      receivables: rows,
      allocationCents: rows.map((row) => row.unreceivedCents).toList(),
    );
  }

  int get totalCents => allocationCents.fold(0, (sum, value) => sum + value);
  int get limitCents =>
      receivables.fold(0, (sum, row) => sum + row.unreceivedCents);

  bool matches(String customerCode, List<ReceivableItem> selected) {
    if (this.customerCode != customerCode ||
        selected.length != receivables.length) {
      return false;
    }
    final expected = selected.map((row) => row.arNo).toSet();
    return receivables.every((row) => expected.contains(row.arNo));
  }

  Map<String, dynamic> toJson() => {
    'clientRequestId': clientRequestId,
    'customerCode': customerCode,
    'customerName': customerName,
    'receivables': receivables.map((row) => row.toJson()).toList(),
    'allocationCents': allocationCents,
    'fundAccountId': fundAccountId,
    'remark': remark,
    'proofs': proofs.map((row) => row.toJson()).toList(),
  };

  factory ReceiptDraft.fromJson(Map<String, dynamic> j) {
    final rows = j['receivables'] is List
        ? (j['receivables'] as List)
              .whereType<Map>()
              .map(
                (row) =>
                    ReceiptDraftAr.fromJson(Map<String, dynamic>.from(row)),
              )
              .toList()
        : <ReceiptDraftAr>[];
    final allocations = j['allocationCents'] is List
        ? (j['allocationCents'] as List)
              .map((value) => value is num ? value.toInt() : 0)
              .toList()
        : <int>[];
    if (rows.isEmpty ||
        rows.length != allocations.length ||
        rows.length > 100 ||
        allocations.any((value) => value < 0) ||
        (j['clientRequestId']?.toString().trim().isEmpty ?? true)) {
      throw const FormatException('收款草稿内容不完整');
    }
    return ReceiptDraft(
      clientRequestId: j['clientRequestId'].toString(),
      customerCode: j['customerCode']?.toString() ?? '',
      customerName: j['customerName']?.toString() ?? '',
      receivables: rows,
      allocationCents: allocations,
      fundAccountId: j['fundAccountId']?.toString() ?? '',
      remark: j['remark']?.toString() ?? '',
      proofs: j['proofs'] is List
          ? (j['proofs'] as List)
                .whereType<Map>()
                .map(
                  (row) =>
                      ReceiptProof.fromJson(Map<String, dynamic>.from(row)),
                )
                .toList()
          : const [],
    );
  }
}

class ReceiptDraftAr {
  final String arNo;
  final String sourceBill;
  final int unreceivedCents;

  const ReceiptDraftAr({
    required this.arNo,
    this.sourceBill = '',
    required this.unreceivedCents,
  });

  Map<String, dynamic> toJson() => {
    'arNo': arNo,
    'sourceBill': sourceBill,
    'unreceivedCents': unreceivedCents,
  };

  factory ReceiptDraftAr.fromJson(Map<String, dynamic> j) => ReceiptDraftAr(
    arNo: j['arNo']?.toString() ?? '',
    sourceBill: j['sourceBill']?.toString() ?? '',
    unreceivedCents: j['unreceivedCents'] is num
        ? (j['unreceivedCents'] as num).toInt()
        : 0,
  );
}
