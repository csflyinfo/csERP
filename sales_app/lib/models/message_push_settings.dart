/// 本人消息推送偏好（V150）。站内消息不受这些开关影响。
class MessagePushSettings {
  static const typeKeys = <String>[
    'ORDER',
    'HANDOVER',
    'RECEIPT',
    'RETURN',
    'CUSTOMER_APPLICATION',
    'VISIT',
    'SYSTEM',
  ];

  final bool pushEnabled;
  final Map<String, bool> typeSettings;

  /// 公司级推送开关与凭据是否均已配置，不代表本机已有真实推送令牌。
  final bool providerReady;

  const MessagePushSettings({
    this.pushEnabled = true,
    this.typeSettings = const {},
    this.providerReady = false,
  });

  factory MessagePushSettings.fromJson(Map<String, dynamic> json) {
    final rawTypes = json['typeSettings'];
    final types = <String, bool>{};
    for (final type in typeKeys) {
      types[type] = rawTypes is Map && rawTypes.containsKey(type)
          ? _bool(rawTypes[type], fallback: true)
          : true;
    }
    return MessagePushSettings(
      pushEnabled: _bool(json['pushEnabled'], fallback: true),
      typeSettings: types,
      providerReady: _bool(json['providerReady']),
    );
  }

  bool enabledFor(String type) => typeSettings[type] ?? true;

  MessagePushSettings copyWith({
    bool? pushEnabled,
    Map<String, bool>? typeSettings,
    bool? providerReady,
  }) {
    return MessagePushSettings(
      pushEnabled: pushEnabled ?? this.pushEnabled,
      typeSettings: typeSettings ?? this.typeSettings,
      providerReady: providerReady ?? this.providerReady,
    );
  }

  static bool _bool(Object? value, {bool fallback = false}) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    final text = value?.toString().toLowerCase();
    if (text == 'true' || text == '1') return true;
    if (text == 'false' || text == '0') return false;
    return fallback;
  }
}
