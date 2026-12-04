/**
 * 屏 14 部分/全部拒收隔离夹具。
 * 仅通过真实 APP/PC API 完成开单、审核、出库、出库审核与签收拒收；
 * 不删除、不直插业务表。固定 APP 幂等键，并按当前履约状态续跑。
 */
const BASE = process.env.SALES_APP_E2E_BASE_URL || '';
const url = new URL(BASE);
if (process.env.SALES_APP_E2E_ISOLATED !== 'YES' || url.port === '8080' || url.port === '') {
  throw new Error('仅允许显式确认的非 8080 隔离环境');
}
if (url.hostname !== '127.0.0.1' && url.hostname !== 'localhost') {
  throw new Error('拒收夹具只允许本机隔离后端');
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

async function appDetail(orderId) {
  return post('/sales/app/order/detail', { orderId }, appToken);
}

async function fulfill({ kind, qty, signedQty, rejectQty, reason, progressCode, signStatus }) {
  const created = await post('/sales/app/order/create', {
    clientRequestId: `E2E-ORDER-${kind}-REJECT-1`,
    customerCode: 'E2EC001',
    deliveryType: 'SELF_PICKUP',
    remark: `屏14${kind === 'PARTIAL' ? '部分' : '全部'}拒收隔离夹具`,
    details: [{ goodsCode: 'E2EG001', unitLevel: 1, qty }],
  }, appToken);

  let detail = await appDetail(created.orderId);
  if (detail.status === 'PENDING') {
    await post('/sales/order/audit', { orderId: created.orderId }, pcToken);
    detail = await appDetail(created.orderId);
  }
  equal(detail.status, 'APPROVED', `${kind} 订单审核状态`);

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
    detail = await appDetail(created.orderId);
    outbound = detail.outbounds?.[0];
  }
  if (!outbound) throw new Error(`${kind} 未生成出库单`);
  if (outbound.status === 'PENDING') {
    await post('/sales/outbound/audit', { bizId: outbound.outboundId }, pcToken);
  } else if (outbound.status !== 'APPROVED') {
    throw new Error(`${kind} 出库状态不可签收：${outbound.status}`);
  }

  detail = await appDetail(created.orderId);
  let shipment = detail.shipments?.[0];
  if (!shipment) throw new Error(`${kind} 出库审核后未生成发货单`);
  let signResult;
  if (!shipment.signTime) {
    const receipt = await get(`/sales/receipt/detail?receiptId=${encodeURIComponent(shipment.receiptNo)}`, pcToken);
    if (receipt.details?.length !== 1) throw new Error(`${kind} 发货明细行数异常`);
    const line = receipt.details[0];
    moneyEqual(line.qty, qty, `${kind} 发货数量`);
    signResult = await post('/sales/receipt/sign', {
      receiptId: shipment.receiptNo,
      details: [{
        detailId: line.detailId,
        signedQty,
        rejectQty,
        rejectReason: reason,
      }],
    }, pcToken);
  } else {
    signResult = {
      receiptNo: shipment.receiptNo,
      signStatus: shipment.signStatus,
      signAmount: shipment.signAmount,
      rejectAmount: shipment.rejectAmount,
      arNo: detail.receivables?.[0]?.arNo ?? null,
    };
  }

  equal(signResult.signStatus, signStatus, `${kind} 签收状态`);
  moneyEqual(signResult.signAmount, signedQty * 2, `${kind} 签收金额`);
  moneyEqual(signResult.rejectAmount, rejectQty * 2, `${kind} 拒收金额`);
  if (signedQty > 0 && !signResult.arNo) throw new Error(`${kind} 部分签收未生成应收`);
  if (signedQty === 0 && signResult.arNo) throw new Error(`${kind} 全部拒收不应生成应收`);

  detail = await appDetail(created.orderId);
  equal(detail.progressCode, progressCode, `${kind} APP 派生状态`);
  equal(detail.shipments?.[0]?.signStatus, signStatus, `${kind} APP 发货单状态`);
  moneyEqual(detail.amount, qty * 2, `${kind} APP 订单金额`);
  moneyEqual(detail.shipments?.[0]?.signAmount, signedQty * 2, `${kind} APP 签收金额`);
  moneyEqual(detail.shipments?.[0]?.rejectAmount, rejectQty * 2, `${kind} APP 拒收金额`);
  if (!detail.timeline?.some((event) => event.title === signStatus)) {
    throw new Error(`${kind} APP 时间线缺少 ${signStatus} 节点`);
  }

  const list = await post('/sales/app/order/page', {
    pageNo: 1,
    pageSize: 20,
    filters: { keyword: created.orderNo },
  }, appToken);
  equal(list.total, 1, `${kind} 单号筛选总数`);
  equal(list.records?.[0]?.progressCode, progressCode, `${kind} 列表派生状态`);

  const finalReceipt = await get(`/sales/receipt/detail?receiptId=${encodeURIComponent(shipment.receiptNo)}`, pcToken);
  const result = {
    kind,
    orderId: created.orderId,
    orderNo: created.orderNo,
    outboundNo: detail.outbounds[0].outboundNo,
    receiptNo: shipment.receiptNo,
    progressCode: detail.progressCode,
    progressText: detail.progressText,
    signStatus,
    orderAmount: detail.amount,
    signAmount: detail.shipments[0].signAmount,
    rejectAmount: detail.shipments[0].rejectAmount,
    rejectInboundNo: finalReceipt.rejectInboundNo ?? null,
    arNo: detail.receivables?.[0]?.arNo ?? null,
    timeline: detail.timeline.map((event) => ({ title: event.title, subtitle: event.subtitle })),
  };
  console.log(`${kind} ${created.orderNo} ${progressCode} ${signStatus} sign=${result.signAmount} reject=${result.rejectAmount}`);
  return result;
}

const partial = await fulfill({
  kind: 'PARTIAL', qty: 2, signedQty: 1, rejectQty: 1,
  reason: '屏14部分拒收：一瓶外包装破损',
  progressCode: 'PARTIAL_REJECT', signStatus: '部分拒收',
});
const full = await fulfill({
  kind: 'FULL', qty: 1, signedQty: 0, rejectQty: 1,
  reason: '屏14全部拒收：客户取消本次自提',
  progressCode: 'REJECTED', signStatus: '全部拒收',
});
console.log(JSON.stringify({ base: BASE, partial, full }, null, 2));
