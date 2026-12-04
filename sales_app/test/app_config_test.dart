import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/config/app_config.dart';

/// 服务器地址补全规则测试（纯函数，不依赖插件）。
void main() {
  group('normalizeApiBase', () {
    test('裸 IP 补全协议与 /api', () {
      expect(
        AppConfig.normalizeApiBase('192.168.1.5'),
        'http://192.168.1.5:8080/api',
      );
    });

    test('IP:端口补全协议与 /api', () {
      expect(
        AppConfig.normalizeApiBase('192.168.1.5:9090'),
        'http://192.168.1.5:9090/api',
      );
    });

    test('http 前缀 + 路径原样保留（去尾斜杠）', () {
      expect(
        AppConfig.normalizeApiBase('http://192.168.1.5:8080/api/'),
        'http://192.168.1.5:8080/api',
      );
    });

    test('https 支持', () {
      expect(
        AppConfig.normalizeApiBase('https://erp.example.com:8443/api'),
        'https://erp.example.com:8443/api',
      );
    });

    test('空串/空白 → 空串（恢复默认）', () {
      expect(AppConfig.normalizeApiBase(''), '');
      expect(AppConfig.normalizeApiBase('   '), '');
    });
  });

  test('持久化 key 全部以 sales_app_ 前缀，不与 WMS_PDA/DRIVER 冲突', () {
    expect(AppConfig.tokenKey, startsWith('sales_app_'));
    expect(AppConfig.sessionKey, startsWith('sales_app_'));
    expect(AppConfig.apiBaseKey, startsWith('sales_app_'));
    expect(AppConfig.rememberedUsernameKey, startsWith('sales_app_'));
    expect(AppConfig.tokenKey, isNot(contains('wms')));
    expect(AppConfig.tokenKey, isNot(contains('tms')));
    expect(AppConfig.tokenKey, isNot(contains('driver')));
  });
}
