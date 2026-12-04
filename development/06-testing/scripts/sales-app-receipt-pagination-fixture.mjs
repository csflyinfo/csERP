/**
 * 屏 17～18 收款结果/记录分页隔离夹具。
 * 仅通过真实 APP/PC API 登记、确认和撤销 20 笔收款；不直插或直改业务表。
 * 固定幂等键，可续跑；AR202611120001 保留给屏 17 现金结果实机操作。
 */
const BASE = process.env.SALES_APP_E2E_BASE_URL || '';
const url = new URL(BASE);
if (process.env.SALES_APP_E2E_ISOLATED !== 'YES' || url.port === '8080' || url.port === '') {
  throw new Error('仅允许显式确认的非 8080 隔离环境');
}
if (url.hostname !== '127.0.0.1' && url.hostname !== 'localhost') {
  throw new Error('收款分页夹具只允许本机隔离后端');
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

const proofSource = await post('/sales/app/receipt/detail', {
  receiptNo: 'SK202611090001',
}, appToken);
const proof = proofSource.proofs?.[0];
if (!proof?.url || !proof?.objectKey) {
  throw new Error('缺少已通过真实上传和存储校验的隔离收款凭证');
}

const arFirst = await post('/sales/app/ar/page', {
  pageNo: 1,
  pageSize: 20,
  filters: { customerCode: 'E2EC001' },
}, appToken);
const arSecond = await post('/sales/app/ar/page', {
  pageNo: 2,
  pageSize: 20,
  filters: { customerCode: 'E2EC001' },
}, appToken);
const arRows = [...arFirst.records, ...arSecond.records];
const arByNo = new Map(arRows.map((row) => [row.arNo, row]));
equal(arFirst.total, 21, '客户一应收总笔数');
const reserved = arByNo.get('AR202611120001');
if (!reserved) throw new Error('屏 17 预留应收不存在');
moneyEqual(reserved.unreceivedAmount, 2, '屏 17 预留应收未收金额');
equal(reserved.settleStatus, 'NORMAL', '屏 17 预留应收锁状态');

const expectedStatus = (index) => {
  if (index <= 5) return 'PENDING_HANDOVER';
  if (index <= 10) return 'PENDING_CONFIRM';
  if (index <= 15) return 'RECONCILED';
  return 'VOID';
};
const created = [];
for (let index = 1; index <= 20; index += 1) {
  const suffix = String(index).padStart(2, '0');
  const arNo = `AR20261112${String(index + 1).padStart(4, '0')}`;
  if (!arByNo.has(arNo)) throw new Error(`${suffix} 对应应收 ${arNo} 不存在`);
  const nonCash = index >= 6 && index <= 15 || index >= 19;
  const clientRequestId = `E2E-RECEIPT-PAGE-${suffix}`;
  await post('/sales/app/receipt/create', {
    clientRequestId,
    customerCode: 'E2EC001',
    fundAccountId: nonCash ? 'FA_SYS_03' : 'FA_SYS_01',
    amount: '0.20',
    allocations: [{ arNo, amount: '0.20' }],
    proofs: nonCash ? [proof] : [],
    remark: `屏17-18收款记录分页隔离夹具 ${suffix}`,
  }, appToken);

  const createdSearch = await post('/sales/app/receipt/page', {
    pageNo: 1,
    pageSize: 20,
    filters: { keyword: arNo },
  }, appToken);
  equal(createdSearch.total, 1, `${suffix} 应收关键字反查收款数`);
  const receiptNo = createdSearch.records[0].receiptNo;
  if (index >= 11 && index <= 15) {
    await post('/finance/sales-handover/receipt/confirm', { receiptNo }, pcToken);
  }
  if (index >= 16) {
    await post('/sales/app/receipt/cancel', {
      clientRequestId: `E2E-RECEIPT-CANCEL-${suffix}`,
      receiptNo,
      reason: `屏18已作废状态隔离夹具 ${suffix}`,
    }, appToken);
  }

  const found = await post('/sales/app/receipt/page', {
    pageNo: 1,
    pageSize: 20,
    filters: { keyword: arNo },
  }, appToken);
  equal(found.total, 1, `${suffix} 应收筛选总数`);
  const row = found.records[0];
  equal(row.status, expectedStatus(index), `${suffix} 收款业务状态`);
  moneyEqual(row.amount, 0.2, `${suffix} 收款金额`);
  equal(row.arNos?.[0], arNo, `${suffix} 收款分配应收`);
  created.push({
    index,
    clientRequestId,
    receiptNo: row.receiptNo,
    arNo,
    paymentMethod: row.paymentMethod,
    status: row.status,
    auditStatus: row.auditStatus,
    amount: row.amount,
  });
  console.log(`${suffix} ${row.receiptNo} ${arNo} ${row.paymentMethod} ${row.status}/${row.auditStatus}`);
}

async function receiptPage(pageNo, filters = {}) {
  return post('/sales/app/receipt/page', {
    pageNo,
    pageSize: 20,
    filters,
  }, appToken);
}
const first = await receiptPage(1);
const second = await receiptPage(2);
equal(first.total, 25, '夹具后收款总笔数');
equal(first.records.length, 20, '收款第一页笔数');
equal(second.records.length, 5, '收款第二页笔数');
equal(new Set([...first.records, ...second.records].map((row) => row.receiptNo)).size, 25,
  '收款两页唯一单号数');
equal(first.summary.PENDING_HANDOVER, 5, '待交账状态计数');
equal(first.summary.PENDING_CONFIRM, 6, '待确认状态计数');
equal(first.summary.RECONCILED, 8, '已核销状态计数');
equal(first.summary.VOID, 6, '已作废状态计数');
for (const status of ['PENDING_HANDOVER', 'PENDING_CONFIRM', 'RECONCILED', 'VOID']) {
  const filtered = await receiptPage(1, { status });
  equal(filtered.total, first.summary[status], `${status} 筛选总数`);
  if (filtered.records.some((row) => row.status !== status)) {
    throw new Error(`${status} 筛选混入其他状态`);
  }
}
const keyword = await receiptPage(1, { keyword: created[0].receiptNo });
equal(keyword.total, 1, '收款单号筛选总数');
equal(keyword.records[0].receiptNo, created[0].receiptNo, '收款单号筛选结果');
const customer = await receiptPage(1, { keyword: '联调客户一' });
equal(customer.total, 24, '客户名称筛选总数');
const arKeyword = await receiptPage(1, { keyword: created[0].arNo });
equal(arKeyword.total, 1, '应收单号筛选总数');
equal(arKeyword.records[0].receiptNo, created[0].receiptNo, '应收单号筛选结果');

const finalReserved = (await post('/sales/app/ar/page', {
  pageNo: 1,
  pageSize: 20,
  filters: { customerCode: 'E2EC001', keyword: reserved.arNo },
}, appToken)).records[0];
moneyEqual(finalReserved.unreceivedAmount, 2, '夹具后屏17预留应收未收金额');
equal(finalReserved.settleStatus, 'NORMAL', '夹具后屏17预留应收锁状态');

console.log(JSON.stringify({
  base: BASE,
  created,
  firstPage: first.records.map((row) => ({ receiptNo: row.receiptNo, status: row.status })),
  secondPage: second.records.map((row) => ({ receiptNo: row.receiptNo, status: row.status })),
  total: first.total,
  summary: first.summary,
  keywordTotal: keyword.total,
  customerKeywordTotal: customer.total,
  arKeywordTotal: arKeyword.total,
  reservedAr: {
    arNo: finalReserved.arNo,
    unreceivedAmount: finalReserved.unreceivedAmount,
    settleStatus: finalReserved.settleStatus,
  },
}, null, 2));
