/**
 * 屏 15 应收分页隔离夹具。
 * 仅通过真实 APP/PC API 创建并履约 20 笔 0.1 瓶自提订单，形成真实应收；
 * 不删除、不直插或直改业务表。固定 APP 幂等键，可按履约状态续跑。
 */
const BASE = process.env.SALES_APP_E2E_BASE_URL || '';
const url = new URL(BASE);
if (process.env.SALES_APP_E2E_ISOLATED !== 'YES' || url.port === '8080' || url.port === '') {
  throw new Error('仅允许显式确认的非 8080 隔离环境');
}
if (url.hostname !== '127.0.0.1' && url.hostname !== 'localhost') {
  throw new Error('应收分页夹具只允许本机隔离后端');
}

async function request(path, { method = 'POST', body = {}, token } = {}) {
  const response = await fetch(BASE + path, {
    method,
    headers: {
      ...(method === 'GET' ? {} : { 'Content-Type': 'application/json;charset=utf-8' }),
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    ...(method === 'GET' ? {} : { body: JSON.stringify(body) }),
  });
  const json = await response.json();
  if (!response.ok || json.code !== '0') {
    throw new Error(`${path} -> HTTP ${response.status} ${JSON.stringify(json)}`);
  }
  return json.data;
}
const post = (path, body, token) => request(path, { body, token });
const get = (path, token) => request(path, { method: 'GET', token });

function equal(actual, expected, label) {
  if (!Object.is(actual, expected)) {
    throw new Error(`${label}：期望 ${expected}，实际 ${actual}`);
  }
}
function moneyEqual(actual, expected, label) {
  if (Math.abs(Number(actual) - expected) >= 0.0001) {
    throw new Error(`${label}：期望 ${expected}，实际 ${actual}`);
  }
}

const credentials = {
  username: 'admin',
  password: process.env.SALES_APP_E2E_PASSWORD || 'admin123',
};
const appLogin = await post('/sales/app/login', {
  ...credentials,
  warehouseId: 'E2E_WH_1',
});
if (!appLogin.token || appLogin.user?.employeeCode !== 'E2ES001') {
  throw new Error('隔离业务员登录身份不符合预期');
}
const pcLogin = await post('/auth/login', credentials);
if (!pcLogin.token) throw new Error('隔离 PC 登录失败');
const appToken = appLogin.token;
const pcToken = pcLogin.token;
const qty = 0.1;

async function fulfill(index) {
  const suffix = String(index).padStart(2, '0');
  const clientRequestId = `E2E-AR-PAGE-${suffix}`;
  const created = await post('/sales/app/order/create', {
    clientRequestId,
    customerCode: 'E2EC001',
    deliveryType: 'SELF_PICKUP',
    remark: `屏15应收分页隔离夹具 ${suffix}`,
    details: [{ goodsCode: 'E2EG001', unitLevel: 1, qty }],
  }, appToken);

  let detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
  if (detail.status === 'PENDING') {
    await post('/sales/order/audit', { orderId: created.orderId }, pcToken);
    detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
  }
  equal(detail.status, 'APPROVED', `${suffix} 订单审核状态`);

  let outbound = detail.outbounds?.[0];
  if (!outbound) {
    await post('/sales/outbound/create', {
      sourceOrder: created.orderNo,
      details: [{
        goodsCode: 'E2EG001',
        goodsName: '联调饮用水',
        unitName: '瓶',
        qty,
        price: 2,
        batchNo: 'E2EBATCH001',
      }],
    }, pcToken);
    detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
    outbound = detail.outbounds?.[0];
  }
  if (!outbound) throw new Error(`${suffix} 未生成出库单`);
  if (outbound.status === 'PENDING') {
    await post('/sales/outbound/audit', { bizId: outbound.outboundId }, pcToken);
  } else if (outbound.status !== 'APPROVED') {
    throw new Error(`${suffix} 出库状态不可签收：${outbound.status}`);
  }

  detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
  const shipment = detail.shipments?.[0];
  if (!shipment) throw new Error(`${suffix} 出库审核后未生成发货单`);
  if (!shipment.signTime) {
    const receipt = await get(`/sales/receipt/detail?receiptId=${encodeURIComponent(shipment.receiptNo)}`, pcToken);
    if (receipt.details?.length !== 1) throw new Error(`${suffix} 发货明细行数异常`);
    const line = receipt.details[0];
    moneyEqual(line.qty, qty, `${suffix} 发货数量`);
    const signResult = await post('/sales/receipt/sign', {
      receiptId: shipment.receiptNo,
      details: [{ detailId: line.detailId, signedQty: qty, rejectQty: 0 }],
    }, pcToken);
    equal(signResult.signStatus, '已签收', `${suffix} 签收状态`);
    moneyEqual(signResult.signAmount, 0.2, `${suffix} 签收金额`);
    if (!signResult.arNo) throw new Error(`${suffix} 全签收未生成应收`);
  }

  detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
  equal(detail.progressCode, 'SIGNED', `${suffix} APP 派生状态`);
  equal(detail.shipments?.[0]?.signStatus, '已签收', `${suffix} APP 发货状态`);
  moneyEqual(detail.shipments?.[0]?.signAmount, 0.2, `${suffix} APP 签收金额`);
  const arNo = detail.receivables?.[0]?.arNo;
  if (!arNo) throw new Error(`${suffix} APP 详情未回读应收`);
  const result = {
    index,
    clientRequestId,
    orderId: created.orderId,
    orderNo: created.orderNo,
    outboundNo: detail.outbounds[0].outboundNo,
    receiptNo: shipment.receiptNo,
    arNo,
    signAmount: detail.shipments[0].signAmount,
  };
  console.log(`${suffix} ${result.orderNo} ${result.receiptNo} ${arNo} sign=${result.signAmount}`);
  return result;
}

const created = [];
for (let index = 1; index <= 20; index += 1) {
  created.push(await fulfill(index));
}

async function arPage(pageNo, filters = {}) {
  return post('/sales/app/ar/page', {
    pageNo,
    pageSize: 20,
    filters: { customerCode: 'E2EC001', ...filters },
  }, appToken);
}
const first = await arPage(1);
const second = await arPage(2);
equal(first.total, 21, '应收总笔数');
equal(first.records.length, 20, '第一页笔数');
equal(second.records.length, 1, '第二页笔数');
const all = [...first.records, ...second.records];
equal(new Set(all.map((row) => row.arNo)).size, 21, '两页应收单号唯一数');
equal(all.filter((row) => !row.selectable).length, 0, '分页夹具可选行数');
moneyEqual(all.reduce((sum, row) => sum + Number(row.unreceivedAmount), 0), 6, '全部未收金额');
moneyEqual(first.records.reduce((sum, row) => sum + Number(row.unreceivedAmount), 0), 5.8, '第一页未收金额');
moneyEqual(second.records[0].unreceivedAmount, 0.2, '第二页未收金额');

const keyword = await arPage(1, { keyword: 'AR202611120001' });
equal(keyword.total, 1, '应收单号筛选总数');
equal(keyword.records[0].arNo, 'AR202611120001', '应收单号筛选结果');
const sourceKeyword = await arPage(1, { keyword: 'XSFH202611120001' });
equal(sourceKeyword.total, 1, '来源发货单筛选总数');
equal(sourceKeyword.records[0].arNo, 'AR202611120001', '来源发货单筛选结果');
const overdue = await arPage(1, { overdueOnly: true });
equal(overdue.total, 0, '当前真实无逾期应收筛选总数');
const settling = await post('/sales/app/ar/page', {
  pageNo: 1,
  pageSize: 20,
  filters: { customerCode: 'E2EC002' },
}, appToken);
equal(settling.total, 1, '客户二锁单总数');
equal(settling.records[0].settleStatus, 'SETTLING', '客户二锁状态');
equal(settling.records[0].settlingReceiptNo, 'SK202611100001', '客户二占用收款单');
equal(settling.records[0].selectable, false, '客户二锁单不可选');

console.log(JSON.stringify({
  base: BASE,
  created,
  firstPage: first.records.map((row) => ({ arNo: row.arNo, amount: row.unreceivedAmount })),
  secondPage: second.records.map((row) => ({ arNo: row.arNo, amount: row.unreceivedAmount })),
  summary: first.summary,
  keywordTotal: keyword.total,
  sourceKeywordTotal: sourceKeyword.total,
  overdueTotal: overdue.total,
  settling: settling.records[0],
}, null, 2));
