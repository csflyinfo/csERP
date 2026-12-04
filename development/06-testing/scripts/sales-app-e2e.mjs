/**
 * 管理通 APP 真实跨端核心链路验收（全新隔离 H2 + 专用夹具）。
 *
 * 运行前：
 *   1. 在非 8080 端口启动后端，SPRING_DATASOURCE_URL 显式指向新的绝对路径 H2 文件；
 *      若运行中通过 RunScript 写入夹具，隔离 JDBC URL 与 RunScript 均须带 AUTO_SERVER=TRUE；
 *      否则先停止该隔离后端再执行夹具，不能用嵌入式第二个进程强开同一文件；
 *   2. 全量 Flyway 完成后，仅在同一个隔离库执行 sales-app-e2e-fixtures.sql；
 *   3. SALES_APP_E2E_BASE_URL=http://127.0.0.1:18080/api \
 *      SALES_APP_E2E_ISOLATED=YES node development/06-testing/scripts/sales-app-e2e.mjs
 *
 * 安全边界：拒绝默认 8080；不复用旧 core smoke；不删除任何业务单据；每次使用新空库。
 */
const BASE = process.env.SALES_APP_E2E_BASE_URL || '';
const url = new URL(BASE);
const port = url.port || (url.protocol === 'https:' ? '443' : '80');
if (process.env.SALES_APP_E2E_ISOLATED !== 'YES' || port === '8080') {
  throw new Error('仅允许显式确认的非 8080 隔离 H2 环境；已拒绝执行');
}
const ADMIN = { username: 'admin', password: process.env.SALES_APP_E2E_PASSWORD || 'admin123' };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const today = new Date(Date.now() - new Date().getTimezoneOffset() * 60000).toISOString().slice(0, 10);
const tomorrow = new Date(`${today}T00:00:00`);
tomorrow.setDate(tomorrow.getDate() + 1);
const deliveryDate = new Date(tomorrow.getTime() - tomorrow.getTimezoneOffset() * 60000)
  .toISOString().slice(0, 10);
let passed = 0;
let failed = 0;

function ok(condition, label, detail = '') {
  if (condition) {
    passed++;
    console.log(`  ✓ ${label}`);
  } else {
    failed++;
    console.error(`  ✗ ${label}${detail ? `：${detail}` : ''}`);
  }
}
function equal(actual, expected, label) {
  ok(Object.is(actual, expected), label, `期望 ${expected}，实际 ${actual}`);
}
function moneyEqual(actual, expected, label) {
  ok(Math.abs(Number(actual) - expected) < 0.0001, label, `期望 ${expected}，实际 ${actual}`);
}
async function request(path, { method = 'POST', body = {}, token, raw = false } = {}) {
  const response = await fetch(BASE + path, {
    method,
    headers: {
      ...(method === 'GET' ? {} : { 'Content-Type': 'application/json;charset=utf-8' }),
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    ...(method === 'GET' ? {} : { body: JSON.stringify(body) }),
  });
  const text = await response.text();
  let json;
  try { json = JSON.parse(text); } catch { throw new Error(`${path} 非 JSON：${text.slice(0, 300)}`); }
  if (raw) return json;
  if (!response.ok || json.code !== '0') {
    throw new Error(`${path} -> HTTP ${response.status} ${JSON.stringify(json).slice(0, 500)}`);
  }
  return json.data;
}
const post = (path, body, token) => request(path, { body, token });
const get = (path, token) => request(path, { method: 'GET', token });
async function expectFail(path, body, token, text, label) {
  const result = await request(path, { body, token, raw: true });
  const serialized = JSON.stringify(result);
  ok(result.code !== '0' && (!text || serialized.includes(text)), label, serialized.slice(0, 300));
  return result;
}
function pageBody(filters = {}) { return { pageNo: 1, pageSize: 50, filters }; }
function orderBody(requestId, qty) {
  return {
    clientRequestId: requestId,
    customerCode: 'E2EC001',
    deliveryType: 'SELF_PICKUP',
    expectedDeliveryDate: deliveryDate,
    remark: '管理通隔离跨端验收',
    details: [{ goodsCode: 'E2EG001', unitLevel: 2, qty }],
  };
}
const location = () => ({
  longitude: 121.4741,
  latitude: 31.2305,
  accuracy: 12,
  referenceTime: new Date().toISOString(),
});

console.log('0) 两步选仓、端身份与越仓隔离');
const warehouseStep = await post('/sales/app/login', ADMIN);
equal(warehouseStep.needWarehouse, true, '多仓登录先返仓库而不签发令牌');
equal(warehouseStep.token, undefined, '未选仓响应不含 token');
equal(warehouseStep.warehouses.length, 2, '返两个真实绑定仓');
await expectFail('/sales/app/login', { ...ADMIN, warehouseId: 'NOT_BOUND' }, null,
  '所选仓库不可用', '越权选仓被拒绝');
const wrongWarehouseLogin = await post('/sales/app/login', { ...ADMIN, warehouseId: 'E2E_WH_2' });
const wrongWarehouseToken = wrongWarehouseLogin.token;
const login = await post('/sales/app/login', { ...ADMIN, warehouseId: 'E2E_WH_1' });
const appToken = login.token;
equal(login.user.employeeCode, 'E2ES001', '人员编号来自服务端人员档案');
equal(login.user.warehouseId, 'E2E_WH_1', 'JWT 当前仓为联调一号仓');
ok(!!appToken && wrongWarehouseToken !== appToken, '不同仓分别签发真实令牌');
const pcLogin = await post('/auth/login', ADMIN);
const pcToken = pcLogin.token;
ok(!!pcToken, 'PC 管理员登录成功，用于同单跨端核对');

console.log('1) 客户、商品、权威价格与库存');
const customers = await post('/sales/app/customer/page', pageBody({ keyword: 'E2EC001' }), appToken);
equal(customers.records.length, 1, 'APP 客户列表返回归属客户');
const customer = await post('/sales/app/customer/detail', { customerCode: 'E2EC001' }, appToken);
equal(customer.customerCode, 'E2EC001', '客户详情编码一致');
const goodsPage = await post('/sales/app/goods/page',
  pageBody({ customerCode: 'E2EC001', keyword: 'E2EG001' }), appToken);
equal(goodsPage.records.length, 1, '选品返回专用商品');
moneyEqual(goodsPage.records[0].baseAvailableQty, 1000, '初始可用库存=1000 基本单位');
const box = goodsPage.records[0].units.find((unit) => unit.unitLevel === 2);
moneyEqual(box.price, 34, '箱价由客户价格组服务端计算为 34');
const initialGoods = goodsPage.records[0];
equal(initialGoods.hasSold, false, '尚无已审核订单时商品不显示已售标识');
equal(initialGoods.hasReturned, false, '尚无有效退货申请时商品不显示退货标识');
equal(initialGoods.lastOrderedAt, null, '尚无已审核订单时最近订单时间为 null');
const goodsFilters = await post('/sales/app/goods/filters', { customerCode: 'E2EC001' }, appToken);
const categoryRoot = (goodsFilters.categoryTree || []).find((node) => node.categoryName === '联调饮料');
ok(!!categoryRoot, '父分类没有直接商品时仍作为真实结构节点返回');
ok((categoryRoot?.children || []).some((node) => node.categoryName === '联调包装水'),
  '分类树包含有商品的子分类');
ok((goodsFilters.brands || []).includes('联调品牌'), '筛选项品牌来自真实商品档案');
const parentGoods = await post('/sales/app/goods/page', pageBody({
  customerCode: 'E2EC001', categoryNames: ['联调饮料', '联调包装水'],
}), appToken);
equal(parentGoods.total, 1, '父分类及后代数组筛选命中子分类商品');
const inStockGoods = await post('/sales/app/goods/page',
  pageBody({ customerCode: 'E2EC001', inStock: true }), appToken);
equal(inStockGoods.total, 1, '销售有库存筛选在服务端 COUNT 前执行');
const noStockGoods = await post('/sales/app/goods/page',
  pageBody({ customerCode: 'E2EC001', inStock: false }), appToken);
equal(noStockGoods.total, 0, '销售无库存筛选采用服务端过滤后总数');
const barcodeGoods = await post('/sales/app/goods/page',
  pageBody({ customerCode: 'E2EC001', keyword: 'E2EB024' }), appToken);
equal(barcodeGoods.records.length, 1, '销售选品可按单位条码查询');
const returnFilters = await post('/sales/app/return/goods/filters', { customerCode: 'E2EC001' }, appToken);
ok((returnFilters.categoryTree || []).some((node) => node.categoryName === '联调饮料'
  && (node.children || []).some((child) => child.categoryName === '联调包装水')),
  '按品退货筛选项返回同一真实分类树');
const returnGoods = await post('/sales/app/return/goods/page', pageBody({
  customerCode: 'E2EC001', keyword: 'E2EB024', categoryNames: ['联调饮料', '联调包装水'],
  brandNames: ['联调品牌'], inStock: true,
}), appToken);
equal(returnGoods.total, 1, '退货支持单位条码、父分类、多品牌及有货组合筛选');
const returnNoStock = await post('/sales/app/return/goods/page',
  pageBody({ customerCode: 'E2EC001', inStock: false }), appToken);
equal(returnNoStock.total, 0, '退货无库存筛选同样在 COUNT 前执行');

console.log('2) APP 开单、幂等、改单、撤单与 PC 同单核对');
const createRequest = orderBody('E2E-ORDER-CREATE-1', 2);
Object.assign(createRequest, {
  salesman: '伪造业务员', salesmanCode: 'FAKE', warehouseId: 'E2E_WH_2', customerName: '伪造客户',
});
createRequest.details[0].price = 0.01;
const created = await post('/sales/app/order/create', createRequest, appToken);
ok(!!created.orderId && !!created.orderNo, `APP 创建订单 ${created.orderNo}`);
moneyEqual(created.amount, 68, '伪造价格无效，订单金额=68');
equal(created.warehouse, '联调一号仓', '伪造仓库无效，使用 JWT 当前仓');
const replay = await post('/sales/app/order/create', createRequest, appToken);
equal(replay.orderId, created.orderId, '同键同请求重放原订单');
await expectFail('/sales/app/order/create', orderBody('E2E-ORDER-CREATE-1', 3), appToken,
  '请求内容不一致', '同幂等键不同载荷被拒绝');
let detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
equal(detail.salesmanCode, 'E2ES001', '订单归属编号由服务端覆盖伪造值');
ok(detail.allowedActions.some((action) => action.code === 'EDIT' && action.enabled),
  'PENDING 订单允许编辑');
await expectFail('/sales/app/order/detail', { orderId: created.orderId }, wrongWarehouseToken,
  '', '其他仓令牌不能读取本单');

const updateRequest = {
  ...orderBody('E2E-ORDER-UPDATE-1', 3),
  orderId: created.orderId,
  remark: 'APP 改单后数量三箱',
};
const updated = await post('/sales/app/order/update', updateRequest, appToken);
moneyEqual(updated.amount, 102, '改单重新取价后金额=102');
const updateReplay = await post('/sales/app/order/update', updateRequest, appToken);
moneyEqual(updateReplay.amount, 102, '改单同键重放不重复调整库存');
detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
moneyEqual(detail.details[0].qty, 3, 'APP 详情改单数量=3 箱');
const pcDetail = await get(`/sales/order/detail?orderId=${encodeURIComponent(created.orderId)}`, pcToken);
moneyEqual(pcDetail.amount, 102, 'PC 同单金额与 APP 改单一致=102');

const closeRequest = { clientRequestId: 'E2E-ORDER-CLOSE-1', orderId: created.orderId };
const closed = await post('/sales/app/order/close', closeRequest, appToken);
equal(closed.status, 'CLOSED', 'PENDING 订单真实关闭');
const closeReplay = await post('/sales/app/order/close', closeRequest, appToken);
equal(closeReplay.status, 'CLOSED', '撤单同键重放返回关闭状态');
await expectFail('/sales/app/order/update', {
  ...updateRequest, clientRequestId: 'E2E-ORDER-UPDATE-AFTER-CLOSE',
}, appToken, '', '新改单请求不能绕过已关闭状态机');
const afterCloseGoods = await post('/sales/app/goods/page',
  pageBody({ customerCode: 'E2EC001', keyword: 'E2EG001' }), appToken);
moneyEqual(afterCloseGoods.records[0].baseAvailableQty, 1000, '撤单释放全部库存锁');

const finalCreated = await post('/sales/app/order/create', orderBody('E2E-ORDER-FINAL-1', 2), appToken);
await post('/sales/order/audit', { orderId: finalCreated.orderId }, pcToken);
detail = await post('/sales/app/order/detail', { orderId: finalCreated.orderId }, appToken);
equal(detail.status, 'APPROVED', 'PC 审核状态回读 APP 为 APPROVED');
ok(!detail.allowedActions.some((action) => action.code === 'EDIT' && action.enabled),
  '已审核订单不再允许 APP 编辑');
const historyGoods = await post('/sales/app/goods/page',
  pageBody({ customerCode: 'E2EC001', keyword: 'E2EG001' }), appToken);
equal(historyGoods.records[0].hasSold, true, '当前客户当前仓本人已审核订单产生已售标识');
ok(!!historyGoods.records[0].lastOrderedAt, '最近订单时间来自真实已审核订单');
equal(historyGoods.records[0].hasReturned, false, '只有已审核订单不会误产生退货标识');

console.log('3) PC 出库/签收生成应收，APP 收款、现金交账与非现金到账');
const outbound = await post('/sales/outbound/create', {
  sourceOrder: finalCreated.orderNo,
  details: [{
    goodsCode: 'E2EG001', goodsName: '联调饮用水', unitName: '箱', qty: 2, price: 34,
    batchNo: 'E2EBATCH001',
  }],
}, pcToken);
const outboundAudit = await post('/sales/outbound/audit', { bizId: outbound.outboundId }, pcToken);
equal(outboundAudit.status, 'APPROVED', 'PC 出库审核真实完成');
ok(!!outboundAudit.receiptNo, `出库生成发货单 ${outboundAudit.receiptNo}`);
const signed = await post('/sales/receipt/sign', { receiptId: outboundAudit.receiptNo }, pcToken);
equal(signed.signStatus, '已签收', 'PC 全量签收完成');
moneyEqual(signed.signAmount, 68, '签收含税金额=68');
ok(!!signed.arNo, `签收自动生成应收 ${signed.arNo}`);

const arPage = await post('/sales/app/ar/page', pageBody({ customerCode: 'E2EC001' }), appToken);
const ar = arPage.records.find((row) => row.arNo === signed.arNo);
ok(!!ar, 'APP 应收列表返回 PC 签收生成的同一应收');
moneyEqual(ar.unreceivedAmount, 68, '应收未收金额=68');
const accounts = await post('/sales/app/receipt/accounts', {}, appToken);
const cash = accounts.find((account) => account.paymentMethod === 'CASH');
const wechat = accounts.find((account) => account.paymentMethod === 'WECHAT');
ok(!!cash && !!wechat, '后台配置的现金/微信账户均对当前业务员可用');

const cashReceiptRequest = {
  clientRequestId: 'E2E-RECEIPT-CASH-1', customerCode: 'E2EC001', fundAccountId: cash.fundAccountId,
  amount: 20, allocations: [{ arNo: signed.arNo, amount: 20 }], remark: '隔离现金收款',
};
const cashReceipt = await post('/sales/app/receipt/create', cashReceiptRequest, appToken);
equal(cashReceipt.status, 'PENDING_HANDOVER', '现金登记后等待交账而非直接核销');
const cashReplay = await post('/sales/app/receipt/create', cashReceiptRequest, appToken);
equal(cashReplay.receiptNo, cashReceipt.receiptNo, '现金收款幂等重放同一收款单');
await expectFail('/finance/receipt/audit', { receiptId: cashReceipt.receiptId }, pcToken,
  '', '未交账现金不能走后台手工审核旁路');
const candidates = await post('/sales/app/handover/candidates', {}, appToken);
moneyEqual(candidates.expectedAmount, 20, '待交账应交金额=20');
const handover = await post('/sales/app/handover/create', {
  clientRequestId: 'E2E-HANDOVER-1', receiptIds: [cashReceipt.receiptId], actualAmount: 20,
  remark: '隔离交账无差异',
}, appToken);
equal(handover.status, 'PENDING_CONFIRM', '现金交账提交后等待财务确认');
await post('/finance/sales-handover/confirm', { handoverNo: handover.handoverNo }, pcToken);
const handoverConfirmed = await post('/sales/app/handover/detail',
  { handoverNo: handover.handoverNo }, appToken);
equal(handoverConfirmed.status, 'APPROVED', 'PC 财务确认后 APP 回读交账已确认');
const cashAfter = await post('/sales/app/receipt/detail', { receiptNo: cashReceipt.receiptNo }, appToken);
equal(cashAfter.status, 'RECONCILED', '现金收款自动审核并定向核销');
const arAfterCash = await post('/sales/app/ar/page', pageBody({ customerCode: 'E2EC001' }), appToken);
moneyEqual(arAfterCash.records.find((row) => row.arNo === signed.arNo).unreceivedAmount, 48,
  '现金严格核销 20 后应收余 48');

const wechatReceipt = await post('/sales/app/receipt/create', {
  clientRequestId: 'E2E-RECEIPT-WECHAT-1', customerCode: 'E2EC001', fundAccountId: wechat.fundAccountId,
  amount: 10, allocations: [{ arNo: signed.arNo, amount: 10 }], remark: '隔离微信收款',
}, appToken);
equal(wechatReceipt.status, 'PENDING_CONFIRM', '非现金登记后等待到账确认');
await post('/finance/sales-handover/receipt/confirm', { receiptNo: wechatReceipt.receiptNo }, pcToken);
const wechatAfter = await post('/sales/app/receipt/detail', { receiptNo: wechatReceipt.receiptNo }, appToken);
equal(wechatAfter.status, 'RECONCILED', '非现金财务确认后完成定向核销');
const arAfterWechat = await post('/sales/app/ar/page', pageBody({ customerCode: 'E2EC001' }), appToken);
moneyEqual(arAfterWechat.records.find((row) => row.arNo === signed.arNo).unreceivedAmount, 38,
  '两笔收款累计核销 30，应收余 38');

console.log('4) 真实消息、轻量拜访与业绩聚合');
await sleep(250);
const messages = await post('/sales/app/message/page', pageBody(), appToken);
const messageRecords = messages.records || [];
ok(messageRecords.some((message) => message.linkId === handover.handoverNo),
  '交账确认产生真实 HANDOVER 站内消息');
ok(messageRecords.some((message) => message.linkId === wechatReceipt.receiptNo),
  '非现金到账确认产生真实 RECEIPT 站内消息');
const unread = await post('/sales/app/message/unread-count', {}, appToken);
ok(Number(unread.unreadCount) >= 2, '未读数来自真实消息表');
await post('/sales/app/message/read-all', {}, appToken);
const unreadAfter = await post('/sales/app/message/unread-count', {}, appToken);
equal(Number(unreadAfter.unreadCount), 0, '全部已读只作用当前业务员');

await post('/sales/app/visit-plan/quick-add', { customerCode: 'E2EC001' }, appToken);
const checkinRequest = {
  clientRequestId: 'E2E-VISIT-CHECKIN-1', customerCode: 'E2EC001', location: location(),
};
const checkedIn = await post('/sales/app/visit/checkin', checkinRequest, appToken);
equal(checkedIn.status, 'VISITING', '单次定位签到生成拜访中记录');
const checkinReplay = await post('/sales/app/visit/checkin', checkinRequest, appToken);
equal(checkinReplay.recordId, checkedIn.recordId, '签到幂等重放同一记录');
const checkedOut = await post('/sales/app/visit/checkout', {
  clientRequestId: 'E2E-VISIT-CHECKOUT-1', recordId: checkedIn.recordId,
  results: ['ORDER', 'COMMUNICATION'], refs: { orderNo: finalCreated.orderNo },
  communication: '已完成联调订单并沟通后续补货', photos: [], location: location(),
}, appToken);
equal(checkedOut.status, 'COMPLETED', '离店定位与结果提交后完成有效拜访');
equal(checkedOut.validVisit, true, '签到+离店+业务结果计为有效拜访');
const visits = await post('/sales/app/visit/records', { period: 'THIS_WEEK' }, appToken);
ok((visits.records || []).some((record) => record.recordId === checkedIn.recordId && record.validVisit),
  '拜访记录回读同一 recordId');

const performance = await post('/sales/app/performance/summary', { period: 'MONTH' }, appToken);
ok(performance != null, '业绩聚合接口返回真实结果');
moneyEqual(performance.orderAmount, 68, '本月订单业绩仅含最终已审核订单，不含已撤订单');
moneyEqual(performance.signedSales, 68, '本月销售按真实签收金额=68');
moneyEqual(performance.returnAmount, 0, '尚未实际退货入库时退货业绩=0');
moneyEqual(performance.netSales, 68, '净销售=签收销售−实际入库退货=68');
moneyEqual(performance.receiptAmount, 30, '回款业绩只含财务已确认两笔收款=30');
moneyEqual(performance.arBalance, 38, '应收余额与两笔定向核销后一致=38');
console.log('  业绩摘要：', JSON.stringify(performance).slice(0, 600));

console.log('5) 按品撤回、按单退货实际入库与净销售扣减');
const byGoods = await post('/sales/app/return/create', {
  clientRequestId: 'E2E-RETURN-GOODS-1', returnMode: 'BY_GOODS', customerCode: 'E2EC001',
  returnReason: '联调按品退货后撤回',
  items: [{
    goodsCode: 'E2EG001', unitLevel: 1, qty: 1, price: '33.00',
    priceAdjustReason: '联调按品改价', lineReason: '联调行原因',
  }],
}, appToken);
equal(byGoods.status, 'PENDING', '按品退货只创建待确认申请');
equal(byGoods.items[0].priceAdjustReason, '联调按品改价', '按品退货详情返回服务端已保存的改价原因');
const activeReturnGoods = await post('/sales/app/return/goods/page',
  pageBody({ customerCode: 'E2EC001', keyword: 'E2EG001' }), appToken);
equal(activeReturnGoods.records[0].hasReturned, true, '本人当前客户当前仓有效退货申请产生退货标识');
const cancelledGoodsReturn = await post('/sales/app/return/cancel', { applyNo: byGoods.applyNo }, appToken);
equal(cancelledGoodsReturn.status, 'CANCELLED', '待确认按品退货可撤回');
const cancelledReturnGoods = await post('/sales/app/return/goods/page',
  pageBody({ customerCode: 'E2EC001', keyword: 'E2EG001' }), appToken);
equal(cancelledReturnGoods.records[0].hasReturned, false, '撤回退货后商品退货标识同步消失');

const returnable = await post('/sales/app/return/outbound/detail',
  { outboundNo: outbound.outboundNo }, appToken);
const returnLine = returnable.items.find((line) => line.goodsCode === 'E2EG001');
moneyEqual(returnLine.returnableQty, 2, '按单退货读取真实可退数量=2 箱');
const returnRequest = {
  clientRequestId: 'E2E-RETURN-BILL-1', returnMode: 'BY_BILL', customerCode: 'E2EC001',
  sourceOutboundNo: outbound.outboundNo, returnReason: '联调质量原因',
  items: [{
    goodsCode: 'E2EG001', unitLevel: returnLine.unitLevel, qty: 1,
    sourceDetailId: returnLine.sourceDetailId, price: 0.01,
  }],
};
const returnCreated = await post('/sales/app/return/create', returnRequest, appToken);
equal(returnCreated.status, 'PENDING', '按单退货申请初始为待确认');
moneyEqual(returnCreated.amount, 34, '伪造退货单价无效，服务端按原出库价计算=34');
const returnReplay = await post('/sales/app/return/create', returnRequest, appToken);
equal(returnReplay.applyNo, returnCreated.applyNo, '退货申请幂等重放同一单号');
const beforeInboundPerformance = await post('/sales/app/performance/summary', { period: 'MONTH' }, appToken);
moneyEqual(beforeInboundPerformance.returnAmount, 0, '退货申请尚未实际入库，不扣减业绩');
await expectFail('/sales/return-order/audit', { bizId: returnCreated.applyNo }, pcToken,
  '仅已确认', '待确认退货不能提前财务审核');

await post('/sales/return-order/confirm', { bizId: returnCreated.applyNo }, pcToken);
await expectFail('/sales/return-order/audit', { bizId: returnCreated.applyNo }, pcToken,
  '尚未入库', '已确认但未实际入库的退货不能提前财务审核');
const pushedReturn = await post('/sales/return-order/push-warehouse', { bizId: returnCreated.applyNo }, pcToken);
ok(!!pushedReturn.inboundNo, `推送仓库生成真实退货入库单 ${pushedReturn.inboundNo}`);
const inboundAudited = await post('/sales/return-inbound/audit', { bizId: pushedReturn.inboundNo }, pcToken);
equal(inboundAudited.status, 'APPROVED', '仓库审核退货入库单，形成实际入库');
const afterInboundPerformance = await post('/sales/app/performance/summary', { period: 'MONTH' }, appToken);
moneyEqual(afterInboundPerformance.returnAmount, 34, '实际退货入库后本月退货业绩=34');
moneyEqual(afterInboundPerformance.netSales, 34, '净销售按入库日扣减为 68−34=34');
const returnAudited = await post('/sales/return-order/audit', { bizId: returnCreated.applyNo }, pcToken);
equal(returnAudited.status, 'APPROVED', '实际入库后退货单财务审核完成');
const returnFinal = await post('/sales/app/return/detail', { applyNo: returnCreated.applyNo }, appToken);
equal(returnFinal.status, 'APPROVED', 'APP 回读同一退货单已审核');
moneyEqual(returnFinal.inboundAmount, 34, 'APP 回读实际入库金额=34');
const returnProgress = await post('/sales/app/return/page',
  pageBody({ status: 'APPROVED', returnMode: 'BY_BILL' }), appToken);
ok(returnProgress.records.some((row) => row.applyNo === returnCreated.applyNo),
  '退货进度复用真实 page 接口并可按状态和方式筛选');
ok(Number(returnProgress.summary.statusCounts.APPROVED) >= 1,
  '退货进度状态计数使用 PageResult.summary.statusCounts');
ok(returnFinal.timeline.some((stage) => stage.code === 'INBOUND'),
  '退货时间线包含真实实际入库节点');
ok(returnFinal.timeline.every((stage) => stage.title && stage.subtitle),
  '退货时间线向 APP 提供可展示的标题和说明');
ok(returnFinal.timeline.at(-1).state === 'current'
  && returnFinal.timeline.slice(0, -1).every((stage) => stage.state === 'done'),
'退货时间线提供当前节点与已完成节点状态');
const finalPerformance = await post('/sales/app/performance/summary', { period: 'MONTH' }, appToken);
moneyEqual(finalPerformance.arBalance, 4, '退货负向应收入账后客户应收余额=4');

console.log(`\n结果：${passed} 通过，${failed} 失败；订单 ${finalCreated.orderNo}，应收 ${signed.arNo}，退货 ${returnCreated.applyNo}`);
if (failed > 0) process.exitCode = 1;
