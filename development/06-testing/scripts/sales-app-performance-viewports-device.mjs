import { spawn } from 'node:child_process';
import { readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') throw new Error('必须显式设置 SALES_APP_E2E_ISOLATED=YES');
const ROOT = 'E:/work/erp-wms-tms/development/06-testing/runtime/sales-app-e2e-20261101-g';
const ADB = 'D:/Program Files (x86)/leidian/LDPlayer9/adb.exe';
const SERIAL = 'emulator-5554';
const DEVICE_API_BASE = process.env.SALES_APP_E2E_DEVICE_API_BASE || 'http://192.168.1.3:18085/api';
const deviceApiUrl = new URL(DEVICE_API_BASE);
if (deviceApiUrl.port !== '18085' || ['127.0.0.1', 'localhost'].includes(deviceApiUrl.hostname)) {
  throw new Error('设备地址必须指向可达的18085隔离代理，不得使用8080或回环地址');
}
const CONTROL_API_BASE = 'http://127.0.0.1:18084/api';
const controlHttp = [];
let controlSequence = 0;
const screenshots = [];
const viewports = [];
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const assert = (condition, message) => { if (!condition) throw new Error(message); };
async function controlPost(apiPath, body, token = '') {
  const response = await fetch(CONTROL_API_BASE + apiPath, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json;charset=utf-8',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: JSON.stringify(body),
  });
  const payload = await response.json();
  controlHttp.push({ sequence: ++controlSequence, method: 'POST', path: apiPath, upstreamStatus: response.status, code: payload.code });
  if (!response.ok || payload.code !== '0') throw new Error(`控制面 ${apiPath} 失败：HTTP ${response.status}，code=${payload.code}`);
  return payload.data;
}
async function adb(args) {
  return new Promise((resolve, reject) => {
    const child = spawn(ADB, ['-s', SERIAL, ...args], { stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = ''; let stderr = '';
    child.stdout.on('data', chunk => { stdout += chunk; });
    child.stderr.on('data', chunk => { stderr += chunk; });
    child.on('error', reject);
    child.on('close', code => code === 0 ? resolve(stdout) : reject(new Error(`ADB ${args[0]} 失败：${stderr || stdout}`.slice(0, 500))));
  });
}
const decodeXml = value => value.replace(/&#(\d+);/g, (_, code) => String.fromCodePoint(Number(code)))
  .replaceAll('&quot;', '"').replaceAll('&apos;', "'").replaceAll('&lt;', '<')
  .replaceAll('&gt;', '>').replaceAll('&amp;', '&');
const attr = (tag, name) => {
  const match = tag.match(new RegExp(`${name}="([^"]*)"`));
  return match ? decodeXml(match[1]) : '';
};
function nodes(xml) {
  return [...xml.matchAll(/<node\b[^>]*>/g)].map(match => {
    const tag = match[0];
    const bounds = attr(tag, 'bounds').match(/\[(-?\d+),(-?\d+)]\[(-?\d+),(-?\d+)]/);
    return { text: attr(tag, 'text'), desc: attr(tag, 'content-desc'), className: attr(tag, 'class'), resourceId: attr(tag, 'resource-id'), bounds: bounds?.slice(1).map(Number) || null };
  });
}
const lines = node => `${node.text}\n${node.desc}`.split('\n').filter(Boolean);
const hasText = (xml, expected) => nodes(xml).some(node => lines(node).includes(expected));
const hasLine = (xml, expected) => nodes(xml).some(node => lines(node).some(line => expected.test(line)));
async function dump(name = '1029-performance-viewport-current.xml') {
  let lastError;
  for (let attempt = 0; attempt < 8; attempt++) {
    try {
      await adb(['shell', 'rm', '-f', '/sdcard/sales-app-performance-viewport.xml']);
      await adb(['shell', 'uiautomator', 'dump', '/sdcard/sales-app-performance-viewport.xml']);
      await adb(['pull', '/sdcard/sales-app-performance-viewport.xml', path.join(ROOT, name)]);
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
async function waitFor(label, timeout = 30000) {
  const deadline = Date.now() + timeout;
  let xml = '';
  while (Date.now() < deadline) {
    xml = await dump();
    if (await dismissLauncherAd(xml)) continue;
    if (hasText(xml, label)) return xml;
    await sleep(400);
  }
  throw new Error(`等待超时：${label}`);
}
async function tapText(label) {
  const xml = await dump();
  const node = nodes(xml).find(item => lines(item).includes(label) && item.bounds);
  assert(node, `找不到可点击文本：${label}`);
  const [left, top, right, bottom] = node.bounds;
  await adb(['shell', 'input', 'tap', String(Math.round((left + right) / 2)), String(Math.round((top + bottom) / 2))]);
  await sleep(450);
}
async function waitAny(labels, timeout = 30000) {
  const deadline = Date.now() + timeout;
  let xml = '';
  while (Date.now() < deadline) {
    xml = await dump();
    if (await dismissLauncherAd(xml)) continue;
    if (labels.some(label => hasText(xml, label))) return xml;
    await sleep(400);
  }
  throw new Error(`等待超时：${labels.join(' / ')}`);
}
async function typeIntoEditText(index, value) {
  const xml = await dump();
  const fields = nodes(xml).filter(node => node.className === 'android.widget.EditText' && node.bounds);
  const field = fields[index];
  assert(field, `第 ${index + 1} 个输入框不存在`);
  const [left, top, right, bottom] = field.bounds;
  await adb(['shell', 'input', 'tap', String(Math.round((left + right) / 2)), String(Math.round((top + bottom) / 2))]);
  await adb(['shell', 'input', 'keyevent', '123']);
  for (let i = 0; i < 60; i++) await adb(['shell', 'input', 'keyevent', '67']);
  await adb(['shell', 'input', 'text', value]);
  await sleep(250);
}
async function logoutCurrentAccount() {
  let xml = await dump();
  if (hasText(xml, '登 录')) return;
  assert(hasText(xml, '我的'), '已登录页面找不到“我的”Tab');
  await tapText('我的');
  await scrollUntil('退出登录');
  await tapText('退出登录');
  await waitFor('确定要退出当前账号吗？');
  await tapText('退出');
  await waitFor('登 录');
}
async function prepareDeviceApiAndAdminSession() {
  await adb(['shell', 'am', 'force-stop', 'com.erp.sales.sales_app']);
  await adb(['shell', 'am', 'start', '-n', 'com.erp.sales.sales_app/.MainActivity']);
  const xml = await waitAny(['工作台', '登 录'], 35000);
  if (hasText(xml, '工作台')) await logoutCurrentAccount();
  await tapText('服务器地址');
  await waitFor('保存');
  await typeIntoEditText(0, DEVICE_API_BASE);
  await tapText('保存');
  await waitFor('登 录');
  await typeIntoEditText(0, 'admin');
  await typeIntoEditText(1, process.env.SALES_APP_E2E_ADMIN_PASSWORD || 'admin123');
  await tapText('登 录');
  const loggedIn = await waitAny(['选择登录仓库', '工作台'], 35000);
  if (hasText(loggedIn, '选择登录仓库')) {
    await tapText('联调一号仓');
    await tapText('进入工作台');
  }
  await waitFor('工作台', 35000);
  await tapText('业绩');
  await waitFor('三口径明细', 35000);
  await capture('1031-device-api-reconfigured');
}
async function launchAndOpenPerformance() {
  await adb(['shell', 'am', 'force-stop', 'com.erp.sales.sales_app']);
  await adb(['shell', 'am', 'start', '-n', 'com.erp.sales.sales_app/.MainActivity']);
  await waitFor('工作台');
  await tapText('业绩');
  await waitFor('三口径明细');
}
async function scrollUntil(label, maxSwipes = 12) {
  let xml = await dump();
  for (let i = 0; i <= maxSwipes; i++) {
    if (typeof label === 'function' ? label(xml) : label instanceof RegExp ? hasLine(xml, label) : hasText(xml, label)) return xml;
    await adb(['shell', 'input', 'swipe', '540', '1870', '540', '610', '400']);
    await sleep(500);
    xml = await dump();
  }
  throw new Error(`滚动后仍找不到：${label}`);
}
function visibleExactLine(xml, expected) {
  return nodes(xml).some(node => node.bounds && lines(node).includes(expected)
    && node.bounds[1] >= 209 && node.bounds[3] <= 2124);
}
function verifyCommon(xml, width, label) {
  for (const expected of ['我的业绩', '净销售额', '三口径明细', '订单额', '签收销售额', '退货金额', '回款金额', '应收余额']) {
    assert(hasText(xml, expected), `${label} 首屏缺少 ${expected}`);
  }
  const horizontalOutliers = nodes(xml).filter(node => node.bounds && (node.bounds[0] < 0 || node.bounds[2] > width))
    .map(node => ({ text: lines(node).join(' | ').slice(0, 160), bounds: node.bounds }));
  assert(horizontalOutliers.length === 0, `${label} 存在横向越界：${JSON.stringify(horizontalOutliers)}`);
  return horizontalOutliers;
}
function compactNumber(value) {
  const number = Number(value);
  const negative = number < 0;
  const fixed = Math.abs(number).toFixed(2);
  const [integer, decimal] = fixed.split('.');
  const grouped = integer.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const compact = decimal === '00' ? grouped : `${grouped}.${decimal}`;
  return `${negative ? '-' : ''}${compact}`;
}
const compactMoney = value => value == null ? '¥—' : `¥${compactNumber(value)}`;
const started = (await adb(['shell', 'date', '+%m-%d %H:%M:%S.000'])).trim().replaceAll('"', '');
const startedAtUtc = new Date().toISOString();
try {
  const controlLogin = await controlPost('/sales/app/login', {
    username: 'admin', password: process.env.SALES_APP_E2E_ADMIN_PASSWORD || 'admin123',
    warehouseId: 'E2E_WH_1',
  });
  const baselineSummary = await controlPost('/sales/app/performance/summary', { period: 'MONTH' }, controlLogin.token);
  assert(Number(baselineSummary.netSales) !== 0 && baselineSummary.trend?.length === 6, '隔离业绩基线为空或趋势不足六个月');
  assert(baselineSummary.overdueArBalance != null && baselineSummary.goodsTop5?.length > 0, '隔离业绩基线缺少逾期应收或商品榜');
  const highest = baselineSummary.trend.reduce((best, row) => Number(row.orderAmount) > Number(best.orderAmount) ? row : best);
  const expectedHighest = `最高 ${Number(highest.month.slice(5, 7))}月 ${compactMoney(highest.orderAmount)}`;
  const expectedAverage = `月均 ${compactMoney(baselineSummary.trend.reduce((sum, row) => sum + Number(row.orderAmount), 0) / 6)}`;
  const expectedReturn = Number(baselineSummary.returnAmount) > 0
    ? `–${compactNumber(baselineSummary.returnAmount)}`
    : compactNumber(baselineSummary.returnAmount);
  await prepareDeviceApiAndAdminSession();
  for (const item of [
    { name: 'baseline', density: 440, prefix: '1021-performance-baseline' },
    { name: 'narrow360', density: 480, prefix: '1024-performance-360dp' },
    { name: 'wide432', density: 400, prefix: '1027-performance-432dp' },
  ]) {
    await adb(['shell', 'wm', 'density', String(item.density)]);
    await launchAndOpenPerformance();
    const top = await capture(`${item.prefix}-top`);
    const outliers = verifyCommon(top, 1080, item.name);
    assert(hasText(top, compactMoney(baselineSummary.netSales)), `${item.name} 未回读当前真实净销售额`);
    assert(hasText(top, expectedReturn), `${item.name} 退货金额未按原型显示真实负向值`);
    assert(hasText(top, '签收 − 退货') && hasText(top, '已核销收款'), `${item.name} 原型口径文案不完整`);
    assert(hasText(top, `含逾期 ${compactNumber(baselineSummary.overdueArBalance)}`), `${item.name} 真实逾期应收未回读`);

    await scrollUntil(xml => {
      const node = nodes(xml).find(itemNode => lines(itemNode).some(line => /^月均 /.test(line)) && itemNode.bounds);
      return node && node.bounds[1] >= 209 && node.bounds[1] < 1100 && node.bounds[3] <= 2124;
    });
    // 大滑动在不同 density 下位移不同；月均可见后小幅回滚，确保标题也真实入镜。
    for (let adjust = 0; adjust < 4; adjust++) {
      const current = await dump();
      if (visibleExactLine(current, '近 6 个月订单额')) break;
      await adb(['shell', 'input', 'swipe', '540', '700', '540', '900', '250']);
      await sleep(500);
    }
    const trend = await capture(`${item.prefix}-trend`);
    assert(visibleExactLine(trend, '近 6 个月订单额'), `${item.name} 趋势标题未真实入镜`);
    assert(hasText(trend, expectedAverage) && hasText(trend, expectedHighest), `${item.name} 趋势区不完整`);

    await scrollUntil(xml => {
      const node = nodes(xml).find(itemNode => lines(itemNode).includes('商品 Top 5') && itemNode.bounds);
      return node && node.bounds[1] >= 209 && node.bounds[1] < 1500;
    });
    const rankings = await capture(`${item.prefix}-rankings`);
    assert(hasText(rankings, '客户 Top 5') && hasText(rankings, '商品 Top 5'), `${item.name} Top5 标题不完整`);
    assert(hasText(rankings, '联调客户一') && hasText(rankings, '联调饮用水'), `${item.name} 真实榜单数据未回读`);
    assert(nodes(rankings).some(node => lines(node).some(line => /^订单额 ¥[\d,.]+ · \d+ 单$/.test(line))), `${item.name} 客户榜金额或单数缺失`);
    assert(hasText(rankings, compactMoney(baselineSummary.goodsTop5[0].amount)), `${item.name} 商品榜金额缺少人民币符号或真实值`);

    const size = (await adb(['shell', 'wm', 'size'])).trim();
    const density = (await adb(['shell', 'wm', 'density'])).trim();
    viewports.push({
      name: item.name, overrideSize: size, overrideDensity: density,
      approximateLogicalWidthDp: Number((1080 / (item.density / 160)).toFixed(1)),
      approximateLogicalHeightDp: Number((2338 / (item.density / 160)).toFixed(1)),
      topHorizontalOutliers: outliers,
      top: `${item.prefix}-top.png`, trend: `${item.prefix}-trend.png`, rankings: `${item.prefix}-rankings.png`,
      realDataReadBack: true, businessWriteSubmitted: false,
    });
  }
  const logcat = await adb(['logcat', '-d', '-T', started]);
  const relevantLog = logcat.split(/\r?\n/).filter(line => /flutter|AndroidRuntime|RenderFlex|overflowed/i.test(line));
  const overflow = relevantLog.filter(line => /RenderFlex|overflowed|A RenderFlex overflowed/i.test(line));
  assert(overflow.length === 0, `本轮视口日志存在溢出：${overflow.join('\n')}`);
  await writeFile(path.join(ROOT, '1029-performance-viewports-logcat.log'), `${relevantLog.join('\n')}\n`);
  const result = {
    date: '2026-11-12', startedAtUtc, finishedAtUtc: new Date().toISOString(),
    device: SERIAL, applicationId: 'com.erp.sales.sales_app', deviceApiBase: DEVICE_API_BASE,
    deviceApiConfiguredThroughRealLoginPage: true, adminLoginAndWarehouseSelectionVerified: true,
    scope: '屏28基线、360dp、432dp真实设备首屏/趋势/Top5页面检查；不冒充HTML完整原型视觉对照',
    viewports, screenshots, renderOverflowLogCount: 0,
    controlHttp,
    baseline: {
      netSales: Number(baselineSummary.netSales), returnAmount: Number(baselineSummary.returnAmount),
      arBalance: Number(baselineSummary.arBalance), overdueArBalance: Number(baselineSummary.overdueArBalance),
      expectedAverage, expectedHighest,
    },
    productionOr8080Used: false, businessWriteSubmitted: false,
    fullPrototypeVisualComparisonCompleted: false, entireAppAcceptanceCompleted: false,
  };
  await writeFile(path.join(ROOT, '1029-performance-viewports-result.json'), `${JSON.stringify(result, null, 2)}\n`);
  console.log(JSON.stringify({ result: 'PASS', viewports, renderOverflowLogCount: 0, entireAppAcceptanceCompleted: false }, null, 2));
} catch (error) {
  await writeFile(path.join(ROOT, '1029-performance-viewports-error.json'), `${JSON.stringify({ date: '2026-11-12', error: error.message, viewports, screenshots }, null, 2)}\n`);
  throw error;
} finally {
  await adb(['shell', 'wm', 'density', '440']);
  await adb(['shell', 'am', 'force-stop', 'com.erp.sales.sales_app']);
  await adb(['shell', 'am', 'start', '-n', 'com.erp.sales.sales_app/.MainActivity']);
}
