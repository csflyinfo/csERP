import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/config/app_config.dart';
import 'package:sales_app/services/api_service.dart';
import 'package:sales_app/utils/server_url.dart';

void main() {
  test('相对图片地址补回当前 API context-path 且不重复添加', () {
    final api = Uri.parse(AppConfig.apiBase);
    final origin = Uri(scheme: api.scheme, host: api.host, port: api.port);
    final contextPath = api.path.endsWith('/')
        ? api.path.substring(0, api.path.length - 1)
        : api.path;

    expect(
      resolveServerUrl('/uploads/SALES_APP/S001/CUSTOMER/store.jpg'),
      origin
          .resolve('$contextPath/uploads/SALES_APP/S001/CUSTOMER/store.jpg')
          .toString(),
    );
    expect(
      resolveServerUrl('uploads/store.jpg'),
      origin.resolve('$contextPath/uploads/store.jpg').toString(),
    );
    expect(
      resolveServerUrl('$contextPath/uploads/store.jpg'),
      origin.resolve('$contextPath/uploads/store.jpg').toString(),
    );
  });

  test('完整对象存储地址原样保留，空地址不构造请求', () {
    const absolute = 'https://objects.example.cn/sales/store.jpg';
    expect(resolveServerUrl(absolute), absolute);
    expect(resolveServerUrl('  '), isEmpty);
  });

  test('图片令牌只发送到当前 API 同源地址', () {
    ApiService.instance.setToken('server-image-test-token');
    addTearDown(ApiService.instance.clearToken);

    expect(serverImageHeaders('/uploads/store.jpg'), {
      'Authorization': 'Bearer server-image-test-token',
    });
    expect(
      serverImageHeaders('https://objects.example.cn/sales/store.jpg'),
      isEmpty,
    );
  });
}
