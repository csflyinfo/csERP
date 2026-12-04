import 'package:flutter/material.dart';
import '../../theme/sales_theme.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_nav_bar.dart';
import '../../widgets/app_section_title.dart';

/// 帮助与反馈（原型 29 帮助入口）。
///
/// 真实说明页：只描述本阶段真实具备的能力（登录身份、开单→发货→签收、
/// 收款登记、交账、退货申请、业绩口径、站内消息），不声明不存在的功能；
/// 反馈通道为真实可用路径（联系管理员 / 后台工单），不伪造在线客服。
class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SalesColors.bg,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
          children: [
            const AppNavBar(title: '帮助与反馈'),
            const AppSectionTitle('登录与账号'),
            _section(
              '使用公司分配的工号登录业务员端；登录密码与 ERP 后台账号一致。'
              '忘记密码请联系公司管理员重置，管理员可在后台「系统管理-用户」中处理。',
            ),
            const AppSectionTitle('开单与发货'),
            _section(
              '客户下单：在「客户」页选择客户开单，商品从公司目录选择，'
              '提交后由公司审核；审核通过的发货单进入「我的单据-待发货」。\n'
              '签收：司机送货后，在「我的单据-待签收」中核对数量并签收；'
              '拒收的货物不记销售、不重复扣减。',
            ),
            const AppSectionTitle('收款与交账'),
            _section(
              '收款：使用「我的收款账户」中公司配置的二维码或账号向客户收款，'
              '收到款项后在「收款登记」中提交，按提示上传凭证。\n'
              '交账：核对当日收款后提交交账，交账记录可在「交账记录」中查询。',
            ),
            const AppSectionTitle('退货申请'),
            _section(
              '客户退货在「退货」中申请，注明退货原因；审批通过后按仓库流程收货上架。'
              '退货进度可在「退货记录」中查看。',
            ),
            const AppSectionTitle('业绩口径'),
            _section(
              '「我的业绩」中订单额按订单业务日期归属；签收销售额按签收日期、'
              '拒收不计；退货金额按实际入库日期，跨期退货扣当期不回溯；'
              '回款按核销日期；应收为当前快照。金额明细以财务为准。',
            ),
            const AppSectionTitle('消息与推送'),
            _section(
              '站内消息（订单审核结果、签收/退货结果、交账驳回等）在「消息中心」'
              '实时查看，支持全部已读。手机通知推送需公司开通个推服务后由设备注册启用。',
            ),
            const AppSectionTitle('问题反馈'),
            _section(
              '使用中遇到问题，请先确认网络与服务地址正确；仍无法解决请联系公司'
              '管理员，管理员可通过后台查看操作日志定位问题。',
            ),
            const SizedBox(height: 8),
            Text(
              '本帮助内容随版本更新，具体以实际功能为准。',
              textAlign: TextAlign.center,
              style: SalesText.t4,
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(String text) {
    return AppCard(
      margin: const EdgeInsets.only(top: 12),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 13.5,
          height: 1.75,
          color: SalesColors.ink,
        ),
      ),
    );
  }
}
