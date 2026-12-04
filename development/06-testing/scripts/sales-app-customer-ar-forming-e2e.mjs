/**
 * PRD-35 应收形成流水在线闭环隔离验收。
 * 仅通过真实 APP/PC API 创建订单、审核、出库、签收和撤签；不直改任何业务表。
 * BEFORE_REPAIR：修复前创建 A；PC 页面数据修复后，AFTER_REPAIR：创建 B、C 并撤销 C。
 */
import { readFile, writeFile } from 'node:fs/promises';

const BASE = process.env.SALES_APP_E2E_BASE_URL || '';
const STAGE = process.env.SALES_APP_AR_FORMING_STAGE || '';
const ROOT = 'E:/work/erp-wms-tms/development/06-testing/runtime/sales-app-e2e-20261101-g';
const url = new URL(BASE);
if (process.env.SALES_APP_E2E_ISOLATED !== 'YES' || url.port === '8080' || url.port === '') {
  throw new Error('仅允许显式确认的非 8080 隔离环境');
}
if (url.hostname !== '127.0.0.1' && url.hostname !== 'localhost') {
  throw new Error('应收形成流水验收只允许本机隔离后端');
}
if (!['BEFORE_REPAIR', 'AFTER_REPAIR'].includes(STAGE)) {
  throw new Error('必须指定 SALES_APP_AR_FORMING_STAGE=BEFORE_REPAIR 或 AFTER_REPAIR');
}

const http = [];
let sequence = 0;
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
  http.push({ sequence: ++sequence, method, path, upstreamStatus: response.status, code: json.code });
  if (!response.ok || json.code !== '0') {
    throw new Error(`${path} -> HTTP ${response.status} ${JSON.stringify(json).slice(0, 500)}`);
  }
  return json.data;
}
const post = (path, body, token) => request(path, { body, token });
const get = (path, token) => request(path, { method: 'GET', token });
function equal(actual, expected, label) {
  if (!Object.is(actual, expected)) throw new Error(`${label}：期望 ${expected}，实际 ${actual}`);
}
function moneyEqual(actual, expected, label) {
  if (Math.abs(Number(actual) - expected) >= 0.0001) {
    throw new Error(`${label}：期望 ${expected}，实际 ${actual}`);
  }
}
function moneyDelta(actual, before, expected, label) {
  moneyEqual(Number(actual) - Number(before), expected, label);
}

const credentials = { username: 'admin', password: process.env.SALES_APP_E2E_PASSWORD || 'admin123' };
const appLogin = await post('/sales/app/login', { ...credentials, warehouseId: 'E2E_WH_1' });
if (!appLogin.token || appLogin.user?.employeeCode !== 'E2ES001') {
  throw new Error('隔离业务员登录身份不符合预期');
}
const pcLogin = await post('/auth/login', credentials);
if (!pcLogin.token) throw new Error('隔离 PC 登录失败');
const appToken = appLogin.token;
const pcToken = pcLogin.token;
const qty = 0.1;

async function accountBalance() {
  const page = await post('/finance/customer-account/page', {
    pageNo: 1, pageSize: 20, keyword: 'E2EC001', hideZero: false,
  }, pcToken);
  const account = page.records.find(row => row.customerCode === 'E2EC001');
  if (!account) throw new Error('客户账户列表未找到 E2EC001');
  return Number(account.arBalance);
}

async function formingFlow(arNo) {
  const page = await post('/finance/customer-account/flow/page', {
    customerCode: 'E2EC001', accountType: 'AR', beginTime: '2026-11-01', pageNo: 1, pageSize: 200,
  }, pcToken);
  const rows = page.records.filter(row => row.arNo === arNo && row.bizType === 'AR_SIGN');
  return rows.map(row => ({
    flowId: row.flowId, arNo: row.arNo, sourceBill: row.sourceBill, bizType: row.bizType,
    increaseAmount: Number(row.increaseAmount), decreaseAmount: Number(row.decreaseAmount),
    balanceAfter: Number(row.balanceAfter), settleStatus: row.settleStatus, isRed: row.isRed,
  }));
}

async function fulfill(label) {
  const clientRequestId = `E2E-AR-FORMING-20261112-${label}`;
  const created = await post('/sales/app/order/create', {
    clientRequestId,
    customerCode: 'E2EC001',
    deliveryType: 'SELF_PICKUP',
    remark: `PRD-35 应收形成流水隔离验收 ${label}`,
    details: [{ goodsCode: 'E2EG001', unitLevel: 1, qty }],
  }, appToken);

  let detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
  if (detail.status === 'PENDING') {
    await post('/sales/order/audit', { orderId: created.orderId }, pcToken);
    detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
  }
  equal(detail.status, 'APPROVED', `${label} 订单审核状态`);

  let outbound = detail.outbounds?.[0];
  if (!outbound) {
    await post('/sales/outbound/create', {
      sourceOrder: created.orderNo,
      details: [{ goodsCode: 'E2EG001', goodsName: '联调饮用水', unitName: '瓶', qty, price: 2, batchNo: 'E2EBATCH001' }],
    }, pcToken);
    detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
    outbound = detail.outbounds?.[0];
  }
  if (!outbound) throw new Error(`${label} 未生成出库单`);
  if (outbound.status === 'PENDING') {
    await post('/sales/outbound/audit', { bizId: outbound.outboundId }, pcToken);
  } else if (outbound.status !== 'APPROVED') {
    throw new Error(`${label} 出库状态不可签收：${outbound.status}`);
  }

  detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
  const shipment = detail.shipments?.[0];
  if (!shipment) throw new Error(`${label} 出库审核后未生成发货单`);
  if (!shipment.signTime) {
    const receipt = await get(`/sales/receipt/detail?receiptId=${encodeURIComponent(shipment.receiptNo)}`, pcToken);
    if (receipt.details?.length !== 1) throw new Error(`${label} 发货明细行数异常`);
    const line = receipt.details[0];
    moneyEqual(line.qty, qty, `${label} 发货数量`);
    const signResult = await post('/sales/receipt/sign', {
      receiptId: shipment.receiptNo,
      details: [{ detailId: line.detailId, signedQty: qty, rejectQty: 0 }],
    }, pcToken);
    equal(signResult.signStatus, '已签收', `${label} 签收状态`);
    moneyEqual(signResult.signAmount, 0.2, `${label} 签收金额`);
    if (!signResult.arNo) throw new Error(`${label} 全签收未生成应收`);
  }

  detail = await post('/sales/app/order/detail', { orderId: created.orderId }, appToken);
  equal(detail.progressCode, 'SIGNED', `${label} APP 派生状态`);
  const arNo = detail.receivables?.[0]?.arNo;
  if (!arNo) throw new Error(`${label} APP 详情未回读应收`);
  return {
    label, clientRequestId, orderId: created.orderId, orderNo: created.orderNo,
    receiptNo: shipment.receiptNo, arNo, signAmount: Number(detail.shipments[0].signAmount),
  };
}

if (STAGE === 'BEFORE_REPAIR') {
  const initialBalance = await accountBalance();
  const orderA = await fulfill('A');
  const afterABalance = await accountBalance();
  moneyDelta(afterABalance, initialBalance, 0.2, 'A 在线形成后账户余额增量');
  const flows = await formingFlow(orderA.arNo);
  equal(flows.length, 1, 'A 在线形成流水数量');
  moneyEqual(flows[0].increaseAmount, 0.2, 'A 形成流水增加金额');
  equal(flows[0].settleStatus, '未结算', 'A 形成流水结算状态');
  const result = {
    isolated: true, stage: STAGE, customerCode: 'E2EC001', initialBalance, afterABalance,
    orderA, formingFlowA: flows[0], http,
  };
  await writeFile(`${ROOT}/1003-customer-ar-forming-before-repair.json`, JSON.stringify(result, null, 2));
  console.log(JSON.stringify({ stage: STAGE, initialBalance, afterABalance, orderA, formingFlowA: flows[0] }, null, 2));
} else {
  const before = JSON.parse(await readFile(`${ROOT}/1003-customer-ar-forming-before-repair.json`, 'utf8'));
  const reporterRecovery = process.env.SALES_APP_AR_FORMING_REPORTER_RECOVERY === 'YES';
  if (reporterRecovery) {
    // 上一次运行已完成业务断言、仅在组装 JSON 时失败。用同键取得 B，真实撤签回 A 单基线后完整重跑。
    const existingB = await post('/sales/app/order/create', {
      clientRequestId: 'E2E-AR-FORMING-20261112-B', customerCode: 'E2EC001', deliveryType: 'SELF_PICKUP',
      remark: 'PRD-35 应收形成流水隔离验收 B',
      details: [{ goodsCode: 'E2EG001', unitLevel: 1, qty }],
    }, appToken);
    const detailB = await post('/sales/app/order/detail', { orderId: existingB.orderId }, appToken);
    const shipmentB = detailB.shipments?.[0];
    if (shipmentB?.signTime) {
      await post('/sales/receipt/unsign', {
        bizId: shipmentB.receiptNo, remark: 'E2E-AR-FORMING-REPORTER-RECOVERY',
      }, pcToken);
    }
  }
  const afterRepairBalance = await accountBalance();
  if (process.env.SALES_APP_E2E_EXPECT_AFTER_REPAIR) {
    moneyEqual(afterRepairBalance, Number(process.env.SALES_APP_E2E_EXPECT_AFTER_REPAIR), '修复后重跑基线');
  }
  const orderB = await fulfill('B');
  const afterBBalance = await accountBalance();
  moneyDelta(afterBBalance, afterRepairBalance, 0.2, '修复后 B 在线形成余额增量');
  const flowsB = await formingFlow(orderB.arNo);
  equal(flowsB.length, 1, 'B 在线形成流水数量');
  moneyEqual(flowsB[0].increaseAmount, 0.2, 'B 形成流水增加金额');

  const orderC = await fulfill('C');
  const afterCBalance = await accountBalance();
  moneyDelta(afterCBalance, afterBBalance, 0.2, 'C 在线形成余额增量');
  const flowsC = await formingFlow(orderC.arNo);
  equal(flowsC.length, 1, 'C 撤签前在线形成流水数量');
  const unsign = await post('/sales/receipt/unsign', {
    bizId: orderC.receiptNo, remark: 'E2E-AR-FORMING-C-UNSIGN',
  }, pcToken);
  const afterCUnsignBalance = await accountBalance();
  moneyEqual(afterCUnsignBalance, afterBBalance, 'C 撤签后账户恢复 B 后余额');
  const flowsCAfterUnsign = await formingFlow(orderC.arNo);
  equal(flowsCAfterUnsign.length, 0, 'C 撤签后形成流水同步删除');
  equal(unsign.status, 'PENDING', 'C 撤签后发货单状态');

  const result = {
    isolated: true, stage: STAGE, customerCode: 'E2EC001', afterRepairBalance,
    orderB, afterBBalance, formingFlowB: flowsB[0],
    orderC, afterCBalance, formingFlowCBeforeUnsign: flowsC[0],
    unsign: { receiptNo: orderC.receiptNo, removedArNo: orderC.arNo, status: unsign.status },
    afterCUnsignBalance, formingFlowCAfterUnsign: flowsCAfterUnsign,
    reporterRecovery,
    orderA: before.orderA, initialBalance: before.initialBalance, afterABalance: before.afterABalance,
    http,
  };
  await writeFile(`${ROOT}/1005-customer-ar-forming-after-repair.json`, JSON.stringify(result, null, 2));
  console.log(JSON.stringify({
    stage: STAGE, afterRepairBalance, orderB, afterBBalance, formingFlowB: flowsB[0],
    orderC, afterCBalance, afterCUnsignBalance, formingFlowCAfterUnsign: flowsCAfterUnsign,
  }, null, 2));
}
