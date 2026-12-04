import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/visit_checkout_draft.dart';
import '../../models/visit_record.dart';
import '../../services/api_service.dart';
import '../../services/receipt_proof_picker.dart';
import '../../services/sales_app_photo_uploader.dart';
import '../../services/visit_checkout_draft_store.dart';
import '../../services/visit_location_gateway.dart';
import '../../services/visit_service.dart';
import '../../theme/sales_theme.dart';
import '../../utils/server_url.dart';
import '../../utils/uuid.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';
import 'visit_location_banner.dart';

/// 拜访结果与离店（原型屏 27）。
///
/// 结果类型只取服务端枚举 ORDER/RECEIPT/RETURN/COMMUNICATION；选择带
/// 单据的结果时必须显式填写对应单号（refs），服务端校验同客户/本人
/// 真实性，不按时间猜测。离店失败（校验不过/照片缺失等）明确提示，
/// 草稿保留以便修正后重试；成功后才凭服务端 leaveTime/validVisit 展示。
class VisitResultPage extends StatefulWidget {
  final String recordId;
  final String? customerCode;
  final String? customerName;
  final VisitService? service;
  final VisitCheckoutDraftStore? draftStore;
  final VisitLocationGateway? locationGateway;
  final SalesAppPhotoUploader? uploader;
  final ReceiptProofPicker? proofPicker;
  final ValueChanged<VisitCheckoutResult>? onSuccess;

  const VisitResultPage({
    super.key,
    required this.recordId,
    this.customerCode,
    this.customerName,
    this.service,
    this.draftStore,
    this.locationGateway,
    this.uploader,
    this.proofPicker,
    this.onSuccess,
  });

  @override
  State<VisitResultPage> createState() => _VisitResultPageState();
}

class _VisitResultPageState extends State<VisitResultPage> {
  static const _resultOptions = [
    ('ORDER', '开了订单'),
    ('RECEIPT', '收了款'),
    ('RETURN', '提交退货'),
    ('COMMUNICATION', '仅沟通'),
  ];

  late final VisitService _service = widget.service ?? VisitService.instance;
  late final VisitCheckoutDraftStore _store =
      widget.draftStore ?? VisitCheckoutDraftStore();
  late final VisitLocationGateway _gateway =
      widget.locationGateway ?? const UnavailableVisitLocationGateway();
  late final SalesAppPhotoUploader _uploader =
      widget.uploader ?? SalesAppPhotoUploader.instance;
  late final ReceiptProofPicker _picker =
      widget.proofPicker ?? const MethodChannelReceiptProofPicker();

  late final TextEditingController _orderCtrl = TextEditingController();
  late final TextEditingController _receiptCtrl = TextEditingController();
  late final TextEditingController _applyCtrl = TextEditingController();
  late final TextEditingController _commCtrl = TextEditingController();

  String _clientRequestId = '';
  List<String> _results = const [];
  List<VisitPhoto> _photos = const [];
  bool _restoring = true;
  bool _uploading = false;
  bool _locating = false;
  bool _submitting = false;
  VisitLocation? _location;
  String? _locationError;
  VisitCheckoutResult? _success;

  bool get _locationCapable => _gateway is! UnavailableVisitLocationGateway;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _orderCtrl.dispose();
    _receiptCtrl.dispose();
    _applyCtrl.dispose();
    _commCtrl.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final draft = await _store.load();
    if (!mounted) return;
    setState(() {
      if (draft != null && draft.recordId == widget.recordId) {
        _clientRequestId = draft.clientRequestId;
        _results = draft.results;
        _orderCtrl.text = draft.orderNo;
        _receiptCtrl.text = draft.receiptNo;
        _applyCtrl.text = draft.applyNo;
        _commCtrl.text = draft.communication;
        _photos = draft.photos;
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
    if (_restoring) return;
    _store.save(
      VisitCheckoutDraft(
        clientRequestId: _clientRequestId,
        recordId: widget.recordId,
        customerCode: widget.customerCode ?? '',
        customerName: widget.customerName ?? '',
        results: _results,
        orderNo: _orderCtrl.text.trim(),
        receiptNo: _receiptCtrl.text.trim(),
        applyNo: _applyCtrl.text.trim(),
        communication: _commCtrl.text.trim(),
        photos: _photos,
        longitude: _location?.longitude,
        latitude: _location?.latitude,
        accuracy: _location?.accuracy,
        referenceTime: _location?.referenceTime ?? '',
      ),
    );
  }

  void _toggleResult(String code) {
    setState(() {
      final set = _results.toSet();
      if (set.contains(code)) {
        set.remove(code);
      } else {
        set.add(code);
      }
      // 保持服务端枚举顺序展示
      _results = _resultOptions
          .map((row) => row.$1)
          .where(set.contains)
          .toList(growable: false);
    });
    _saveDraft();
  }

  Future<void> _pickPhoto({required bool fromCamera}) async {
    if (_uploading) return;
    try {
      final file = await _picker.pick(fromCamera: fromCamera);
      if (file == null || !mounted) return;
      setState(() => _uploading = true);
      final photo = await _uploader.upload(bizType: 'VISIT', file: file);
      if (!mounted) return;
      setState(() {
        _photos = List<VisitPhoto>.of(_photos)..add(photo);
      });
      _saveDraft();
    } catch (e) {
      if (mounted) {
        toast(context, ApiService.friendlyError(e), error: true);
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _removePhoto(int index) {
    setState(() {
      _photos = List<VisitPhoto>.of(_photos)..removeAt(index);
    });
    _saveDraft();
  }

  String? _localCheck() {
    if (_results.isEmpty) return '请至少选择一个拜访结果';
    if (_results.contains('ORDER') && _orderCtrl.text.trim().isEmpty) {
      return '选择「开了订单」时必须填写订单号';
    }
    if (_results.contains('RECEIPT') && _receiptCtrl.text.trim().isEmpty) {
      return '选择「收了款」时必须填写收款单号';
    }
    if (_results.contains('RETURN') && _applyCtrl.text.trim().isEmpty) {
      return '选择「提交退货」时必须填写退货单号';
    }
    return null;
  }

  Future<void> _submit() async {
    final localError = _localCheck();
    if (localError != null) {
      toast(context, localError, error: true);
      return;
    }
    if (!_locationCapable || _locating || _submitting) return;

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
      // 定位与幂等键一起持久化：请求结果不明时重试必须回放同一载荷。
      _saveDraft();
    }

    setState(() => _submitting = true);
    try {
      final result = await _service.checkout(
        clientRequestId: _clientRequestId,
        recordId: widget.recordId,
        results: _results,
        orderNo: _orderCtrl.text,
        receiptNo: _receiptCtrl.text,
        applyNo: _applyCtrl.text,
        communication: _commCtrl.text,
        photos: _photos,
        longitude: location.longitude,
        latitude: location.latitude,
        accuracy: location.accuracy,
        referenceTime: location.referenceTime,
      );
      if (!mounted) return;
      await _store.clear(_clientRequestId);
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _success = result;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _submitting = false);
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
              title: '拜访结果与离店',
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
      key: const Key('visit-result-form'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        AppCard(
          margin: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.customerName ?? widget.customerCode ?? '',
                style: SalesText.lg,
              ),
              const SizedBox(height: 4),
              Text('拜访编号：${widget.recordId}', style: SalesText.t4),
            ],
          ),
        ),
        if (!_locationCapable)
          const LocationUnavailableBanner(
            message: '定位能力待接入，暂时无法完成真实离店；请升级客户端后重试。',
          ),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('离店定位', style: SalesText.label),
              const SizedBox(height: 6),
              if (_location != null)
                Text(
                  '定位已就绪：经度 ${_location!.longitude.toStringAsFixed(6)}，'
                  '纬度 ${_location!.latitude.toStringAsFixed(6)}\n'
                  '精度 ${_location!.accuracy?.toStringAsFixed(1) ?? '—'}m'
                  '${_location!.referenceTime.isNotEmpty ? ' · 采集于 ${_location!.referenceTime}' : ''}',
                  style: SalesText.t3,
                )
              else if (_locationError != null)
                Text(
                  _locationError!,
                  style: SalesText.t3.copyWith(color: SalesColors.red),
                )
              else
                Text('点击完成离店时获取一次真实定位', style: SalesText.t3),
            ],
          ),
        ),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('本次拜访结果（可多选）', style: SalesText.label),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final option in _resultOptions)
                    FilterChip(
                      key: Key('visit-result-${option.$1}'),
                      label: Text(option.$2),
                      selected: _results.contains(option.$1),
                      onSelected: (_) => _toggleResult(option.$1),
                    ),
                ],
              ),
              if (_results.contains('ORDER')) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const Key('visit-result-order-no'),
                  controller: _orderCtrl,
                  decoration: const InputDecoration(
                    labelText: '订单号（必填）',
                    hintText: '填写本客户本次产生的订单号',
                  ),
                  onChanged: (_) => _saveDraft(),
                ),
              ],
              if (_results.contains('RECEIPT')) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const Key('visit-result-receipt-no'),
                  controller: _receiptCtrl,
                  decoration: const InputDecoration(
                    labelText: '收款单号（必填）',
                    hintText: '填写本客户本次收到的收款单号',
                  ),
                  onChanged: (_) => _saveDraft(),
                ),
              ],
              if (_results.contains('RETURN')) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const Key('visit-result-apply-no'),
                  controller: _applyCtrl,
                  decoration: const InputDecoration(
                    labelText: '退货单号（必填）',
                    hintText: '填写本客户本次提交的退货单号',
                  ),
                  onChanged: (_) => _saveDraft(),
                ),
              ],
            ],
          ),
        ),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('沟通记录（选填）', style: SalesText.label),
              const SizedBox(height: 8),
              TextField(
                key: const Key('visit-result-communication'),
                controller: _commCtrl,
                maxLines: 4,
                maxLength: 2000,
                decoration: const InputDecoration(
                  hintText: '记录本次沟通要点（不超过 2000 字）',
                ),
                onChanged: (_) => _saveDraft(),
              ),
            ],
          ),
        ),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('门店照片（现场实拍）', style: SalesText.label),
              const SizedBox(height: 8),
              if (_photos.isEmpty)
                Text('尚未拍摄照片', style: SalesText.t3)
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < _photos.length; i++)
                      _PhotoThumb(
                        photo: _photos[i],
                        onRemove: () => _removePhoto(i),
                      ),
                  ],
                ),
              const SizedBox(height: 10),
              Row(
                children: [
                  SizedBox(
                    width: 120,
                    child: AppButton(
                      '拍照',
                      kind: AppButtonKind.ghost,
                      height: 40,
                      busy: _uploading,
                      onPressed: _uploading
                          ? null
                          : () => _pickPhoto(fromCamera: true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 120,
                    child: AppButton(
                      '相册',
                      kind: AppButtonKind.ghost,
                      height: 40,
                      busy: _uploading,
                      onPressed: _uploading
                          ? null
                          : () => _pickPhoto(fromCamera: false),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text('照片即时上传，离店时一并提交；是否必拍由服务端参数决定。', style: SalesText.t4),
            ],
          ),
        ),
        const SizedBox(height: 16),
        AppButton(
          _locating
              ? '正在定位…'
              : _submitting
              ? '正在离店…'
              : '完成离店',
          key: const Key('visit-checkout-submit'),
          block: true,
          busy: _locating || _submitting,
          onPressed: _locationCapable ? _submit : null,
        ),
        const SizedBox(height: 8),
        const Text(
          '有效拜访由服务端判定（签到 + 离店 + 至少一项结果）；'
          '关联单号必须真实存在且属于本客户。',
          textAlign: TextAlign.center,
          style: SalesText.t4,
        ),
      ],
    );
  }

  Widget _buildSuccess(VisitCheckoutResult result) {
    final labels = VisitRecordItem(
      recordId: result.recordId,
      customerCode: widget.customerCode ?? '',
      customerName: widget.customerName ?? '',
      checkinTime: result.checkinTime,
      leaveTime: result.leaveTime,
      status: result.status,
      resultsRaw: result.results,
      communication: '',
      planSource: '',
      validVisit: result.validVisit,
      photoCount: _photos.length,
    ).resultLabels;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      children: [
        Icon(
          result.validVisit ? Icons.check_circle_outline : Icons.info_outline,
          size: 52,
          color: result.validVisit ? SalesColors.green : SalesColors.amber,
        ),
        const SizedBox(height: 12),
        Text(
          result.validVisit ? '本次拜访已完成' : '已完成离店',
          textAlign: TextAlign.center,
          style: SalesText.lg,
        ),
        const SizedBox(height: 6),
        Text(
          result.validVisit ? '服务端判定为有效拜访' : '服务端判定本次不计有效拜访',
          textAlign: TextAlign.center,
          style: SalesText.t3,
        ),
        const SizedBox(height: 12),
        AppCard(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              _row('拜访编号', result.recordId),
              _row('签到时间', result.checkinTime),
              _row('离店时间', result.leaveTime),
              _row('拜访结果', labels.isEmpty ? result.results : labels.join('、')),
            ],
          ),
        ),
        const SizedBox(height: 20),
        AppButton(
          '返回计划',
          block: true,
          onPressed: () {
            widget.onSuccess?.call(result);
            // 回真实计划页（栈内已有则弹回，计划页监听路由变化自行刷新）
            context.go('/visit/plan');
          },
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

class _PhotoThumb extends StatelessWidget {
  final VisitPhoto photo;
  final VoidCallback onRemove;

  const _PhotoThumb({required this.photo, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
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
        Positioned(
          top: 4,
          right: 4,
          child: GestureDetector(
            onTap: onRemove,
            child: Container(
              width: 22,
              height: 22,
              decoration: const BoxDecoration(
                color: Color(0x99000000),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.close, size: 14, color: Colors.white),
            ),
          ),
        ),
      ],
    );
  }
}
