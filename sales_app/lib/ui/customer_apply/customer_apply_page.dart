import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/customer_apply.dart';
import '../../models/customer_apply_draft.dart';
import '../../models/visit_record.dart';
import '../../services/api_service.dart';
import '../../services/customer_apply_draft_store.dart';
import '../../services/customer_apply_service.dart';
import '../../services/receipt_proof_picker.dart';
import '../../services/sales_app_photo_uploader.dart';
import '../../services/visit_location_gateway.dart';
import '../../theme/sales_theme.dart';
import '../../utils/server_url.dart';
import '../../utils/uuid.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_states.dart';
import '../../widgets/app_toast.dart';
import '../visit/visit_location_banner.dart';

/// 拓店申请（原型 dlg-custnew / 方案 A2）。
///
/// 门店名称/联系人/电话/经营地址必填（与后端一致）；渠道/预估等级/定位/
/// 门店照片选填。定位只认 VisitLocationGateway 的真实坐标；能力未接入时
/// 明确提示「定位能力待接入」且不传坐标，绝不伪造 0,0。
/// 提交必须在线（clientRequestId 幂等，服务端 CUST_APPLY_SUBMIT），
/// 成功后凭真实 applyNo 清草稿；审核结果只以服务端为准。
class CustomerApplyPage extends StatefulWidget {
  final CustomerApplyService? service;
  final CustomerApplyDraftStore? draftStore;
  final SalesAppPhotoUploader? uploader;
  final ReceiptProofPicker? proofPicker;
  final VisitLocationGateway? locationGateway;
  final ValueChanged<CustomerApplySubmitResult>? onSuccess;

  const CustomerApplyPage({
    super.key,
    this.service,
    this.draftStore,
    this.uploader,
    this.proofPicker,
    this.locationGateway,
    this.onSuccess,
  });

  @override
  State<CustomerApplyPage> createState() => _CustomerApplyPageState();
}

class _CustomerApplyPageState extends State<CustomerApplyPage> {
  static const _channelOptions = ['流通', '商超', '餐饮', '其他'];
  static const _levelOptions = ['重点', '普通'];

  late final CustomerApplyService _service =
      widget.service ?? CustomerApplyService.instance;
  late final CustomerApplyDraftStore _store =
      widget.draftStore ?? CustomerApplyDraftStore();
  late final SalesAppPhotoUploader _uploader =
      widget.uploader ?? SalesAppPhotoUploader.instance;
  late final ReceiptProofPicker _picker =
      widget.proofPicker ?? const MethodChannelReceiptProofPicker();
  late final VisitLocationGateway _gateway =
      widget.locationGateway ?? const UnavailableVisitLocationGateway();

  late final TextEditingController _nameCtrl = TextEditingController();
  late final TextEditingController _contactCtrl = TextEditingController();
  late final TextEditingController _mobileCtrl = TextEditingController();
  late final TextEditingController _addressCtrl = TextEditingController();

  String _clientRequestId = '';
  String _channel = '';
  String _level = '';
  VisitLocation? _location;
  String? _locationError;
  VisitPhoto? _photo;
  bool _locating = false;
  bool _uploading = false;
  bool _submitting = false;
  bool _restoring = true;
  CustomerApplySubmitResult? _success;

  bool get _locationCapable => _gateway is! UnavailableVisitLocationGateway;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _contactCtrl.dispose();
    _mobileCtrl.dispose();
    _addressCtrl.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final draft = await _store.load();
    if (!mounted) return;
    setState(() {
      if (draft != null) {
        _clientRequestId = draft.clientRequestId;
        _nameCtrl.text = draft.customerName;
        _contactCtrl.text = draft.contactName;
        _mobileCtrl.text = draft.mobile;
        _addressCtrl.text = draft.detailAddress;
        _channel = draft.channelType;
        _level = draft.estimatedLevel;
        _location = (draft.longitude != null && draft.latitude != null)
            ? VisitLocation(
                longitude: draft.longitude!,
                latitude: draft.latitude!,
              )
            : null;
        if (draft.storePhotoUrl.isNotEmpty &&
            draft.storePhotoObjectKey.isNotEmpty) {
          _photo = VisitPhoto(
            url: draft.storePhotoUrl,
            objectKey: draft.storePhotoObjectKey,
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
    unawaited(
      _store.save(
        CustomerApplyDraft(
          clientRequestId: _clientRequestId,
          customerName: _nameCtrl.text.trim(),
          contactName: _contactCtrl.text.trim(),
          mobile: _mobileCtrl.text.trim(),
          detailAddress: _addressCtrl.text.trim(),
          channelType: _channel,
          estimatedLevel: _level,
          longitude: _location?.longitude,
          latitude: _location?.latitude,
          storePhotoUrl: _photo?.url ?? '',
          storePhotoObjectKey: _photo?.objectKey ?? '',
        ),
      ),
    );
  }

  Future<void> _locate() async {
    if (!_locationCapable || _locating) return;
    setState(() {
      _locating = true;
      _locationError = null;
    });
    try {
      final location = await _gateway.locate();
      if (!mounted) return;
      setState(() {
        _location = location;
        _locating = false;
      });
      _saveDraft();
    } catch (e) {
      final failure = normalizeLocationError(e);
      if (!mounted) return;
      setState(() {
        _locating = false;
        _locationError = failure.message;
        // 重新获取失败保留上一次成功定位，避免有效草稿被一次权限/
        // 超时失败悄悄清空；用户仍可显式重新定位或继续提交。
      });
    }
  }

  Future<void> _pickPhoto({required bool fromCamera}) async {
    if (_uploading) return;
    try {
      final file = await _picker.pick(fromCamera: fromCamera);
      if (file == null || !mounted) return;
      setState(() => _uploading = true);
      final photo = await _uploader.upload(bizType: 'CUSTOMER', file: file);
      if (!mounted) return;
      setState(() => _photo = photo);
      _saveDraft();
    } catch (e) {
      if (mounted) {
        toast(context, ApiService.friendlyError(e), error: true);
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    final contact = _contactCtrl.text.trim();
    final mobile = _mobileCtrl.text.trim();
    final address = _addressCtrl.text.trim();
    if (name.isEmpty) {
      toast(context, '门店名称不能为空', error: true);
      return;
    }
    if (contact.isEmpty) {
      toast(context, '联系人不能为空', error: true);
      return;
    }
    if (mobile.isEmpty) {
      toast(context, '联系电话不能为空', error: true);
      return;
    }
    if (address.isEmpty) {
      toast(context, '经营地址不能为空', error: true);
      return;
    }
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final result = await _service.submit(
        clientRequestId: _clientRequestId,
        customerName: name,
        contactName: contact,
        mobile: mobile,
        detailAddress: address,
        channelType: _channel,
        estimatedLevel: _level,
        longitude: _location?.longitude,
        latitude: _location?.latitude,
        storePhotoUrl: _photo?.url ?? '',
        storePhotoObjectKey: _photo?.objectKey ?? '',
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
              title: '拓店申请',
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
      key: const Key('customer-apply-form'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        if (!_locationCapable)
          const LocationUnavailableBanner(
            message: '定位能力待接入，本次提交将不含门店位置；签到与定位类功能同样不可用。',
          ),
        AppCard(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              _label('门店名称'),
              TextField(
                key: const Key('customer-apply-name'),
                controller: _nameCtrl,
                decoration: const InputDecoration(hintText: '请输入门店名称'),
                onChanged: (_) => _saveDraft(),
              ),
              const SizedBox(height: 12),
              _label('联系人'),
              TextField(
                key: const Key('customer-apply-contact'),
                controller: _contactCtrl,
                decoration: const InputDecoration(hintText: '请输入联系人姓名'),
                onChanged: (_) => _saveDraft(),
              ),
              const SizedBox(height: 12),
              _label('联系电话'),
              TextField(
                key: const Key('customer-apply-mobile'),
                controller: _mobileCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(hintText: '请输入联系电话'),
                onChanged: (_) => _saveDraft(),
              ),
              const SizedBox(height: 12),
              _label('经营地址'),
              TextField(
                key: const Key('customer-apply-address'),
                controller: _addressCtrl,
                maxLines: 2,
                decoration: const InputDecoration(hintText: '请输入门店经营地址'),
                onChanged: (_) => _saveDraft(),
              ),
            ],
          ),
        ),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _label('渠道类型（选填）'),
              const SizedBox(height: 8),
              _chipRow(_channelOptions, _channel, (value) {
                setState(() => _channel = value);
                _saveDraft();
              }, 'customer-apply-channel'),
              const SizedBox(height: 14),
              _label('预估等级（选填）'),
              const SizedBox(height: 8),
              _chipRow(_levelOptions, _level, (value) {
                setState(() => _level = value);
                _saveDraft();
              }, 'customer-apply-level'),
            ],
          ),
        ),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _label('门店位置（选填）'),
              const SizedBox(height: 8),
              if (_location != null)
                Text(
                  '已记录位置：经度 ${_location!.longitude.toStringAsFixed(6)}，'
                  '纬度 ${_location!.latitude.toStringAsFixed(6)}'
                  '${_location!.accuracy != null ? '，精度 ${_location!.accuracy!.toStringAsFixed(1)}m' : ''}'
                  '${_location!.referenceTime.isNotEmpty ? '（采集于 ${_location!.referenceTime}）' : ''}',
                  style: SalesText.t3,
                )
              else
                Text('未记录位置', style: SalesText.t3),
              if (_locationError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _locationError!,
                    style: SalesText.t3.copyWith(color: SalesColors.red),
                  ),
                ),
              const SizedBox(height: 10),
              SizedBox(
                width: 150,
                child: AppButton(
                  _locating ? '定位中…' : '获取当前位置',
                  kind: AppButtonKind.ghost,
                  height: 40,
                  busy: _locating,
                  onPressed: _locationCapable ? _locate : null,
                ),
              ),
            ],
          ),
        ),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _label('门店照片（选填）'),
              const SizedBox(height: 8),
              if (_photo != null)
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.network(
                        resolveServerUrl(_photo!.url),
                        headers: serverImageHeaders(_photo!.url),
                        key: const Key('customer-apply-photo'),
                        width: 84,
                        height: 84,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 84,
                          height: 84,
                          color: SalesColors.line2,
                          alignment: Alignment.center,
                          child: const Text('图片加载失败', style: SalesText.t4),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '已上传：${_photo!.objectKey}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: SalesText.t4,
                      ),
                    ),
                  ],
                )
              else
                Text('未拍摄门店照片', style: SalesText.t3),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 8,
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
                  if (_photo != null)
                    SizedBox(
                      width: 80,
                      child: AppButton(
                        '重拍',
                        kind: AppButtonKind.danger,
                        height: 40,
                        onPressed: _uploading
                            ? null
                            : () => _pickPhoto(fromCamera: true),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        AppButton('提交申请', block: true, busy: _submitting, onPressed: _submit),
        const SizedBox(height: 8),
        const Text(
          '提交后将进入后台审核，审核结果以进度页面为准。',
          textAlign: TextAlign.center,
          style: SalesText.t4,
        ),
      ],
    );
  }

  Widget _buildSuccess(CustomerApplySubmitResult result) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      children: [
        const Icon(
          Icons.check_circle_outline,
          size: 52,
          color: SalesColors.green,
        ),
        const SizedBox(height: 12),
        Text('申请已提交', textAlign: TextAlign.center, style: SalesText.lg),
        const SizedBox(height: 6),
        Text(
          result.customerName,
          textAlign: TextAlign.center,
          style: SalesText.t2,
        ),
        const SizedBox(height: 12),
        AppCard(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              _row('申请单号', result.applyNo),
              _row('当前状态', '待审核'),
              _row('提交日期', result.createdAt),
            ],
          ),
        ),
        const SizedBox(height: 20),
        AppButton(
          '查看申请进度',
          block: true,
          onPressed: () {
            widget.onSuccess?.call(result);
            context.pushReplacement('/customer-apply/list');
          },
        ),
        const SizedBox(height: 10),
        AppButton(
          '继续填写下一家',
          kind: AppButtonKind.line,
          block: true,
          onPressed: () {
            setState(() {
              _success = null;
              _clientRequestId = uuidV4();
              _nameCtrl.clear();
              _contactCtrl.clear();
              _mobileCtrl.clear();
              _addressCtrl.clear();
              _channel = '';
              _level = '';
              _location = null;
              _locationError = null;
              _photo = null;
            });
          },
        ),
      ],
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(text, style: SalesText.label),
  );

  Widget _chipRow(
    List<String> options,
    String selected,
    ValueChanged<String> onSelected,
    String keyPrefix,
  ) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final option in options)
          ChoiceChip(
            key: Key('$keyPrefix-$option'),
            label: Text(option),
            selected: selected == option,
            onSelected: (_) => onSelected(selected == option ? '' : option),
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
