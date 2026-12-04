import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/visit_checkin_draft.dart';
import '../../models/visit_record.dart';
import '../../services/api_service.dart';
import '../../services/visit_checkin_draft_store.dart';
import '../../services/visit_location_gateway.dart';
import '../../services/visit_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/uuid.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';
import 'visit_location_banner.dart';

/// 门店签到（原型屏 26）：定位 → 签到一步完成。
///
/// 定位只来自 VisitLocationGateway 的真实坐标；能力未接入（默认实现）
/// 时页面明示「定位能力待接入」并禁用签到，绝不携带 0,0 坐标伪签到。
/// 重复签到由服务端判定并返回首次结果（repeated=true）。
class VisitCheckinPage extends StatefulWidget {
  final String customerCode;
  final String customerName;
  final VisitService? service;
  final VisitCheckinDraftStore? draftStore;
  final VisitLocationGateway? locationGateway;
  final ValueChanged<VisitCheckinResult>? onSuccess;

  const VisitCheckinPage({
    super.key,
    required this.customerCode,
    required this.customerName,
    this.service,
    this.draftStore,
    this.locationGateway,
    this.onSuccess,
  });

  @override
  State<VisitCheckinPage> createState() => _VisitCheckinPageState();
}

class _VisitCheckinPageState extends State<VisitCheckinPage> {
  late final VisitService _service = widget.service ?? VisitService.instance;
  late final VisitCheckinDraftStore _store =
      widget.draftStore ?? VisitCheckinDraftStore();
  late final VisitLocationGateway _gateway =
      widget.locationGateway ?? const UnavailableVisitLocationGateway();

  String _clientRequestId = '';
  VisitLocation? _location;
  String? _locationError;
  bool _locating = false;
  bool _checkingIn = false;
  bool _restoring = true;
  VisitCheckinResult? _success;

  bool get _locationCapable => _gateway is! UnavailableVisitLocationGateway;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    final draft = await _store.load();
    if (!mounted) return;
    setState(() {
      if (draft != null && draft.customerCode == widget.customerCode) {
        _clientRequestId = draft.clientRequestId;
        if (draft.longitude != null &&
            draft.latitude != null &&
            draft.referenceTime.isNotEmpty) {
          _location = VisitLocation(
            longitude: draft.longitude!,
            latitude: draft.latitude!,
            accuracy: draft.accuracy,
            referenceTime: draft.referenceTime,
          );
        }
      } else {
        _clientRequestId = uuidV4();
      }
      _restoring = false;
    });
  }

  void _saveDraft() {
    _store.save(
      VisitCheckinDraft(
        clientRequestId: _clientRequestId,
        customerCode: widget.customerCode,
        customerName: widget.customerName,
        longitude: _location?.longitude,
        latitude: _location?.latitude,
        accuracy: _location?.accuracy,
        referenceTime: _location?.referenceTime ?? '',
      ),
    );
  }

  Future<void> _locateAndCheckin() async {
    if (!_locationCapable || _locating || _checkingIn) return;
    var location = _location;
    if (location == null) {
      setState(() {
        _locating = true;
        _locationError = null;
      });
      try {
        location = await _gateway.locate();
      } catch (e) {
        final failure = normalizeLocationError(e);
        if (mounted) {
          setState(() {
            _locating = false;
            _locationError = failure.message;
          });
        }
        return;
      }
      if (!mounted) return;
      setState(() {
        _locating = false;
        _location = location;
      });
      // 定位快照与幂等键同时持久化，服务失败后的重试不得换定位载荷。
      _saveDraft();
    }
    setState(() => _checkingIn = true);
    try {
      final result = await _service.checkin(
        clientRequestId: _clientRequestId,
        customerCode: widget.customerCode,
        longitude: location.longitude,
        latitude: location.latitude,
        accuracy: location.accuracy,
        referenceTime: location.referenceTime,
      );
      if (!mounted) return;
      await _store.clear(_clientRequestId);
      if (!mounted) return;
      setState(() {
        _checkingIn = false;
        _success = result;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _checkingIn = false);
        toast(context, ApiService.friendlyError(e), error: true);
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
              title: '门店签到',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_success != null) return _buildSuccess(_success!);
    if (_restoring) {
      return const SizedBox(height: 300, child: AppLoadingView());
    }
    return ListView(
      key: const Key('visit-checkin-form'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        if (!_locationCapable)
          const LocationUnavailableBanner(
            message:
                '定位能力待接入，暂时无法完成真实签到；'
                '请升级客户端后重试。应用不会以伪造坐标代替。',
          ),
        AppCard(
          margin: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.customerName, style: SalesText.lg),
              const SizedBox(height: 4),
              Text('客户编码：${widget.customerCode}', style: SalesText.t4),
              const SizedBox(height: 12),
              if (_location != null)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '定位已就绪：经度 ${_location!.longitude.toStringAsFixed(6)}，'
                      '纬度 ${_location!.latitude.toStringAsFixed(6)}',
                      style: SalesText.t3,
                    ),
                    Text(
                      '精度 ${_location!.accuracy?.toStringAsFixed(1) ?? '—'}m'
                      '${_location!.referenceTime.isNotEmpty ? ' · 采集于 ${_location!.referenceTime}' : ''}',
                      style: SalesText.t4,
                    ),
                  ],
                )
              else if (_locationError != null)
                Text(
                  _locationError!,
                  style: SalesText.t3.copyWith(color: SalesColors.red),
                )
              else
                Text('尚未获取定位', style: SalesText.t3),
            ],
          ),
        ),
        const SizedBox(height: 16),
        AppButton(
          _checkingIn
              ? '正在签到…'
              : _location != null
              ? '确认签到'
              : '获取定位并签到',
          key: const Key('visit-checkin-submit'),
          block: true,
          busy: _locating || _checkingIn,
          onPressed: _locationCapable ? _locateAndCheckin : null,
        ),
        const SizedBox(height: 8),
        const Text(
          '签到即代表到达客户门店；有效拜访以完成离店结果为准（服务端判定）。',
          textAlign: TextAlign.center,
          style: SalesText.t4,
        ),
      ],
    );
  }

  Widget _buildSuccess(VisitCheckinResult result) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      children: [
        const Icon(
          Icons.check_circle_outline,
          size: 52,
          color: SalesColors.green,
        ),
        const SizedBox(height: 12),
        Text(
          result.repeated ? '今日已签到过' : '签到成功',
          textAlign: TextAlign.center,
          style: SalesText.lg,
        ),
        const SizedBox(height: 6),
        Text(
          widget.customerName,
          textAlign: TextAlign.center,
          style: SalesText.t2,
        ),
        const SizedBox(height: 12),
        AppCard(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              _row('拜访编号', result.recordId),
              _row('签到时间', result.checkinTime),
              _row('当前状态', result.status == 'VISITING' ? '拜访中' : result.status),
            ],
          ),
        ),
        if (result.repeated) ...[
          const SizedBox(height: 12),
          const Text(
            '该客户今日已存在拜访记录，本次沿用首次签到结果。',
            textAlign: TextAlign.center,
            style: SalesText.t4,
          ),
        ],
        const SizedBox(height: 20),
        AppButton(
          '填写离店结果',
          block: true,
          onPressed: () {
            widget.onSuccess?.call(result);
            context.pushReplacement(
              '/visit/result'
              '?recordId=${Uri.encodeComponent(result.recordId)}'
              '&customerCode=${Uri.encodeComponent(result.customerCode)}'
              '&customerName=${Uri.encodeComponent(result.customerName)}',
            );
          },
        ),
        const SizedBox(height: 10),
        AppButton(
          '返回计划',
          kind: AppButtonKind.line,
          block: true,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ],
    );
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 76, child: Text(label, style: SalesText.t4)),
        Expanded(child: Text(value, style: SalesText.t2)),
      ],
    ),
  );
}
