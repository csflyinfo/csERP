import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/sales_message.dart';
import '../../services/api_service.dart';
import '../../services/message_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 消息详情（原型 4 消息详情）。
///
/// 进入即调 `/sales/app/message/detail` —— 服务端先置已读再返回真实消息
/// （点击即读），他人消息返回「不存在」。
///
/// 深链安全：只有后端 LINK_TYPES 白名单且带 linkId 的消息才解析出
/// [MessageDestination]（见 [MessageDestination.parse]），并在 [onNavigate]
/// 已由主线程注入路由跳转回调时展示「查看关联单据」；未识别深链只展示全文，
/// 绝不自行跳转。
class MessageDetailPage extends StatefulWidget {
  final String messageId;
  final MessageService? service;
  final ValueChanged<MessageDestination>? onNavigate;

  const MessageDetailPage({
    super.key,
    required this.messageId,
    this.service,
    this.onNavigate,
  });

  @override
  State<MessageDetailPage> createState() => _MessageDetailPageState();
}

class _MessageDetailPageState extends State<MessageDetailPage> {
  late final MessageService _service =
      widget.service ?? MessageService.instance;

  SalesMessage? _message;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final m = await _service.detail(widget.messageId);
      if (!mounted) return;
      setState(() {
        _message = m;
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

  void _back() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      // 推送深链可能把详情作为首个页面，不能对空栈执行 pop。
      context.go('/messages');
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
            AppNavBar(title: '消息详情', onBack: _back),
            Expanded(
              child: _loading
                  ? const Center(child: AppLoadingView())
                  : _error != null
                  ? AppErrorView(message: _error!, onRetry: _fetch)
                  : _buildContent(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    final m = _message!;
    final styleType = m.linkType == 'CUSTOMER_CHANGE'
        ? 'CUSTOMER_CHANGE'
        : m.notifyType;
    final (icon, color, bg) = _typeStyle(styleType);
    final destination = MessageDestination.parse(m.linkType, m.linkId);
    final canNavigate = destination != null && widget.onNavigate != null;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
      children: [
        AppCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Icon(icon, size: 20, color: color),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          m.title.isEmpty
                              ? MessageDestination.typeLabel(m.notifyType)
                              : m.title,
                          style: SalesText.t1,
                        ),
                        const SizedBox(height: 5),
                        Text(
                          '${MessageDestination.typeLabel(m.notifyType)} · '
                          '${formatMessageDetailTime(m.createTime)}'
                          '${m.isRead ? ' · 已读' : ' · 未读'}',
                          style: SalesText.t4.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Divider(color: SalesColors.line, height: 1),
              const SizedBox(height: 14),
              Text(
                m.content.isEmpty ? '（无正文）' : m.content,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.7,
                  color: SalesColors.ink,
                ),
              ),
              if (m.pushStatus == 'FAILED') ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: SalesColors.redSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '推送失败：${m.pushError?.isEmpty ?? true ? '未送达手机通知' : m.pushError}',
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: SalesColors.red,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (canNavigate) ...[
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const Key('message-detail-navigate'),
            onPressed: () => widget.onNavigate!(destination),
            icon: const Icon(Icons.open_in_new, size: 16),
            label: Text(
              '查看关联单据（${MessageDestination.typeLabel(destination.linkType)}）',
            ),
          ),
        ],
        const SizedBox(height: 14),
        Text(
          '消息内容由业务系统生成，若与实际单据不一致请以单据页面为准。',
          textAlign: TextAlign.center,
          style: SalesText.t4,
        ),
      ],
    );
  }

  /// 消息类型 → 图标/颜色（与列表一致）。
  static (IconData, Color, Color) _typeStyle(String type) {
    return switch (type.trim().toUpperCase()) {
      'ORDER' => (
        Icons.receipt_long_outlined,
        SalesColors.brand,
        SalesColors.brandSoft,
      ),
      'RECEIPT' => (
        Icons.payments_outlined,
        SalesColors.green,
        SalesColors.greenSoft,
      ),
      'HANDOVER' => (
        Icons.fact_check_outlined,
        SalesColors.violet,
        SalesColors.violetSoft,
      ),
      'RETURN' => (Icons.undo, SalesColors.amber, SalesColors.amberSoft),
      'CUSTOMER_APPLICATION' => (
        Icons.person_add_alt_outlined,
        SalesColors.brand,
        SalesColors.brandSoft,
      ),
      'CUSTOMER_CHANGE' => (
        Icons.edit_note_outlined,
        SalesColors.brand,
        SalesColors.brandSoft,
      ),
      'VISIT' => (
        Icons.event_note_outlined,
        SalesColors.green,
        SalesColors.greenSoft,
      ),
      _ => (
        Icons.notifications_none_outlined,
        SalesColors.badgeGrayFg,
        SalesColors.badgeGrayBg,
      ),
    };
  }
}
