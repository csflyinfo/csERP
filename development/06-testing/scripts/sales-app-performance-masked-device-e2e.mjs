import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('必须显式设置 SALES_APP_E2E_ISOLATED=YES');
}
const BASE = 'http://127.0.0.1:18084/api';
const DEVICE_API_BASE = process.env.SALES_APP_E2E_DEVICE_API_BASE || 'http://192.168.1.3:18085/api';
const deviceApiUrl = new URL(DEVICE_API_BASE);
if (deviceApiUrl.port !== '18085' || ['127.0.0.1', 'localhost'].includes(deviceApiUrl.hostname)) {
  throw new Error('设备地址必须指向可达的18085隔离代理，不得使用8080或回环地址');
}
const ROOT = 'E:/work/erp-wms-tms/development/06-testing/runtime/sales-app-e2e-20261101-g';
const ADB = 'D:/Program Files (x86)/leidian/LDPlayer9/adb.exe';
const SERIAL = 'emulator-5554';
const ROLE_ID = 'E2E_ROLE_SALES';
const USER_ID = 'E2E_USER_SALES';
const USERNAME = 'e2esales';
const MASKED_FIELDS = ['VIEW_SALE_AMOUNT', 'VIEW_AR_BALANCE'];
const http = [];
const checks = {};
const screenshots = [];
let sequence = 0;
let adminToken = '';
let appToken = '';
let originalRole = null;
let roleMasked = false;
let roleRestored = false;
let temporaryPassword = '';
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const assert = (condition, message) => { if (!condition) throw new Error(message); };

async function request(apiPath, body, token = '', method = 'POST') {
  const response = await fetch(BASE + apiPath, {
    method,
    headers: {
      ...(method === 'GET' ? {} : { 'Content-Type': 'application/json;charset=utf-8' }),
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    ...(method === 'GET' ? {} : { body: JSON.stringify(body ?? {}) }),
  });
  const payload = await response.json();
  http.push({ sequence: ++sequence, method, path: apiPath, upstreamStatus: response.status, code: payload.code });
  if (!response.ok || payload.code !== '0') {
    throw new Error(`${apiPath} -> HTTP ${response.status}，code=${payload.code}，${payload.message || ''}`.slice(0, 500));
  }
  return payload.data;
}
const post = (apiPath, body, token) => request(apiPath, body, token);
const get = (apiPath, token) => request(apiPath, null, token, 'GET');

async function adb(args) {
  return new Promise((resolve, reject) => {
    const child = spawn(ADB, ['-s', SERIAL, ...args], { stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', chunk => { stdout += chunk; });
    child.stderr.on('data', chunk => { stderr += chunk; });
    child.on('error', reject);
    child.on('close', code => {
      if (code === 0) resolve(stdout);
      else reject(new Error(`ADB ${args[0]} 失败（${code}）：${stderr || stdout}`.slice(0, 500)));
    });
  });
}
const decodeXml = value => value
  .replace(/&#(\d+);/g, (_, code) => String.fromCodePoint(Number(code)))
  .replaceAll('&quot;', '"').replaceAll('&apos;', "'")
  .replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&');
const attr = (tag, name) => {
  const match = tag.match(new RegExp(`${name}="([^"]*)"`));
  return match ? decodeXml(match[1]) : '';
};
function nodes(xml) {
  return [...xml.matchAll(/<node\b[^>]*>/g)].map(match => {
    const tag = match[0];
    const bounds = attr(tag, 'bounds').match(/\[(\d+),(\d+)]\[(\d+),(\d+)]/);
    return {
      text: attr(tag, 'text'), desc: attr(tag, 'content-desc'), className: attr(tag, 'class'),
      resourceId: attr(tag, 'resource-id'), bounds: bounds ? bounds.slice(1).map(Number) : null,
    };
  });
}
const nodeLines = node => `${node.text}\n${node.desc}`.split('\n').filter(Boolean);
function hasText(xml, expected) {
  return nodes(xml).some(node => nodeLines(node).includes(expected));
}
function textNode(xml, expected) {
  return nodes(xml).find(node => nodeLines(node).includes(expected) && node.bounds);
}
async function dump(name = '1020-performance-masked-current.xml') {
  let lastError;
  for (let attempt = 0; attempt < 8; attempt++) {
    try {
      await adb(['shell', 'rm', '-f', '/sdcard/sales-app-performance-mask.xml']);
      await adb(['shell', 'uiautomator', 'dump', '/sdcard/sales-app-performance-mask.xml']);
      await adb(['pull', '/sdcard/sales-app-performance-mask.xml', path.join(ROOT, name)]);
      return await readFile(path.join(ROOT, name), 'utf8');
    } catch (error) {
      lastError = error;
      await sleep(500);
    }
  }
  throw lastError;
}
async function screenshot(name) {
  await adb(['shell', 'screencap', '-p', `/sdcard/${name}`]);
  await adb(['pull', `/sdcard/${name}`, path.join(ROOT, name)]);
  screenshots.push(name);
}
async function capture(prefix) {
  const xml = await dump(`${prefix}.xml`);
  await screenshot(`${prefix}.png`);
  return xml;
}
async function dismissLauncherAd(xml) {
  const close = nodes(xml).find(node => node.resourceId === 'com.android.flysilkworm:id/fl_close' && node.bounds);
  if (!close) return false;
  const [left, top, right, bottom] = close.bounds;
  await adb(['shell', 'input', 'tap', String(Math.round((left + right) / 2)), String(Math.round((top + bottom) / 2))]);
  await sleep(500);
  return true;
}
async function waitAny(labels, timeout = 25000) {
  const deadline = Date.now() + timeout;
  let xml = '';
  while (Date.now() < deadline) {
    xml = await dump();
    if (await dismissLauncherAd(xml)) continue;
    if (labels.some(label => hasText(xml, label))) return xml;
    await sleep(400);
  }
  throw new Error(`设备等待超时：${labels.join(' / ')}；可见文本=${nodes(xml).map(n => n.text || n.desc).filter(Boolean).slice(0, 50).join(' | ')}`);
}
async function tapText(label) {
  const xml = await dump();
  const node = textNode(xml, label);
  assert(node, `设备找不到可点击文本：${label}`);
  const [left, top, right, bottom] = node.bounds;
  await adb(['shell', 'input', 'tap', String(Math.round((left + right) / 2)), String(Math.round((top + bottom) / 2))]);
  await sleep(450);
}
async function launch() {
  await adb(['shell', 'am', 'force-stop', 'com.erp.sales.sales_app']);
  await adb(['shell', 'am', 'start', '-n', 'com.erp.sales.sales_app/.MainActivity']);
  await sleep(2500);
}
async function swipe() {
  await adb(['shell', 'input', 'swipe', '540', '1870', '540', '610', '400']);
  await sleep(550);
}
async function scrollUntil(label, maxSwipes = 12) {
  let xml = await dump();
  for (let i = 0; i <= maxSwipes; i++) {
    if (typeof label === 'function' ? label(xml) : hasText(xml, label)) return xml;
    await swipe();
    xml = await dump();
  }
  throw new Error(`滚动后仍找不到：${label}`);
}
async function typeIntoEditText(index, value) {
  const xml = await dump();
  const fields = nodes(xml).filter(node => node.className === 'android.widget.EditText' && node.bounds);
  const field = fields[index];
  assert(field, `登录页第 ${index + 1} 个输入框不存在`);
  const [left, top, right, bottom] = field.bounds;
  await adb(['shell', 'input', 'tap', String(Math.round((left + right) / 2)), String(Math.round((top + bottom) / 2))]);
  await adb(['shell', 'input', 'keyevent', '123']);
  for (let i = 0; i < 45; i++) await adb(['shell', 'input', 'keyevent', '67']);
  await adb(['shell', 'input', 'text', value]);
  await sleep(250);
}
async function loginDevice() {
  await waitAny(['登 录']);
  await tapText('服务器地址');
  await waitAny(['保存']);
  await typeIntoEditText(0, DEVICE_API_BASE);
  await tapText('保存');
  await waitAny(['登 录']);
  await typeIntoEditText(0, USERNAME);
  await typeIntoEditText(1, temporaryPassword);
  await tapText('登 录');
  const xml = await waitAny(['选择登录仓库', '工作台'], 35000);
  if (hasText(xml, '选择登录仓库')) {
    await tapText('联调一号仓');
    await tapText('进入工作台');
  }
  await waitAny(['工作台'], 35000);
  checks.realDeviceLoginAndWarehouseSelection = true;
}
async function logoutCurrentAccount() {
  let xml = await dump();
  for (let i = 0; i < 5 && !hasText(xml, '我的') && !hasText(xml, '登 录'); i++) {
    await adb(['shell', 'input', 'keyevent', '4']);
    await sleep(500);
    xml = await dump();
  }
  if (hasText(xml, '登 录')) return;
  assert(hasText(xml, '我的'), '已登录页面找不到“我的”Tab');
  await tapText('我的');
  await scrollUntil('退出登录');
  await tapText('退出登录');
  await waitAny(['确定要退出当前账号吗？']);
  await tapText('退出');
  await waitAny(['登 录']);
}
function summaryAmounts(data) {
  return Object.fromEntries([
    'orderAmount', 'signedSales', 'returnAmount', 'netSales', 'receiptAmount', 'arBalance',
    'overdueArBalance',
  ].map(key => [key, data[key] == null ? null : Number(data[key])]));
}
function verifyMaskedSummary(data, baseline) {
  for (const [key, value] of Object.entries(summaryAmounts(data))) {
    assert(value === null, `脱敏响应 ${key} 不是 null`);
  }
  assert(data.comparison?.previousNetSales === null, '上期净销售未脱敏');
  assert(data.comparison?.growthRate === null, '环比未脱敏');
  assert(data.trend?.length === 6 && data.trend.every(row => row.orderAmount === null), '六月趋势未完整脱敏');
  assert(data.customerTop5?.length > 0 && data.customerTop5.every(row => row.amount === null), '客户 Top5 未完整脱敏');
  assert(data.goodsTop5?.length > 0 && data.goodsTop5.every(row => row.amount === null), '商品 Top5 未完整脱敏');
  assert(data.customerTop5[0].orderCount === baseline.customerTop5[0].orderCount, '脱敏改变了真实订单数');
  assert(data.customerTop5[0].customerCode === baseline.customerTop5[0].customerCode, '脱敏改变了客户榜顺序');
  checks.apiNestedAmountsNullAndNonSensitiveCountsPreserved = true;
}
async function applyRoleFields(fieldCodes) {
  await post('/system/rbac/role/grants', {
    roleId: ROLE_ID,
    menuIds: originalRole.menuIds,
    funcCodes: originalRole.funcCodes,
    fieldCodes,
    dataScopes: originalRole.dataScopes,
  }, adminToken);
}
async function restoreRole() {
  if (roleRestored || !originalRole || !roleMasked) return;
  await applyRoleFields(originalRole.fieldCodes);
  const restored = await get(`/system/rbac/role/${ROLE_ID}`, adminToken);
  const expected = [...originalRole.fieldCodes].sort();
  const actual = [...restored.fieldCodes].sort();
  assert(JSON.stringify(actual) === JSON.stringify(expected), '角色字段权限恢复后与原快照不一致');
  roleRestored = true;
  checks.originalRoleFieldGrantsRestoredThroughRealApi = true;
}
function compactMoney(value) {
  const number = Number(value);
  const negative = number < 0;
  const fixed = Math.abs(number).toFixed(2);
  const [integer, decimal] = fixed.split('.');
  const grouped = integer.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const compact = decimal === '00' ? grouped : `${grouped}.${decimal}`;
  return `¥${negative ? '-' : ''}${compact}`;
}

try {
  const startedAtUtc = new Date().toISOString();
  const pcLogin = await post('/auth/login', {
    username: 'admin', password: process.env.SALES_APP_E2E_ADMIN_PASSWORD || 'admin123',
  });
  adminToken = pcLogin.token;
  originalRole = await get(`/system/rbac/role/${ROLE_ID}`, adminToken);
  assert(MASKED_FIELDS.every(code => originalRole.fieldCodes.includes(code)), '隔离角色原快照缺少待撤字段权限');

  temporaryPassword = `Aa1${randomBytes(12).toString('hex')}`;
  await post('/system/rbac/user/reset-password', {
    userId: USER_ID, newPassword: temporaryPassword, mustChangePwd: false,
    reason: '屏28金额脱敏真实设备隔离验收；仅g库e2esales测试账号',
  }, adminToken);
  const appLogin = await post('/sales/app/login', {
    username: USERNAME, password: temporaryPassword, warehouseId: 'E2E_WH_1',
  });
  appToken = appLogin.token;
  assert(appLogin.user?.employeeCode === 'E2ES001', 'APP 登录人员身份不是 E2ES001');
  assert(!appLogin.user?.roleCodes?.includes('SYS_ADMIN'), '验收账号不得是超管');
  checks.nonSuperAdminRealSalesAccount = true;

  const baseline = await post('/sales/app/performance/summary', { period: 'MONTH' }, appToken);
  assert(Number(baseline.orderAmount) > 0 && Number(baseline.netSales) !== 0, '隔离业绩基线没有非零业务数据');
  assert(baseline.trend?.some(row => Number(row.orderAmount) > 0), '隔离趋势基线没有非零月份');
  assert(baseline.customerTop5?.length > 0 && baseline.goodsTop5?.length > 0, '隔离 Top5 基线为空');
  checks.nonZeroBusinessBaselineBeforeMasking = true;

  roleMasked = true;
  await applyRoleFields(originalRole.fieldCodes.filter(code => !MASKED_FIELDS.includes(code)));
  const masked = await post('/sales/app/performance/summary', { period: 'MONTH' }, appToken);
  verifyMaskedSummary(masked, baseline);

  await launch();
  await logoutCurrentAccount();
  await loginDevice();
  await tapText('业绩');
  await waitAny(['三口径明细'], 30000);
  const top = await capture('1016-performance-masked-top');
  for (const label of ['我的业绩', '净销售额', '三口径明细', '订单额', '签收销售额', '回款金额', '应收余额']) {
    assert(hasText(top, label), `脱敏首屏缺少：${label}`);
  }
  assert(hasText(top, '¥—'), '脱敏首屏没有金额占位');
  assert(hasText(top, '含逾期 ¥—'), '脱敏首屏未隐藏逾期应收');
  assert(!hasText(top, compactMoney(baseline.netSales)), '脱敏首屏仍泄露基线净销售额');
  checks.maskedTopRealDeviceVerified = true;

  await scrollUntil(xml => {
    const node = nodes(xml).find(item => nodeLines(item).includes('月均 ¥—') && item.bounds);
    return node && node.bounds[1] >= 209 && node.bounds[1] < 1100 && node.bounds[3] <= 2124;
  });
  const trend = await capture('1017-performance-masked-trend');
  assert(hasText(trend, '月均 ¥—') && hasText(trend, '最高 ¥—'), '趋势汇总没有保持脱敏空值');
  assert(!hasText(trend, '月均 ¥0'), '趋势月均仍伪造成 0');
  assert(!nodes(trend).some(node => nodeLines(node).some(line => /^最高 \d+月 /.test(line))), '脱敏后仍猜测最高月份');
  checks.maskedTrendNoFakeZeroOrHighestMonthRealDeviceVerified = true;

  await scrollUntil(xml => {
    const node = nodes(xml).find(item => nodeLines(item).includes('商品 Top 5') && item.bounds);
    return node && node.bounds[1] >= 209 && node.bounds[1] < 1500;
  });
  const rankings = await capture('1018-performance-masked-rankings');
  assert(nodes(rankings).some(node => nodeLines(node).some(line => /^订单额 ¥— · \d+ 单$/.test(line))), '客户榜未同时保留真实单数和金额空值');
  assert(hasText(rankings, '联调饮用水'), '商品榜真实名称未回读');
  checks.maskedTop5RealDeviceVerified = true;

  await restoreRole();
  const restoredSummary = await post('/sales/app/performance/summary', { period: 'MONTH' }, appToken);
  for (const key of Object.keys(summaryAmounts(baseline))) {
    assert(Number(restoredSummary[key]) === Number(baseline[key]), `权限恢复后 ${key} 与基线不一致`);
  }
  assert(restoredSummary.trend.every(row => row.orderAmount !== null), '权限恢复后趋势仍为空值');
  checks.sameTokenReadsRealAmountsAfterRoleRestore = true;

  await launch();
  await waitAny(['工作台'], 30000);
  await tapText('业绩');
  await waitAny([compactMoney(baseline.netSales)], 30000);
  const restoredTop = await capture('1019-performance-restored-top');
  assert(hasText(restoredTop, compactMoney(baseline.netSales)), '权限恢复后设备未显示真实净销售额');
  assert(!hasText(restoredTop, '签收 ¥— − 退货 ¥—'), '权限恢复后设备仍显示脱敏金额');
  checks.restoredAmountsRealDeviceVerified = true;

  const result = {
    date: '2026-11-12', startedAtUtc, finishedAtUtc: new Date().toISOString(),
    environment: {
      device: SERIAL, applicationId: 'com.erp.sales.sales_app', apiBaseThroughDevice: DEVICE_API_BASE,
      apiBaseForControlPlane: BASE, database: 'sales-app-e2e-20261101-g/e2e (isolated H2)', productionOr8080Used: false,
    },
    account: { username: USERNAME, employeeCode: 'E2ES001', roleCode: originalRole.roleCode, superAdmin: false },
    authorization: {
      changedThroughRealRoleGrantApi: true, removedFieldCodes: MASKED_FIELDS,
      originalMenuAndFunctionAndDataScopeGrantsPreserved: true, originalRoleFieldGrantsRestored: roleRestored,
      isolatedPasswordResetUsed: true, temporaryPasswordPersistedInEvidence: false,
    },
    baseline: {
      amounts: summaryAmounts(baseline), trendMonths: baseline.trend.map(row => row.month),
      customerTop5: baseline.customerTop5.map(row => ({ customerCode: row.customerCode, orderCount: row.orderCount })),
      goodsTop5: baseline.goodsTop5.map(row => ({ goodsCode: row.goodsCode, totalQty: Number(row.totalQty) })),
    },
    maskedApi: {
      allSevenSummaryAmountsNull: true, comparisonAmountsNull: true, allSixTrendAmountsNull: true,
      allCustomerAndGoodsTop5AmountsNull: true, realOrderCountsAndNamesPreserved: true,
    },
    checks, http, screenshots,
    credentialsOrTokensIncluded: false,
    fullPrototypeVisualComparisonCompleted: false,
    entireAppAcceptanceCompleted: false,
  };
  await writeFile(path.join(ROOT, '1020-performance-masked-device-result.json'), `${JSON.stringify(result, null, 2)}\n`);
  console.log(JSON.stringify({ result: 'PASS', checks, screenshots, roleRestored, entireAppAcceptanceCompleted: false }, null, 2));
} catch (error) {
  await writeFile(path.join(ROOT, '1020-performance-masked-device-error.json'), `${JSON.stringify({
    date: '2026-11-12', error: error.message, checks, roleMasked, roleRestored,
    credentialsOrTokensIncluded: false,
  }, null, 2)}\n`);
  throw error;
} finally {
  temporaryPassword = '';
  appToken = '';
  if (roleMasked && !roleRestored) {
    await restoreRole();
    await writeFile(path.join(ROOT, '1020-performance-masked-role-emergency-restore.json'), `${JSON.stringify({
      date: '2026-11-12', roleId: ROLE_ID, restored: roleRestored, throughRealApi: true,
    }, null, 2)}\n`);
  }
}
