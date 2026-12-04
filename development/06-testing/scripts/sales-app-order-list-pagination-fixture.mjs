/**
 * 屏 13 第二页隔离夹具：只通过真实 APP API 创建并撤销 10 笔订单。
 * 不删除、不直插业务表；固定幂等键使重复执行不会增加订单。
 */
const BASE = process.env.SALES_APP_E2E_BASE_URL || '';
const url = new URL(BASE);
if (process.env.SALES_APP_E2E_ISOLATED !== 'YES' || url.port === '8080' || url.port === '') {
  throw new Error('仅允许显式确认的非 8080 隔离环境');
}
if (url.hostname !== '127.0.0.1' && url.hostname !== 'localhost') {
  throw new Error('分页夹具只允许本机隔离后端');
}

async function post(path, body, token) {
  const response = await fetch(BASE + path, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json;charset=utf-8',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: JSON.stringify(body),
  });
  const json = await response.json();
  if (!response.ok || json.code !== '0') {
    throw new Error(`${path} -> HTTP ${response.status} ${JSON.stringify(json)}`);
  }
  return json.data;
}

const login = await post('/sales/app/login', {
  username: 'admin',
  password: process.env.SALES_APP_E2E_PASSWORD || 'admin123',
  warehouseId: 'E2E_WH_1',
});
const token = login.token;
if (!token || login.user?.employeeCode !== 'E2ES001') {
  throw new Error('隔离业务员登录身份不符合预期');
}

const results = [];
for (let i = 1; i <= 10; i++) {
  const suffix = String(i).padStart(2, '0');
  const created = await post('/sales/app/order/create', {
    clientRequestId: `E2E-ORDER-LIST-PAGE-${suffix}`,
    customerCode: i % 2 ? 'E2EC001' : 'E2EC002',
    deliveryType: 'DELIVERY',
    remark: '屏13分页隔离夹具',
    details: [{ goodsCode: 'E2EG001', unitLevel: 1, qty: 1 }],
  }, token);
  const closed = await post('/sales/app/order/close', {
    clientRequestId: `E2E-ORDER-LIST-CLOSE-${suffix}`,
    orderId: created.orderId,
  }, token);
  results.push({
    fixture: suffix,
    orderId: created.orderId,
    orderNo: created.orderNo,
    createStatus: created.status,
    closeStatus: closed.status,
    amount: created.amount,
  });
  console.log(`${suffix} ${created.orderNo} create=${created.status} close=${closed.status}`);
}

const page = await post('/sales/app/order/page', {
  pageNo: 1,
  pageSize: 20,
  filters: {},
}, token);
console.log(JSON.stringify({
  base: BASE,
  orderCount: results.length,
  orders: results,
  pageOneRecords: page.records.length,
  total: page.total,
  statusCounts: page.statusCounts,
}, null, 2));
if (results.length !== 10 || page.total < 21 || page.records.length !== 20) {
  throw new Error('分页夹具未达到 21 笔或第一页不足 20 笔');
}
