import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/message_push_settings.dart';
import '../../services/api_service.dart';
import '../../services/message_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 消息设置：真实保存本人设备推送偏好，站内业务消息始终保留。
class MessageSettingsPage extends StatefulWidget {
  final MessageService? service;

  const MessageSettingsPage({super.key, this.service});

  @override
  State<MessageSettingsPage> createState() => _MessageSettingsPageState();
}

class _MessageSettingsPageState extends State<MessageSettingsPage> {
  late final MessageService _service =
      widget.service ?? MessageService.instance;

  MessagePushSettings? _settings;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  static const _types = <(String, String, String)>[
    ('ORDER', '订单通知', '审核、出库、签收等进度'),
    ('HANDOVER', '交账通知', '财务确认、驳回等结果'),
    ('RECEIPT', '收款通知', '到账确认与收款审核结果'),
    ('RETURN', '退货通知', '退货审核与实际入库结果'),
    ('CUSTOMER_APPLICATION', '客户申请', '拓店与档案变更审核结果'),
    ('VISIT', '拜访通知', '计划催办与拜访提醒'),
    ('SYSTEM', '系统通知', '系统公告与其他提醒'),
  ];

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    if (_saving || !mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final settings = await _service.pushSettings();
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ApiService.friendlyError(e);
        _loading = false;
      });
    }
  }

  Future<void> _save({
    bool? pushEnabled,
    Map<String, bool>? typeSettings,
  }) async {
    final previous = _settings;
    if (_saving || previous == null) return;
    final optimistic = previous.copyWith(
      pushEnabled: pushEnabled,
      typeSettings: typeSettings == null
          ? null
          : {...previous.typeSettings, ...typeSettings},
    );
    setState(() {
      _settings = optimistic;
      _saving = true;
    });
    try {
      final saved = await _service.updatePushSettings(
        pushEnabled: pushEnabled,
        typeSettings: typeSettings,
      );
      if (!mounted) return;
      setState(() => _settings = saved);
      toast(context, '设置已保存');
    } catch (e) {
      if (!mounted) return;
      setState(() => _settings = previous);
      toast(context, ApiService.friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppNavBar(
              title: '消息设置',
              onBack: () {
                if (context.canPop()) {
                  context.pop();
                } else {
                  context.go('/mine');
                }
              },
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _fetch,
                color: SalesColors.brand,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
                  children: [
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 80),
                        child: AppLoadingView(),
                      )
                    else if (_error != null)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: AppErrorView(message: _error!, onRetry: _fetch),
                      )
                    else
                      ..._buildSettings(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildSettings() {
    final settings = _settings!;
    return [
      if (_saving)
        const Padding(
          padding: EdgeInsets.only(bottom: 10),
          child: LinearProgressIndicator(
            minHeight: 2,
            color: SalesColors.brand,
          ),
        ),
      _buildProviderNote(settings.providerReady),
      const AppSectionTitle('推送开关'),
      AppCard.p12(
        margin: EdgeInsets.zero,
        child: _switchTile(
          key: const Key('message-settings-master'),
          title: '接收消息推送',
          subtitle: '关闭后不再推送到本人设备，站内消息仍保留',
          value: settings.pushEnabled,
          onChanged: (value) => _save(pushEnabled: value),
        ),
      ),
      const AppSectionTitle('分类提醒'),
      AppCard.p12(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            for (var i = 0; i < _types.length; i++) ...[
              if (i > 0) const Divider(height: 1, color: SalesColors.line2),
              _switchTile(
                key: Key('message-settings-type-${_types[i].$1}'),
                title: _types[i].$2,
                subtitle: _types[i].$3,
                value: settings.enabledFor(_types[i].$1),
                onChanged: (value) =>
                    _save(typeSettings: {_types[i].$1: value}),
              ),
            ],
          ],
        ),
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(4, 14, 4, 0),
        child: Text(
          '分类开关会记住你的选择；总开关关闭期间不发送推送，重新开启后按分类偏好恢复。',
          style: TextStyle(
            fontSize: 12.5,
            height: 1.7,
            color: SalesColors.ink2,
          ),
        ),
      ),
    ];
  }

  Widget _buildProviderNote(bool ready) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ready ? const Color(0xFFEFF6FF) : const Color(0xFFFFF8E8),
        borderRadius: BorderRadius.circular(SalesTheme.cardRadius),
        border: Border.all(
          color: ready ? const Color(0xFFD8E8FF) : const Color(0xFFFFE1A6),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            ready ? Icons.notifications_active_outlined : Icons.info_outline,
            size: 21,
            color: ready ? SalesColors.brand : const Color(0xFFB7791F),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              ready
                  ? '公司推送已配置。实际手机通知仍取决于本机设备令牌与系统通知权限；站内消息不受影响。'
                  : '公司尚未开通或未完成第三方推送配置。设置会保存，但不会发送手机通知；站内消息不受影响。',
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.65,
                color: SalesColors.ink2,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _switchTile({
    required Key key,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: SalesText.t2),
                const SizedBox(height: 3),
                Text(subtitle, style: SalesText.t4),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Switch(key: key, value: value, onChanged: _saving ? null : onChanged),
        ],
      ),
    );
  }
}
