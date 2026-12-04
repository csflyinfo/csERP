import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../models/customer_change.dart';
import '../../models/customer_change_draft.dart';
import '../../models/customer_detail.dart';
import '../../models/visit_record.dart';
import '../../services/api_service.dart';
import '../../services/customer_change_draft_store.dart';
import '../../services/customer_change_service.dart';
import '../../services/customer_service.dart';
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

/// 客户档案纠错申请（原型屏 7 / 方案 §5.3）。
///
/// 只允许提交服务端白名单五类字段（联系人/电话/定位/门店照片/收货地址）。
/// 「未提交」与「明确清空」严格区分：字段未改动不发送（= 不修改），
/// 清空发送空值（= 明确清空）。审核通过前档案仍按原值正常交易，
/// 页面明示这一点，绝不宣称档案已直接修改。
class CustomerChangePage extends StatefulWidget {
  final String customerCode;
  final String? initialCustomerName;

  /// 客户详情已返回门店照片；入口也可显式传入同一真实 URL 覆盖预填值。
  final String? initialStorePhotoUrl;
  final CustomerChangeService? service;
  final CustomerChangeDraftStore? draftStore;
  final CustomerService? customerService;
  final SalesAppPhotoUploader? uploader;
  final ReceiptProofPicker? proofPicker;
  final VisitLocationGateway? locationGateway;
  final ValueChanged<CustomerChangeSubmitResult>? onSuccess;

  const CustomerChangePage({
    super.key,
    required this.customerCode,
    this.initialCustomerName,
    this.initialStorePhotoUrl,
    this.service,
    this.draftStore,
    this.customerService,
    this.uploader,
    this.proofPicker,
    this.locationGateway,
    this.onSuccess,
  });

  @override
  State<CustomerChangePage> createState() => _CustomerChangePageState();
}

class _CustomerChangePageState extends State<CustomerChangePage> {
  late final CustomerChangeService _service =
      widget.service ?? CustomerChangeService.instance;
  late final CustomerChangeDraftStore _store =
      widget.draftStore ?? CustomerChangeDraftStore();
  late final CustomerService _customerService =
      widget.customerService ?? CustomerService.instance;
  late final SalesAppPhotoUploader _uploader =
      widget.uploader ?? SalesAppPhotoUploader.instance;
  late final ReceiptProofPicker _picker =
      widget.proofPicker ?? const MethodChannelReceiptProofPicker();
  late final VisitLocationGateway _gateway =
      widget.locationGateway ?? const UnavailableVisitLocationGateway();

  late final TextEditingController _contactCtrl = TextEditingController();
  late final TextEditingController _mobileCtrl = TextEditingController();
  late final TextEditingController _reasonCtrl = TextEditingController();

  String _clientRequestId = '';
  String _customerName = '';
  // 原始快照（判定「未提交」基准）
  String _origContact = '';
  String _origMobile = '';
  double? _origLongitude;
  double? _origLatitude;
  String _origStorePhotoUrl = '';
  List<CustomerChangeAddress> _origAddresses = const [];
  // 当前工作值
  VisitLocation? _location;
  String? _locationError;
  VisitPhoto? _photo;
  bool _photoCleared = false;
  List<CustomerChangeAddress> _addresses = const [];
  bool _addressesTouched = false;

  bool _locating = false;
  bool _uploading = false;
  bool _submitting = false;
  bool _loading = true;
  bool _restored = false;
  String? _loadError;
  CustomerChangeSubmitResult? _success;

  bool get _locationCapable => _gateway is! UnavailableVisitLocationGateway;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _contactCtrl.dispose();
    _mobileCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final draft = await _store.load();
      final detail = await _customerService.detail(widget.customerCode);
      if (!mounted) return;
      final draftMatches =
          draft != null && draft.customerCode == widget.customerCode;
      setState(() {
        _customerName = widget.initialCustomerName ?? detail.customerName;
        _origContact = detail.contactName ?? '';
        _origMobile = detail.mobile ?? '';
        _origLongitude = detail.longitude;
        _origLatitude = detail.latitude;
        _origStorePhotoUrl =
            widget.initialStorePhotoUrl ?? detail.storePhotoUrl ?? '';
        _origAddresses = detail.addresses
            .map(_toChangeAddress)
            .toList(growable: false);

        if (draftMatches) {
          _clientRequestId = draft.clientRequestId;
          _contactCtrl.text = draft.contactName ?? _origContact;
          _mobileCtrl.text = draft.mobile ?? _origMobile;
          _reasonCtrl.text = draft.reason ?? '';
          if (draft.locationTouched) {
            _location = (draft.longitude != null && draft.latitude != null)
                ? VisitLocation(
                    longitude: draft.longitude!,
                    latitude: draft.latitude!,
                  )
                : null;
          } else {
            _location = (_origLongitude != null && _origLatitude != null)
                ? VisitLocation(
                    longitude: _origLongitude!,
                    latitude: _origLatitude!,
                  )
                : null;
          }
          if (draft.storePhotoUrl != null &&
              draft.storePhotoObjectKey != null) {
            if (draft.storePhotoUrl!.isEmpty) {
              _photoCleared = true;
              _photo = null;
            } else {
              _photo = VisitPhoto(
                url: draft.storePhotoUrl!,
                objectKey: draft.storePhotoObjectKey!,
              );
              _photoCleared = false;
            }
          }
          if (draft.addresses != null) {
            _addresses = draft.addresses!;
            _addressesTouched = true;
          } else {
            _addresses = _origAddresses;
            _addressesTouched = false;
          }
        } else {
          _clientRequestId = uuidV4();
          _contactCtrl.text = _origContact;
          _mobileCtrl.text = _origMobile;
          _location = (_origLongitude != null && _origLatitude != null)
              ? VisitLocation(
                  longitude: _origLongitude!,
                  latitude: _origLatitude!,
                )
              : null;
          _photo = _origStorePhotoUrl.isEmpty
              ? null
              : VisitPhoto(
                  url: _origStorePhotoUrl,
                  objectKey: 'SALES_APP/原档案照片/',
                );
          _photoCleared = false;
          _addresses = _origAddresses;
          _addressesTouched = false;
        }
        _restored = true;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = ApiService.friendlyError(e);
        });
      }
    }
  }

  static CustomerChangeAddress _toChangeAddress(CustomerAddress a) =>
      CustomerChangeAddress(
        addressId: a.addressId,
        addressName: a.addressName ?? '',
        contactName: a.contactName ?? '',
        contactMobile: a.contactMobile ?? '',
        province: a.province ?? '',
        city: a.city ?? '',
        district: a.district ?? '',
        detailAddress: a.detailAddress ?? '',
        longitude: a.longitude,
        latitude: a.latitude,
        isDefault: a.isDefault,
        sortOrder: a.sortOrder ?? 0,
        remark: a.remark ?? '',
      );

  // ============================ 草稿 ============================

  void _saveDraft() {
    if (!_restored) return;
    unawaited(
      _store.save(
        CustomerChangeDraft(
          clientRequestId: _clientRequestId,
          customerCode: widget.customerCode,
          contactName: _contactChanged ? _contactCtrl.text.trim() : null,
          mobile: _mobileChanged ? _mobileCtrl.text.trim() : null,
          locationTouched: _locationChanged,
          longitude: _locationChanged ? _location?.longitude : null,
          latitude: _locationChanged ? _location?.latitude : null,
          storePhotoUrl: _photoChanged
              ? (_photoCleared ? '' : _photo?.url)
              : null,
          storePhotoObjectKey: _photoChanged
              ? (_photoCleared ? '' : _photo?.objectKey)
              : null,
          addresses: _addressesTouched ? _addresses : null,
          reason: _reasonCtrl.text.trim().isEmpty
              ? null
              : _reasonCtrl.text.trim(),
        ),
      ),
    );
  }

  // ============================ 变更判定 ============================

  bool get _contactChanged {
    final text = _contactCtrl.text.trim();
    return text != _origContact;
  }

  bool get _mobileChanged {
    final text = _mobileCtrl.text.trim();
    return text != _origMobile;
  }

  bool get _locationChanged {
    // null == null 才是“原档案和当前都没有定位”；用 NaN 占位会把这种
    // 未修改状态误判为变更。草稿另存 locationTouched，避免恢复时丢失语义。
    return _location?.longitude != _origLongitude ||
        _location?.latitude != _origLatitude;
  }

  bool get _photoChanged {
    if (_photoCleared) return _origStorePhotoUrl.isNotEmpty;
    if (_photo == null) return false;
    return _photo!.url != _origStorePhotoUrl;
  }

  bool get _hasChanges =>
      _contactChanged ||
      _mobileChanged ||
      _locationChanged ||
      _photoChanged ||
      _addressesTouched;

  /// 变更摘要（提交前展示给用户确认）。
  List<String> get _changeSummary {
    final parts = <String>[];
    if (_contactChanged) parts.add('联系人变更');
    if (_mobileChanged) parts.add('联系电话变更');
    if (_locationChanged) parts.add('门店定位变更');
    if (_photoChanged) parts.add('门头照更新');
    if (_addressesTouched) parts.add('收货地址变更');
    if (_reasonCtrl.text.trim().isNotEmpty) parts.add('附变更说明');
    return parts;
  }

  // ============================ 动作 ============================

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
        // 重新定位失败不等于用户要清空原档案坐标；保留当前值，
        // 避免随后提交其他字段时把失败误记成定位变更。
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
      setState(() {
        _photo = photo;
        _photoCleared = false;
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

  void _clearPhoto() {
    setState(() {
      _photo = null;
      _photoCleared = true;
    });
    _saveDraft();
  }

  Future<void> _addAddress() async {
    final created = await _openAddressEditor(null);
    if (created == null) return;
    setState(() {
      _addresses = List<CustomerChangeAddress>.of(_addresses)..add(created);
      _addressesTouched = true;
    });
    _saveDraft();
  }

  Future<void> _editAddress(int index) async {
    final updated = await _openAddressEditor(_addresses[index]);
    if (updated == null) return;
    setState(() {
      final list = List<CustomerChangeAddress>.of(_addresses);
      list[index] = updated;
      _addresses = list;
      _addressesTouched = true;
    });
    _saveDraft();
  }

  void _deleteAddress(int index) {
    setState(() {
      final list = List<CustomerChangeAddress>.of(_addresses)..removeAt(index);
      if (list.any((a) => a.isDefault)) {
        _addresses = list;
      } else if (list.isNotEmpty) {
        // 删除默认地址后把第一条设为默认（与服务端「默认地址必唯一」保持一致）
        list[0] = list[0].copyWith(isDefault: true);
        _addresses = list;
      } else {
        _addresses = const [];
      }
      _addressesTouched = true;
    });
    _saveDraft();
  }

  void _toggleDefault(int index) {
    setState(() {
      final list = List<CustomerChangeAddress>.of(_addresses);
      final target = list[index];
      list[index] = target.copyWith(isDefault: !target.isDefault);
      if (target.isDefault) {
        // 取消默认：若没有其他默认地址则保持原样（服务端要求默认地址唯一存在）
        if (!list.any((a) => a.isDefault)) {
          list[index] = target;
        }
      } else {
        // 设为新默认：其余全部取消
        for (var i = 0; i < list.length; i++) {
          if (i != index && list[i].isDefault) {
            list[i] = list[i].copyWith(isDefault: false);
          }
        }
      }
      _addresses = list;
      _addressesTouched = true;
    });
    _saveDraft();
  }

  Future<CustomerChangeAddress?> _openAddressEditor(
    CustomerChangeAddress? existing,
  ) async {
    final result = await showModalBottomSheet<CustomerChangeAddress>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _AddressEditorSheet(existing: existing),
    );
    return result;
  }

  Future<void> _submit() async {
    if (!_hasChanges) {
      toast(context, '请至少提交一项可修改字段', error: true);
      return;
    }
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final result = await _service.submit(
        clientRequestId: _clientRequestId,
        customerCode: widget.customerCode,
        contactName: _contactChanged ? _contactCtrl.text.trim() : null,
        mobile: _mobileChanged ? _mobileCtrl.text.trim() : null,
        longitude: _locationChanged ? _location?.longitude : null,
        latitude: _locationChanged ? _location?.latitude : null,
        storePhotoUrl: _photoChanged
            ? (_photoCleared ? '' : _photo?.url)
            : null,
        storePhotoObjectKey: _photoChanged
            ? (_photoCleared ? '' : _photo?.objectKey)
            : null,
        addresses: _addressesTouched ? _addresses : null,
        reason: _reasonCtrl.text.trim().isEmpty
            ? null
            : _reasonCtrl.text.trim(),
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
              title: '档案变更申请',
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
    if (_loading) {
      return const SizedBox(height: 300, child: AppLoadingView());
    }
    if (_loadError != null) {
      return SizedBox(
        height: 400,
        child: AppErrorView(message: _loadError!, onRetry: _load),
      );
    }
    return ListView(
      key: const Key('customer-change-form'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        AppCard(
          margin: EdgeInsets.zero,
          backgroundColor: SalesColors.brandSoft,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.info_outline,
                size: 16,
                color: SalesColors.brand,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '变更申请审核通过前，$_customerName 的档案仍按原值正常交易；'
                  '本次变更只体现在申请进度中，不代表档案已修改。',
                  style: SalesText.t3.copyWith(color: SalesColors.brand),
                ),
              ),
            ],
          ),
        ),
        if (!_locationCapable)
          const LocationUnavailableBanner(
            message: '定位能力待接入：门店定位无法重新采集，可保留原档案定位或跳过。',
          ),
        AppCard(
          child: Column(
            children: [
              _label('联系人'),
              TextField(
                key: const Key('customer-change-contact'),
                controller: _contactCtrl,
                decoration: const InputDecoration(hintText: '未填写则不提交变更'),
                onChanged: (_) => _saveDraft(),
              ),
              const SizedBox(height: 12),
              _label('联系电话'),
              TextField(
                key: const Key('customer-change-mobile'),
                controller: _mobileCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(hintText: '未填写则不提交变更'),
                onChanged: (_) => _saveDraft(),
              ),
              const SizedBox(height: 12),
              _label('门店定位'),
              if (_location != null)
                Text(
                  _locationChanged
                      ? '新定位：经度 ${_location!.longitude.toStringAsFixed(6)}，'
                            '纬度 ${_location!.latitude.toStringAsFixed(6)}'
                            '${_location!.accuracy != null ? '，精度 ${_location!.accuracy!.toStringAsFixed(1)}m' : ''}'
                      : '当前档案定位：经度 ${_location!.longitude.toStringAsFixed(6)}，'
                            '纬度 ${_location!.latitude.toStringAsFixed(6)}',
                  style: SalesText.t3,
                )
              else
                Text('档案无定位记录', style: SalesText.t3),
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
                width: 160,
                child: AppButton(
                  _locating ? '定位中…' : '重新定位',
                  key: const Key('customer-change-relocate'),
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
              _label('门店照片'),
              if (_photo != null)
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.network(
                        resolveServerUrl(_photo!.url),
                        headers: serverImageHeaders(_photo!.url),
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
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _photoCleared ? '已选择清除照片（提交后门店照片将被清空）' : '当前照片已就绪',
                        style: SalesText.t4,
                      ),
                    ),
                  ],
                )
              else if (_photoCleared)
                Text(
                  '已选择清除照片（提交后门店照片将被清空）',
                  style: SalesText.t3.copyWith(color: SalesColors.red),
                )
              else
                Text('档案暂无门店照片', style: SalesText.t3),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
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
                  Expanded(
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
                  if (_origStorePhotoUrl.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: AppButton(
                        '清除',
                        kind: AppButtonKind.danger,
                        height: 40,
                        onPressed: _uploading ? null : _clearPhoto,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: _label('收货地址')),
                  TextButton(
                    key: const Key('customer-change-add-address'),
                    onPressed: _addAddress,
                    child: const Text('+ 新增地址'),
                  ),
                ],
              ),
              if (_addresses.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '暂无收货地址（提交后原地址将被清空）',
                    style: SalesText.t3.copyWith(color: SalesColors.red),
                  ),
                )
              else
                for (var i = 0; i < _addresses.length; i++)
                  _AddressRow(
                    index: i,
                    address: _addresses[i],
                    onEdit: () => _editAddress(i),
                    onDelete: () => _deleteAddress(i),
                    onToggleDefault: () => _toggleDefault(i),
                  ),
            ],
          ),
        ),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _label('变更说明（选填）'),
              TextField(
                key: const Key('customer-change-reason'),
                controller: _reasonCtrl,
                maxLines: 3,
                maxLength: 300,
                decoration: const InputDecoration(hintText: '说明本次变更的原因，便于后台审核'),
                onChanged: (_) => _saveDraft(),
              ),
            ],
          ),
        ),
        if (_hasChanges) ...[
          const SizedBox(height: 12),
          AppCard(
            margin: EdgeInsets.zero,
            backgroundColor: SalesColors.brandSoft,
            child: Text(
              '本次将提交：${_changeSummary.join('、')}',
              style: SalesText.t3.copyWith(color: SalesColors.brand),
            ),
          ),
        ],
        const SizedBox(height: 16),
        AppButton(
          '提交变更申请',
          key: const Key('customer-change-submit'),
          block: true,
          busy: _submitting,
          onPressed: _submit,
        ),
        const SizedBox(height: 8),
        const Text(
          '同一客户同时只能存在一条待审核变更；未改动的字段不会被提交。',
          textAlign: TextAlign.center,
          style: SalesText.t4,
        ),
      ],
    );
  }

  Widget _buildSuccess(CustomerChangeSubmitResult result) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      children: [
        const Icon(
          Icons.check_circle_outline,
          size: 52,
          color: SalesColors.green,
        ),
        const SizedBox(height: 12),
        Text('变更申请已提交', textAlign: TextAlign.center, style: SalesText.lg),
        const SizedBox(height: 6),
        Text(_customerName, textAlign: TextAlign.center, style: SalesText.t2),
        const SizedBox(height: 12),
        AppCard(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              _row('申请编号', result.applyId),
              _row('客户编码', result.customerCode),
              _row('当前状态', '待审核'),
            ],
          ),
        ),
        const SizedBox(height: 12),
        AppCard(
          margin: EdgeInsets.zero,
          child: Row(
            children: [
              const Icon(
                Icons.info_outline,
                size: 16,
                color: SalesColors.amber,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '审核通过前 $_customerName 档案仍按原值正常交易；审核结果以进度页面为准。',
                  style: SalesText.t3.copyWith(color: SalesColors.amber),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        AppButton(
          '查看申请进度',
          block: true,
          onPressed: () {
            widget.onSuccess?.call(result);
            context.pushReplacement('/customer-change/list');
          },
        ),
        const SizedBox(height: 10),
        AppButton(
          '返回',
          kind: AppButtonKind.line,
          block: true,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ],
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(text, style: SalesText.label),
  );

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

class _AddressRow extends StatelessWidget {
  final int index;
  final CustomerChangeAddress address;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onToggleDefault;

  const _AddressRow({
    required this.index,
    required this.address,
    required this.onEdit,
    required this.onDelete,
    required this.onToggleDefault,
  });

  @override
  Widget build(BuildContext context) {
    final name = [
      address.addressName,
      if (address.detailAddress.isNotEmpty) address.detailAddress,
      if (address.contactName.isNotEmpty) '联系人：${address.contactName}',
      if (address.contactMobile.isNotEmpty) address.contactMobile,
    ].where((s) => s.isNotEmpty).join(' · ');
    return Container(
      key: Key('customer-change-address-$index'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        border: index > 0
            ? const Border(top: BorderSide(color: SalesColors.line2))
            : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: onToggleDefault,
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: address.isDefault
                    ? SalesColors.brand
                    : Colors.transparent,
                border: Border.all(
                  color: address.isDefault
                      ? SalesColors.brand
                      : SalesColors.radioBorder,
                ),
              ),
              child: address.isDefault
                  ? const Icon(Icons.check, size: 14, color: Colors.white)
                  : null,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  address.isDefault ? '$name（默认）' : name,
                  style: SalesText.t2,
                ),
                const SizedBox(height: 2),
                Text(
                  '排序 ${address.sortOrder} · 备注：${address.remark.isEmpty ? '—' : address.remark}',
                  style: SalesText.t4,
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 18),
            color: SalesColors.ink2,
            onPressed: onEdit,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, size: 18),
            color: SalesColors.red,
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

/// 地址新增/编辑弹层：与服务端地址快照键一致，本地编辑不落库。
class _AddressEditorSheet extends StatefulWidget {
  final CustomerChangeAddress? existing;

  const _AddressEditorSheet({this.existing});

  @override
  State<_AddressEditorSheet> createState() => _AddressEditorSheetState();
}

class _AddressEditorSheetState extends State<_AddressEditorSheet> {
  late final TextEditingController _nameCtrl = TextEditingController(
    text: widget.existing?.addressName ?? '',
  );
  late final TextEditingController _contactCtrl = TextEditingController(
    text: widget.existing?.contactName ?? '',
  );
  late final TextEditingController _mobileCtrl = TextEditingController(
    text: widget.existing?.contactMobile ?? '',
  );
  late final TextEditingController _provinceCtrl = TextEditingController(
    text: widget.existing?.province ?? '',
  );
  late final TextEditingController _cityCtrl = TextEditingController(
    text: widget.existing?.city ?? '',
  );
  late final TextEditingController _districtCtrl = TextEditingController(
    text: widget.existing?.district ?? '',
  );
  late final TextEditingController _detailCtrl = TextEditingController(
    text: widget.existing?.detailAddress ?? '',
  );
  late final TextEditingController _remarkCtrl = TextEditingController(
    text: widget.existing?.remark ?? '',
  );
  late bool _isDefault = widget.existing?.isDefault ?? false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _contactCtrl.dispose();
    _mobileCtrl.dispose();
    _provinceCtrl.dispose();
    _cityCtrl.dispose();
    _districtCtrl.dispose();
    _detailCtrl.dispose();
    _remarkCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final detail = _detailCtrl.text.trim();
    if (detail.isEmpty) {
      toast(context, '详细地址不能为空', error: true);
      return;
    }
    final base = widget.existing;
    Navigator.of(context).pop(
      CustomerChangeAddress(
        addressId: base?.addressId ?? 'NEW-${uuidV4()}',
        addressName: _nameCtrl.text.trim(),
        contactName: _contactCtrl.text.trim(),
        contactMobile: _mobileCtrl.text.trim(),
        province: _provinceCtrl.text.trim(),
        city: _cityCtrl.text.trim(),
        district: _districtCtrl.text.trim(),
        detailAddress: detail,
        longitude: base?.longitude,
        latitude: base?.latitude,
        isDefault: _isDefault,
        sortOrder: base?.sortOrder ?? 0,
        remark: _remarkCtrl.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: DraggableScrollableSheet(
        initialChildSize: 0.9,
        maxChildSize: 0.95,
        builder: (context, scrollController) => Column(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Text('收货地址', style: SalesText.t2),
            ),
            Expanded(
              child: ListView(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  TextField(
                    key: const Key('address-editor-name'),
                    controller: _nameCtrl,
                    decoration: const InputDecoration(labelText: '地址名称'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('address-editor-contact'),
                    controller: _contactCtrl,
                    decoration: const InputDecoration(labelText: '收货联系人'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('address-editor-mobile'),
                    controller: _mobileCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(labelText: '收货电话'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('address-editor-province'),
                          controller: _provinceCtrl,
                          decoration: const InputDecoration(labelText: '省'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const Key('address-editor-city'),
                          controller: _cityCtrl,
                          decoration: const InputDecoration(labelText: '市'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const Key('address-editor-district'),
                          controller: _districtCtrl,
                          decoration: const InputDecoration(labelText: '区'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('address-editor-detail'),
                    controller: _detailCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: '详细地址（必填）'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('address-editor-remark'),
                    controller: _remarkCtrl,
                    decoration: const InputDecoration(labelText: '备注'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: Text('设为默认地址', style: SalesText.t2)),
                      Switch(
                        key: const Key('address-editor-default'),
                        value: _isDefault,
                        onChanged: (v) => setState(() => _isDefault = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  AppButton(
                    widget.existing == null ? '新增地址' : '保存修改',
                    block: true,
                    onPressed: _save,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
