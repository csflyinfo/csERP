import '../models/message_push_settings.dart';
import '../models/sales_message.dart';
import 'api_service.dart';

/// 业务员端站内消息（原型 4 消息中心）真实接口。
///
/// 契约（SalesAppMessageController，全部 POST）：
///   /page /unread-count /read /read-all /detail
///   /push-settings /push-settings/update
///   /push-token/register /push-token/disable
///
/// 收件人一律由 SALES_APP JWT 决定，本服务不传任何 receiverId。
/// 推送令牌接口只在拿到真实个推 token 时调用（见 [registerToken] 注释）——
/// 当前没有真实推送 SDK token，调用方不得伪造 token 调注册。
class MessageService {
  final ApiService _api;

  MessageService(this._api);
  static final MessageService instance = MessageService(ApiService.instance);

  /// 本人消息分页。filters 支持 unreadOnly、type（后端类型白名单精确过滤）。
  Future<MessagePageData> page({
    int pageNo = 1,
    int pageSize = 20,
    bool unreadOnly = false,
    String type = '',
  }) async {
    final data = await _api.post(
      '/sales/app/message/page',
      body: {
        'pageNo': pageNo,
        'pageSize': pageSize,
        'filters': {
          if (unreadOnly) 'unreadOnly': true,
          if (type.isNotEmpty) 'type': type,
        },
      },
    );
    if (data is! Map) throw const FormatException('消息列表响应格式不正确');
    return MessagePageData.fromJson(Map<String, dynamic>.from(data));
  }

  /// 本人全部未读数（角标口径，未读 0 返回 0）。
  Future<int> unreadCount() async {
    final data = await _api.post('/sales/app/message/unread-count', body: {});
    if (data is! Map) throw const FormatException('未读数响应格式不正确');
    final v = data['unreadCount'];
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  /// 置已读（单条 messageId 或批量 messageIds）。
  Future<int> read(List<String> messageIds) async {
    if (messageIds.isEmpty) throw ArgumentError('缺少消息 ID');
    final data = await _api.post(
      '/sales/app/message/read',
      body: {'messageIds': messageIds},
    );
    if (data is! Map) throw const FormatException('已读响应格式不正确');
    final v = data['updated'];
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  /// 本人全部置已读。
  Future<int> readAll() async {
    final data = await _api.post('/sales/app/message/read-all', body: {});
    if (data is! Map) throw const FormatException('已读响应格式不正确');
    final v = data['updated'];
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  /// 详情：点击即读（服务端先置已读再返回真实消息）。他人消息报「消息不存在」。
  Future<SalesMessage> detail(String messageId) async {
    if (messageId.isEmpty) throw ArgumentError('缺少消息 ID');
    final data = await _api.post(
      '/sales/app/message/detail',
      body: {'messageId': messageId},
    );
    if (data is! Map) throw const FormatException('消息详情响应格式不正确');
    return SalesMessage.fromJson(Map<String, dynamic>.from(data));
  }

  /// 查询本人设备推送偏好；站内消息不受这些开关影响。
  Future<MessagePushSettings> pushSettings() async {
    final data = await _api.post('/sales/app/message/push-settings', body: {});
    if (data is! Map) throw const FormatException('消息设置响应格式不正确');
    return MessagePushSettings.fromJson(Map<String, dynamic>.from(data));
  }

  /// 部分保存本人总开关或分类开关，不发送员工 ID；返回服务端持久化结果。
  Future<MessagePushSettings> updatePushSettings({
    bool? pushEnabled,
    Map<String, bool>? typeSettings,
  }) async {
    if (pushEnabled == null && typeSettings == null) {
      throw ArgumentError('没有可保存的消息设置');
    }
    final data = await _api.post(
      '/sales/app/message/push-settings/update',
      body: {
        if (pushEnabled != null) 'pushEnabled': pushEnabled,
        if (typeSettings != null) 'typeSettings': typeSettings,
      },
    );
    if (data is! Map) throw const FormatException('消息设置响应格式不正确');
    return MessagePushSettings.fromJson(Map<String, dynamic>.from(data));
  }

  /// 注册/改绑设备推送令牌（同设备换员工同事务改绑）。
  ///
  /// ⚠️ 仅在拿到真实个推 SDK 的 token（CID/APNs token）后调用；没有真实
  /// token 时一律不调用，页面也不显示「推送已开启」。不得伪造 token。
  Future<Map<String, dynamic>> registerToken({
    required String deviceId,
    required String platform,
    required String token,
  }) async {
    final data = await _api.post(
      '/sales/app/message/push-token/register',
      body: {'deviceId': deviceId, 'platform': platform, 'token': token},
    );
    if (data is! Map) throw const FormatException('令牌注册响应格式不正确');
    return Map<String, dynamic>.from(data);
  }

  /// 登出时禁用本人设备令牌（不删记录）。仅限属于当前员工自己的设备。
  Future<void> disableToken({required String deviceId}) async {
    await _api.post(
      '/sales/app/message/push-token/disable',
      body: {'deviceId': deviceId},
    );
  }
}
