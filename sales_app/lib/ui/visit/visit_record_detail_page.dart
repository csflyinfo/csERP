import 'package:flutter/material.dart';

import '../../models/visit_record.dart';
import '../../services/api_service.dart';
import '../../services/visit_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/server_url.dart';
import '../../widgets/app_badge.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';

/// 拜访结果详情（只读，`/sales/app/visit/detail`）。
///
/// 只展示服务端返回的真实数据（记录字段、单据引用快照、现场照片、
/// 签到/离店真实位置）；本人隔离由服务端校验，本页不提供任何编辑入口，
/// 也不重新计算有效拜访口径。
class VisitRecordDetailPage extends StatefulWidget {
  final String recordId;
  final VisitService? service;

  const VisitRecordDetailPage({
    super.key,
    required this.recordId,
    this.service,
  });

  @override
  State<VisitRecordDetailPage> createState() => _VisitRecordDetailPageState();
}

class _VisitRecordDetailPageState extends State<VisitRecordDetailPage> {
  late final VisitService _service = widget.service ?? VisitService.instance;
  VisitRecordDetail? _data;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _service.detail(widget.recordId);
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = ApiService.friendlyError(e);
        });
      }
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
              title: '拜访详情',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const SizedBox(height: 300, child: AppLoadingView());
    }
    if (_error != null) {
      return SizedBox(
        height: 400,
        child: AppErrorView(message: _error!, onRetry: _load),
      );
    }
    final data = _data;
    if (data == null) {
      return const SizedBox(
        height: 400,
        child: AppEmptyView('暂无拜访详情', icon: Icons.history_outlined),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      color: SalesColors.brand,
      child: ListView(
        key: const Key('visit-record-detail-scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          AppCard(
            margin: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(data.customerName, style: SalesText.lg),
                const SizedBox(height: 4),
                Text('客户编码：${data.customerCode}', style: SalesText.t4),
                const SizedBox(height: 2),
                Text('拜访编号：${data.recordId}', style: SalesText.t4),
              ],
            ),
          ),
          const SizedBox(height: 12),
          AppCard(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                _kv('状态', _statusText(data)),
                _kv('签到时间', data.checkinTime),
                if (data.leaveTime.isNotEmpty) _kv('离店时间', data.leaveTime),
                if (data.planSource.isNotEmpty)
                  _kv('计划来源', data.planSource == 'ADMIN' ? '后台计划' : '自建计划'),
              ],
            ),
          ),
          if (data.resultLabels.isNotEmpty) ...[
            const SizedBox(height: 12),
            AppCard(
              margin: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('拜访结果', style: SalesText.label),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final label in data.resultLabels)
                        AppBadge.blue(label),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (data.communication.isNotEmpty) ...[
            const SizedBox(height: 12),
            AppCard(
              margin: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('沟通记录', style: SalesText.label),
                  const SizedBox(height: 8),
                  Text(data.communication, style: SalesText.t3),
                ],
              ),
            ),
          ],
          if (data.hasRefs) ...[
            const SizedBox(height: 12),
            AppCard(
              margin: EdgeInsets.zero,
              child: Column(
                children: [
                  if (data.refOrderNo.isNotEmpty) _kv('关联订单号', data.refOrderNo),
                  if (data.refReceiptNo.isNotEmpty)
                    _kv('关联收款单号', data.refReceiptNo),
                  if (data.refApplyNo.isNotEmpty)
                    _kv('关联退货单号', data.refApplyNo),
                ],
              ),
            ),
          ],
          if (data.photos.isNotEmpty) ...[
            const SizedBox(height: 12),
            AppCard(
              margin: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('现场照片（${data.photos.length}）', style: SalesText.label),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final photo in data.photos)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.network(
                            resolveServerUrl(photo.url),
                            headers: serverImageHeaders(photo.url),
                            width: 84,
                            height: 84,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Container(
                              width: 84,
                              height: 84,
                              color: SalesColors.line2,
                              alignment: Alignment.center,
                              child: const Text('加载失败', style: SalesText.t4),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (data.checkinLocation != null || data.leaveLocation != null) ...[
            const SizedBox(height: 12),
            AppCard(
              margin: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('位置信息', style: SalesText.label),
                  const SizedBox(height: 8),
                  _locationRow('签到位置', data.checkinLocation),
                  const SizedBox(height: 6),
                  _locationRow('离店位置', data.leaveLocation),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _statusText(VisitRecordDetail data) {
    if (data.checkinOnly) return '仅打卡（未完成离店，不计有效拜访）';
    return data.validVisit ? '有效拜访' : '已完成但不计有效拜访';
  }

  Widget _kv(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 96, child: Text(label, style: SalesText.t4)),
        Expanded(
          child: Text(
            value.isEmpty ? '—' : value,
            textAlign: TextAlign.right,
            style: SalesText.t3,
          ),
        ),
      ],
    ),
  );

  Widget _locationRow(String label, VisitRecordLocation? location) {
    if (location == null || !location.hasCoords) {
      return Row(
        children: [
          SizedBox(width: 96, child: Text(label, style: SalesText.t4)),
          const Expanded(
            child: Text('—', textAlign: TextAlign.right, style: SalesText.t3),
          ),
        ],
      );
    }
    final accuracy = location.accuracy?.toStringAsFixed(1) ?? '—';
    final collected = location.referenceTime.isEmpty
        ? ''
        : ' · 采集于 ${location.referenceTime}';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 96, child: Text(label, style: SalesText.t4)),
        Expanded(
          child: Text(
            '经度 ${location.longitude!.toStringAsFixed(6)}，'
            '纬度 ${location.latitude!.toStringAsFixed(6)} · 精度 ${accuracy}m'
            '$collected',
            textAlign: TextAlign.right,
            style: SalesText.t3,
          ),
        ),
      ],
    );
  }
}
