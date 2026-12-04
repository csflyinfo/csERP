import '../models/customer.dart';
import '../models/customer_detail.dart';
import 'api_service.dart';

/// 客户列表查询。归属、搜索、快捷筛选和分页全部由服务端执行。
class CustomerService {
  final ApiService _api;

  CustomerService(this._api);

  static final CustomerService instance = CustomerService(ApiService.instance);

  Future<CustomerPageData> page({
    required int pageNo,
    int pageSize = 20,
    Map<String, dynamic> filters = const {},
  }) async {
    final data = await _api.post(
      '/sales/app/customer/page',
      body: {'pageNo': pageNo, 'pageSize': pageSize, 'filters': filters},
    );
    if (data is! Map) {
      throw const FormatException('客户列表响应格式不正确');
    }
    return CustomerPageData.fromJson(Map<String, dynamic>.from(data));
  }

  Future<CustomerFilterOptions> filterOptions() async {
    final data = await _api.post('/sales/app/customer/filters', body: const {});
    if (data is! Map) {
      throw const FormatException('客户筛选项响应格式不正确');
    }
    return CustomerFilterOptions.fromJson(Map<String, dynamic>.from(data));
  }

  Future<Map<String, dynamic>> quickAddVisit(String customerCode) async {
    final data = await _api.post(
      '/sales/app/visit-plan/quick-add',
      body: {'customerCode': customerCode},
    );
    if (data is! Map) {
      throw const FormatException('加入拜访计划响应格式不正确');
    }
    return Map<String, dynamic>.from(data);
  }

  /// 客户 360 详情。金额字段按字段权限脱敏为 null（界面显示「—」，
  /// 不得当 0）；creditControlled=false 表示未设置正数授信。
  Future<CustomerDetail> detail(String customerCode) async {
    final data = await _api.post(
      '/sales/app/customer/detail',
      body: {'customerCode': customerCode},
    );
    if (data is! Map) {
      throw const FormatException('客户详情响应格式不正确');
    }
    return CustomerDetail.fromJson(Map<String, dynamic>.from(data));
  }
}
