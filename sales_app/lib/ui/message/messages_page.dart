import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../models/sales_message.dart';
import '../../services/api_service.dart';
import '../../services/message_service.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';

/// 消息中心（原型 4 消息）。
///
/// 数据全部来自 `/sales/app/message/*` 真实接口：分页（未读优先 + 时间倒序）、
/// 全部未读数（角标口径）、单条/全部置已读。筛选 chips 只取后端 MESSAGE_TYPES
/// 白名单中列表常见类型（订单/收款/交账/退货/系统），type 为空 = 全部；
/// 后端 `unreadCount` 为本人全部未读数、不随筛选变化，因此只挂在「全部」chip 上。
///
/// 点击消息进详情（`/message/:messageId`，主线程注册；详情页点击即读，服务端
/// 先置已读再返回）。返回后本地标记已读并同步扣减未读角标。
///
/// [onOpenDetail]：默认 `context.push('/message/<id>')`；主线程可在注册路由后
/// 保持默认，测试/接入时可用自定义回调替代。
class MessagesPage extends StatefulWidget {
  final MessageService? service;
  final Future<void> Function(String messageId)? onOpenDetail;

  const MessagesPage({super.key, this.service, this.onOpenDetail});

  @override
  State<MessagesPage> createState() => _MessagesPageState();
}

class _MessagesPageState extends State<MessagesPage> {
  static const _pageSize = 20;

  /// 筛选 chips：空 = 全部；其余取后端 MESSAGE_TYPES 白名单。
  static const _filters = [
    ('', '全部'),
    ('ORDER', '订单'),
    ('RECEIPT', '收款'),
    ('HANDOVER', '交账'),
    ('RETURN', '退货'),
    ('SYSTEM', '系统'),
  ];

  late final MessageService _service =
      widget.service ?? MessageService.instance;

  String _filterType = '';
  final List<SalesMessage> _records = [];
  int _total = 0;
  int _unreadCount = 0;
  int _pageNo = 1;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _fetchFirst();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 120) {
      _loadMore();
    }
  }

  Future<void> _fetchFirst() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _service.page(
        pageNo: 1,
        pageSize: _pageSize,
        type: _filterType,
      );
      if (!mounted) return;
      setState(() {
        _records
          ..clear()
          ..addAll(data.records);
        _total = data.total;
        _unreadCount = data.unreadCount;
        _pageNo = 1;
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

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || _records.length >= _total) return;
    setState(() => _loadingMore = true);
    try {
      final next = _pageNo + 1;
      final data = await _service.page(
        pageNo: next,
        pageSize: _pageSize,
        type: _filterType,
      );
      if (!mounted) return;
      setState(() {
        _records.addAll(data.records);
        _total = data.total;
        _unreadCount = data.unreadCount;
        _pageNo = next;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      toast(context, ApiService.friendlyError(e));
    }
  }

  void _selectFilter(String type) {
    if (type == _filterType) return;
    _filterType = type;
    _fetchFirst();
  }

  Future<void> _openDetail(SalesMessage m) async {
    final opener = widget.onOpenDetail ?? _defaultOpenDetail;
    await opener(m.messageId);
    if (!mounted) return;
    if (!m.isRead) {
      setState(() {
        _markReadLocally(m.messageId);
        if (_unreadCount > 0) _unreadCount -= 1;
      });
    }
  }

  Future<void> _defaultOpenDetail(String messageId) async {
    await context.push('/message/${Uri.encodeComponent(messageId)}');
  }

  void _back() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      context.go('/home');
    }
  }

  void _markReadLocally(String messageId) {
    for (var i = 0; i < _records.length; i++) {
      if (_records[i].messageId == messageId) {
        _records[i] = _records[i].copyWith(isRead: true);
        return;
      }
    }
  }

  Future<void> _readAll() async {
    if (_unreadCount == 0) {
      toast(context, '暂无未读消息');
      return;
    }
    try {
      final data = await _service.readAll();
      if (!mounted) return;
      setState(() {
        _unreadCount = data;
        for (var i = 0; i < _records.length; i++) {
          if (!_records[i].isRead) {
            _records[i] = _records[i].copyWith(isRead: true);
          }
        }
      });
      toast(context, '已全部标记为已读');
    } catch (e) {
      if (!mounted) return;
      toast(context, ApiService.friendlyError(e));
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
              title: '消息中心',
              onBack: _back,
              trailingWidth: 84,
              trailing: TextButton(
                key: const Key('messages-read-all'),
                onPressed: _readAll,
                style: TextButton.styleFrom(
                  foregroundColor: SalesColors.ink2,
                  padding: EdgeInsets.zero,
                ),
                child: const Text(
                  '全部已读',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                ),
              ),
            ),
            _buildChips(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _fetchFirst,
                color: SalesColors.brand,
                child: _buildBody(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChips() {
    return Container(
      color: SalesColors.surface,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final (type, label) in _filters) ...[
              _chip(type, label),
              const SizedBox(width: 8),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chip(String type, String label) {
    final active = type == _filterType;
    return GestureDetector(
      key: Key('messages-filter-$type'),
      onTap: () => _selectFilter(type),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: active ? SalesColors.brandSoft : SalesColors.icoActive,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: active ? SalesColors.brandDark : SalesColors.ink2,
              ),
            ),
            // 后端 unreadCount 是本人全部未读数（角标口径），只挂在「全部」chip
            if (type == '' && _unreadCount > 0) ...[
              const SizedBox(width: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: SalesColors.red,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _unreadCount > 99 ? '99+' : '$_unreadCount',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: AppLoadingView());
    }
    if (_error != null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 80),
        children: [AppErrorView(message: _error!, onRetry: _fetchFirst)],
      );
    }
    if (_records.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 60),
        children: [
          AppEmptyView(
            _filterType.isEmpty ? '暂无消息' : '该分类暂无消息',
            icon: Icons.notifications_none_outlined,
          ),
        ],
      );
    }
    return ListView.builder(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      itemCount: _records.length + (_hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= _records.length) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: SalesColors.ink3,
                ),
              ),
            ),
          );
        }
        return _item(_records[index]);
      },
    );
  }

  bool get _hasMore => _records.length < _total;

  Widget _item(SalesMessage m) {
    final unread = !m.isRead;
    final styleType = m.linkType == 'CUSTOMER_CHANGE'
        ? 'CUSTOMER_CHANGE'
        : m.notifyType;
    final (icon, color, bg) = _typeStyle(styleType);
    return AppCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      onTap: () => _openDetail(m),
      child: Row(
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
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (unread) ...[
                      Container(
                        width: 8,
                        height: 8,
                        decoration: const BoxDecoration(
                          color: SalesColors.red,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Text(
                        m.title.isEmpty
                            ? MessageDestination.typeLabel(m.notifyType)
                            : m.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: unread
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: unread ? SalesColors.ink : SalesColors.ink2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatMessageTime(m.createTime),
                      style: SalesText.t4.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  m.content.isEmpty ? '（无正文）' : m.content,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: SalesText.t3,
                ),
                if (m.pushStatus == 'FAILED') ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: SalesColors.redSoft,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          '推送失败${m.pushError == null || m.pushError!.isEmpty ? '' : '：${m.pushError}'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: SalesColors.red,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 消息类型 → 图标/颜色（原型 .ic 圆角图标块；SYSTEM 用徽标灰）。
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
