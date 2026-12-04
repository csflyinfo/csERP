import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/services/api_service.dart';

void main() {
  group('ApiService.friendlyError', () {
    test('连接中断只展示简洁中文，不泄露 Dio 技术详情', () {
      final error = DioException(
        requestOptions: RequestOptions(path: '/sales/app/order/page'),
        type: DioExceptionType.connectionError,
        message:
            'The connection errored: Connection closed before full header was received '
            'This indicates an error which most likely cannot be solved by the library.',
      );

      expect(ApiService.friendlyError(error), '无法连接服务器，请检查网络后重试');
      expect(ApiService.friendlyError(error), isNot(contains('Dio')));
      expect(ApiService.friendlyError(error), isNot(contains('library')));
    });

    test('连接超时继续保留网络与服务器地址提示', () {
      final error = DioException(
        requestOptions: RequestOptions(path: '/sales/app/order/page'),
        type: DioExceptionType.connectionTimeout,
      );

      expect(ApiService.friendlyError(error), '连接超时，请确认网络与服务器地址');
    });
  });
}
