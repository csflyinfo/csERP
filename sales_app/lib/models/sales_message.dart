/// 业务员端站内消息（原型 4 消息中心）数据模型。
///
/// 契约：`/sales/app/message/*`（SalesAppMessageController / SalesAppNotificationService，
/// V146 独立 `sales_app_notification` 表）。收件人一律取自 SALES_APP JWT，
/// 请求体不传 receiverId；金额/推送令牌等敏感信息不做本地持久化。
library;

/// 单条站内消息。
class SalesMessage {
  final String messageId;

  /// 消息类型：ORDER / HANDOVER / RECEIPT / RETURN /
  /// CUSTOMER_APPLICATION / VISIT / SYSTEM（后端 MESSAGE_TYPES 白名单）。
  final String notifyType;
  final String title;
  final String content;

  /// 业务深链类型（后端 LINK_TYPES 白名单），空/null = 无深链。
  final String? linkType;

  /// 业务主键/单号（订单号、交账单号、退货单号等）。
  final String? linkId;

  final bool isRead;
  final String? readAt;
  final String? pushStatus;
  final String? pushChannel;
  final String? pushError;
  final DateTime? createTime;
  final String? remark;

  const SalesMessage({
    required this.messageId,
    this.notifyType = '',
    this.title = '',
    this.content = '',
    this.linkType,
    this.linkId,
    this.isRead = false,
    this.readAt,
    this.pushStatus,
    this.pushChannel,
    this.pushError,
    this.createTime,
    this.remark,
  });

  factory SalesMessage.fromJson(Map<String, dynamic> j) => SalesMessage(
    messageId: j['messageId']?.toString() ?? '',
    notifyType:
        j['notifyType']?.toString() ?? j['notify_type']?.toString() ?? '',
    title: j['title']?.toString() ?? '',
    content: j['content']?.toString() ?? '',
    linkType: j['linkType']?.toString(),
    linkId: j['linkId']?.toString(),
    isRead: _bool(j['isRead']),
    readAt: j['readAt']?.toString(),
    pushStatus: j['pushStatus']?.toString(),
    pushChannel: j['pushChannel']?.toString(),
    pushError: j['pushError']?.toString(),
    createTime: _dateTime(j['createTime']),
    remark: j['remark']?.toString(),
  );

  /// 本地已读态更新（不触网）：只允许改 isRead。
  SalesMessage copyWith({bool? isRead}) => SalesMessage(
    messageId: messageId,
    notifyType: notifyType,
    title: title,
    content: content,
    linkType: linkType,
    linkId: linkId,
    isRead: isRead ?? this.isRead,
    readAt: readAt,
    pushStatus: pushStatus,
    pushChannel: pushChannel,
    pushError: pushError,
    createTime: createTime,
    remark: remark,
  );

  static bool _bool(Object? v) {
    if (v is bool) return v;
    final s = v?.toString() ?? '';
    return s == '1' || s.toLowerCase() == 'true';
  }

  /// createTime 可能为 ISO 字符串，也可能是 epoch 毫秒数字，两种都兼容。
  static DateTime? _dateTime(Object? v) {
    if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
    if (v is String && v.isNotEmpty) return DateTime.tryParse(v);
    return null;
  }
}

/// 消息分页响应（records/total/unreadCount/pageNo/pageSize）。
class MessagePageData {
  final List<SalesMessage> records;
  final int total;

  /// 本人全部未读数（角标口径，不随分页筛选变化）。
  final int unreadCount;
  final int pageNo;
  final int pageSize;

  const MessagePageData({
    this.records = const [],
    this.total = 0,
    this.unreadCount = 0,
    this.pageNo = 1,
    this.pageSize = 20,
  });

  factory MessagePageData.fromJson(Map<String, dynamic> j) {
    final records = j['records'];
    return MessagePageData(
      records: records is List
          ? records
                .whereType<Map>()
                .map((e) => SalesMessage.fromJson(Map<String, dynamic>.from(e)))
                .toList()
          : const [],
      total: _int(j['total']),
      unreadCount: _int(j['unreadCount']),
      pageNo: _int(j['pageNo']),
      pageSize: _int(j['pageSize']),
    );
  }

  static int _int(Object? v) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }
}

/// 业务深链目标：只接受后端白名单 LINK_TYPES 且带 linkId 的消息。
///
/// 解析规则（SalesAppNotificationService.LINK_TYPES 白名单）：
/// ORDER→订单详情、HANDOVER→交账详情、RETURN→退货详情、
/// RECEIPT→收款记录、CUSTOMER_APPLICATION→拓店申请进度、
/// CUSTOMER_CHANGE→档案变更进度、VISIT→对应 planId 的拜访计划。
/// 未知类型/空 linkId 一律返回 null —— 只展示详情，不跳转。
class MessageDestination {
  final String linkType;
  final String linkId;

  /// 建议路由 path（主线程注册后可用）；可能为空 = 详情页尚未建。
  final String? routePath;

  const MessageDestination({
    required this.linkType,
    required this.linkId,
    this.routePath,
  });

  /// 后端 LINK_TYPES 白名单（与 SalesAppNotificationService 一致）。
  static const whitelist = {
    'ORDER',
    'HANDOVER',
    'RECEIPT',
    'RETURN',
    'CUSTOMER_APPLICATION',
    'CUSTOMER_CHANGE',
    'VISIT',
  };

  static MessageDestination? parse(String? linkType, String? linkId) {
    final t = linkType?.trim().toUpperCase() ?? '';
    final id = linkId?.trim() ?? '';
    if (!whitelist.contains(t) || id.isEmpty) return null;
    final path = switch (t) {
      'ORDER' => '/orders/${Uri.encodeComponent(id)}',
      'HANDOVER' => '/handover/${Uri.encodeComponent(id)}',
      'RETURN' => '/return/${Uri.encodeComponent(id)}',
      'RECEIPT' => '/receipts',
      'CUSTOMER_APPLICATION' => '/customer-applies',
      'CUSTOMER_CHANGE' => '/customer-change/list',
      'VISIT' => '/visit/plan?planId=${Uri.encodeQueryComponent(id)}',
      _ => null,
    };
    return MessageDestination(linkType: t, linkId: id, routePath: path);
  }

  /// 消息类型的中文展示名。
  static String typeLabel(String? notifyType) =>
      switch (notifyType?.trim().toUpperCase()) {
        'ORDER' => '订单',
        'HANDOVER' => '交账',
        'RECEIPT' => '收款',
        'RETURN' => '退货',
        'CUSTOMER_APPLICATION' => '客户申请',
        'CUSTOMER_CHANGE' => '档案变更',
        'VISIT' => '拜访',
        'SYSTEM' => '系统',
        _ => '通知',
      };
}

/// 列表时间展示：今天 HH:mm / 昨天 HH:mm / 今年 MM-DD HH:mm / 跨年 yyyy-MM-DD HH:mm。
String formatMessageTime(DateTime? value, {DateTime? now}) {
  if (value == null) return '';
  final current = now ?? DateTime.now();
  final day = DateTime(value.year, value.month, value.day);
  final today = DateTime(current.year, current.month, current.day);
  final diff = today.difference(day).inDays;
  final hh =
      '${value.hour.toString().padLeft(2, '0')}:'
      '${value.minute.toString().padLeft(2, '0')}';
  if (diff == 0) return '今天 $hh';
  if (diff == 1) return '昨天 $hh';
  if (value.year == current.year) {
    return '${value.month.toString().padLeft(2, '0')}-'
        '${value.day.toString().padLeft(2, '0')} $hh';
  }
  return '${value.year}-${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')} $hh';
}

/// 详情页完整时间。
String formatMessageDetailTime(DateTime? value) {
  if (value == null) return '';
  final hh =
      '${value.hour.toString().padLeft(2, '0')}:'
      '${value.minute.toString().padLeft(2, '0')}';
  return '${value.year}-${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')} $hh';
}
