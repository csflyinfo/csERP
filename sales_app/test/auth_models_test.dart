import 'package:flutter_test/flutter_test.dart';
import 'package:sales_app/models/auth_models.dart';

/// 登录结果/用户/会话模型解析测试：与 POST /sales/app/login 响应契约对齐。
void main() {
  Map<String, dynamic> warehouse(
    String id,
    String code,
    String name, {
    bool? isPrimary,
  }) => {
    'warehouseId': id,
    'warehouseCode': code,
    'warehouseName': name,
    if (isPrimary != null) 'isPrimary': isPrimary,
  };

  Map<String, dynamic> fullUser() => {
    'userId': 'u1',
    'username': 'yg1024',
    'displayName': '张建国',
    'employeeId': 'emp7',
    'employeeCode': 'YG1024',
    'roles': [
      {'roleCode': 'SALESMAN', 'roleName': '业务员'},
      {'roleCode': 'ALL', 'roleName': '通用'},
    ],
    'roleCodes': ['SALESMAN', 'ALL'],
    'primaryRoleCode': 'SALESMAN',
    'warehouseId': 'wh1',
    'warehouseCode': 'WH001',
    'warehouseName': '华东中心仓',
    'regionName': '城东片区',
    'mustChangePwd': false,
  };

  group('LoginOutcome.fromResponse', () {
    test('多仓首步：needWarehouse + 仓库列表，不签发', () {
      final out = LoginOutcome.fromResponse({
        'needWarehouse': true,
        'warehouses': [
          warehouse('wh1', 'WH001', '华东中心仓', isPrimary: true),
          warehouse('wh2', 'WH007', '城东前置仓', isPrimary: false),
        ],
      });
      expect(out.needWarehouse, isTrue);
      expect(out.isDone, isFalse);
      expect(out.user, isNull);
      expect(out.token, isNull);
      expect(out.warehouses, hasLength(2));
      expect(out.warehouses.first.warehouseName, '华东中心仓');
      expect(out.warehouses.first.isPrimary, isTrue);
      expect(out.warehouses[1].isPrimary, isFalse);
    });

    test('签发成功：token + user + 仓库列表', () {
      final out = LoginOutcome.fromResponse({
        'token': 't.oken.sig',
        'user': fullUser(),
        'warehouses': [warehouse('wh1', 'WH001', '华东中心仓', isPrimary: true)],
      });
      expect(out.isDone, isTrue);
      expect(out.token, 't.oken.sig');
      final u = out.user!;
      expect(u.displayName, '张建国');
      expect(u.employeeCode, 'YG1024');
      expect(u.roleName, '业务员'); // 取 roles 首项 roleName
      expect(u.primaryRoleCode, 'SALESMAN');
      expect(u.warehouseName, '华东中心仓');
      expect(u.regionName, '城东片区');
      expect(u.mustChangePwd, isFalse);
      expect(out.warehouses.single.isPrimary, isTrue);
    });

    test('缺 token 且非 needWarehouse → FormatException', () {
      expect(
        () => LoginOutcome.fromResponse({'user': fullUser()}),
        throwsFormatException,
      );
    });

    test('warehouses 缺省容错为空列表', () {
      final out = LoginOutcome.fromResponse({'needWarehouse': true});
      expect(out.warehouses, isEmpty);
    });
  });

  group('SalesUser', () {
    test('employeeCode 缺省时回退 employeeId；regionName 缺省为 null', () {
      final u = SalesUser.fromJson({
        ...fullUser(),
        'employeeCode': null,
        'regionName': null,
      });
      expect(u.employeeCode, 'emp7');
      expect(u.regionName, isNull);
    });

    test('roleName 兜底：roles 空时读顶层 roleName', () {
      final u = SalesUser.fromJson({
        ...fullUser(),
        'roles': null,
        'roleName': '销售主管',
      });
      expect(u.roleName, '销售主管');
    });

    test('profileLine 拼接姓名/工号/片区', () {
      final u = SalesUser.fromJson(fullUser());
      expect(u.profileLine, '张建国 · YG1024 · 城东片区');
    });

    test('toJson/fromJson 往返一致', () {
      final u = SalesUser.fromJson(fullUser());
      final round = SalesUser.fromJson(u.toJson());
      expect(round.userId, u.userId);
      expect(round.employeeCode, u.employeeCode);
      expect(round.roleCodes, u.roleCodes);
      expect(round.regionName, u.regionName);
      expect(round.mustChangePwd, u.mustChangePwd);
    });
  });

  group('SalesSession', () {
    test('encode/tryDecode 往返', () {
      final session = SalesSession(
        user: SalesUser.fromJson(fullUser()),
        warehouses: [
          const WarehouseOption(
            warehouseId: 'wh1',
            warehouseCode: 'WH001',
            warehouseName: '华东中心仓',
            isPrimary: true,
          ),
          const WarehouseOption(
            warehouseId: 'wh2',
            warehouseCode: 'WH007',
            warehouseName: '城东前置仓',
          ),
        ],
        superAdmin: false,
      );
      final decoded = SalesSession.tryDecode(session.encode());
      expect(decoded, isNotNull);
      expect(decoded!.user.displayName, '张建国');
      expect(decoded.warehouses, hasLength(2));
      expect(decoded.warehouses.first.warehouseCode, 'WH001');
      expect(decoded.warehouses.first.isPrimary, isTrue);
      expect(decoded.warehouses[1].isPrimary, isNull);
      expect(decoded.superAdmin, isFalse);
    });

    test('非法 JSON → tryDecode 返回 null 不抛异常', () {
      expect(SalesSession.tryDecode('not-json'), isNull);
      expect(SalesSession.tryDecode('{"user": 1}'), isNull);
      expect(SalesSession.tryDecode(''), isNull);
    });
  });
}
