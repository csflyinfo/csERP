/**
 * 屏 20 交账记录真实分页隔离夹具。
 * 仅通过真实 APP/PC API 创建并履约 17 笔自提订单、登记现金收款并分别提交交账；
 * 不删除、不直插或直改业务表。固定三类幂等键，可按真实状态续跑。
 */
const BASE = process.env.SALES_APP_E2E_BASE_URL || '';
const url = new URL(BASE);
if (process.env.SALES_APP_E2E_ISOLATED !== 'YES' || url.port === '8080' || url.port === '') {
  throw new Error('仅允许显式确认的非 8080 隔离环境');
}
if (url.hostname !== '127.0.0.1' && url.hostname !== 'localhost') {
  throw new Error('交账分页夹具只允许本机隔离后端');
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

async function createReceiptAndHandover(index) {
  const suffix = String(index).padStart(2, '0');
  const orderRequestId = `E2E-HANDOVER-PAGE-ORDER-${suffix}`;
  const created = await post('/sales/app/order/create', {
    clientRequestId: orderRequestId,
    customerCode: 'E2EC001',
    deliveryType: 'SELF_PICKUP',
    remark: `屏20交账分页隔离夹具 ${suffix}`,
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
    const shipmentDetail = await get(
      `/sales/receipt/detail?receiptId=${encodeURIComponent(shipment.receiptNo)}`,
      pcToken,
    );
    if (shipmentDetail.details?.length !== 1) throw new Error(`${suffix} 发货明细行数异常`);
    const line = shipmentDetail.details[0];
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
  const arNo = detail.receivables?.[0]?.arNo;
  if (!arNo) throw new Error(`${suffix} APP 详情未回读应收`);

  await post('/sales/app/receipt/create', {
    clientRequestId: `E2E-HANDOVER-PAGE-RECEIPT-${suffix}`,
    customerCode: 'E2EC001',
    fundAccountId: 'FA_SYS_01',
    amount: '0.20',
    allocations: [{ arNo, amount: '0.20' }],
    proofs: [],
    remark: `屏20交账分页现金收款 ${suffix}`,
  }, appToken);
  const receiptSearch = await post('/sales/app/receipt/page', {
    pageNo: 1,
    pageSize: 20,
    filters: { keyword: arNo },
  }, appToken);
  equal(receiptSearch.total, 1, `${suffix} 应收反查收款数`);
  const receiptId = receiptSearch.records[0].receiptId;
  const receiptNo = receiptSearch.records[0].receiptNo;
  if (!receiptId || !receiptNo) throw new Error(`${suffix} 收款记录缺少真实主键或单号`);

  const handover = await post('/sales/app/handover/create', {
    clientRequestId: `E2E-HANDOVER-PAGE-CREATE-${suffix}`,
    receiptIds: [receiptId],
    actualAmount: '0.20',
    remark: `屏20交账分页隔离夹具 ${suffix}`,
  }, appToken);
  if (!handover.handoverNo) throw new Error(`${suffix} 未返回真实交账单号`);
  equal(handover.status, 'PENDING_CONFIRM', `${suffix} 交账状态`);
  moneyEqual(handover.expectedAmount, 0.2, `${suffix} 应交金额`);
  moneyEqual(handover.actualAmount, 0.2, `${suffix} 实缴金额`);
  moneyEqual(handover.differenceAmount, 0, `${suffix} 差异金额`);

  const result = {
    index,
    orderRequestId,
    orderNo: created.orderNo,
    outboundNo: detail.outbounds[0].outboundNo,
    shipmentNo: shipment.receiptNo,
    arNo,
    receiptNo,
    handoverNo: handover.handoverNo,
    status: handover.status,
    expectedAmount: handover.expectedAmount,
    actualAmount: handover.actualAmount,
    differenceAmount: handover.differenceAmount,
  };
  console.error(`${suffix} ${created.orderNo} ${arNo} ${receiptNo} ${handover.handoverNo}`);
  return result;
}

const created = [];
for (let index = 1; index <= 17; index += 1) {
  created.push(await createReceiptAndHandover(index));
}

async function handoverPage(pageNo) {
  return post('/sales/app/handover/page', {
    pageNo,
    pageSize: 20,
    filters: {},
  }, appToken);
}
const first = await handoverPage(1);
const second = await handoverPage(2);
equal(first.total, 21, '交账记录总笔数');
equal(first.records.length, 20, '交账第一页笔数');
equal(second.records.length, 1, '交账第二页笔数');
const all = [...first.records, ...second.records];
equal(new Set(all.map((row) => row.handoverNo)).size, 21, '交账两页唯一单号数');
equal(second.records[0].handoverNo, 'JZ202611010001', '交账第二页最旧单号');
for (const row of created) {
  if (!first.records.some((candidate) => candidate.handoverNo === row.handoverNo)) {
    throw new Error(`${row.handoverNo} 不在真实第一页`);
  }
}
const candidates = await post('/sales/app/handover/candidates', {}, appToken);
equal(candidates.records.length, 0, '提交后的待交账候选笔数');
moneyEqual(candidates.expectedAmount || 0, 0, '提交后的待交账候选金额');

console.log(JSON.stringify({
  base: BASE,
  created,
  total: first.total,
  firstPageCount: first.records.length,
  secondPageCount: second.records.length,
  secondPage: second.records.map((row) => ({
    handoverNo: row.handoverNo,
    status: row.status,
  })),
  summary: first.summary,
  candidatesAfter: {
    count: candidates.records.length,
    expectedAmount: candidates.expectedAmount || 0,
  },
  directSqlBusinessMutationUsed: false,
  entireAppAcceptanceCompleted: false,
}, null, 2));
