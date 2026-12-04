/** PRD-35：通过真实 5174 PC 页面点击“数据修复”，不使用 SQL 改账。 */
import { spawn } from 'node:child_process';
import { writeFile } from 'node:fs/promises';
import path from 'node:path';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('仅允许显式确认的隔离环境');
}
const ROOT = 'E:/work/erp-wms-tms/development/06-testing/runtime/sales-app-e2e-20261101-g';
const FRONTEND = 'http://127.0.0.1:5174';
const PORT = 9230;
const expectedFirstMissing = process.env.SALES_APP_E2E_EXPECT_LEGACY_MISSING || '';
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const browser = spawn('C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', [
  '--headless=new', `--remote-debugging-port=${PORT}`,
  `--user-data-dir=${ROOT}/edge-customer-account-repair-profile`,
  '--no-first-run', '--no-default-browser-check', '--disable-extensions',
  '--window-size=1440,1000', `${FRONTEND}/login`,
], { stdio: 'ignore' });
let ws;
let sequence = 0;
const pending = new Map();
const browserErrors = [];
const confirmDialogs = [];
const repairNetwork = [];
const requestMethods = new Map();
function send(method, params = {}) {
  return new Promise((resolve, reject) => {
    const id = ++sequence;
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
}
async function evaluate(expression) {
  const result = await send('Runtime.evaluate', {
    expression, awaitPromise: true, returnByValue: true, userGesture: true,
  });
  if (result.exceptionDetails) {
    throw new Error(result.exceptionDetails.exception?.description || result.exceptionDetails.text || '页面脚本执行失败');
  }
  return result.result?.value;
}
async function waitFor(expression, label, timeout = 30000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    try { if (await evaluate(expression)) return; } catch {}
    await sleep(150);
  }
  throw new Error(`等待超时：${label}; 页面=${(await evaluate('document.body.innerText')).slice(0, 2500)}`);
}
async function screenshot(name) {
  const result = await send('Page.captureScreenshot', { format: 'png', fromSurface: true });
  await writeFile(path.join(ROOT, 'screenshots', name), Buffer.from(result.data, 'base64'));
}
async function login() {
  const credentials = { username: 'admin', password: process.env.SALES_APP_E2E_PASSWORD || 'admin123' };
  const result = await evaluate(`(async () => {
    localStorage.removeItem('erp-token');
    const response = await fetch('/api/auth/login', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(${JSON.stringify(credentials)}),
    });
    const payload = await response.json();
    if (response.ok && payload.code === '0' && payload.data?.token) {
      localStorage.setItem('erp-token', payload.data.token);
    }
    return { httpStatus: response.status, code: payload.code, loggedIn: !!localStorage.getItem('erp-token') };
  })()`);
  if (result.httpStatus !== 200 || result.code !== '0' || !result.loggedIn) {
    throw new Error(`隔离 PC 登录失败：${JSON.stringify(result)}`);
  }
}
async function clickRepair(round) {
  const clicked = await evaluate(`(() => {
    const button = [...document.querySelectorAll('button')].find(item =>
      item.innerText.trim() === '数据修复' && !item.disabled);
    if (!button) return false;
    button.click();
    return true;
  })()`);
  if (!clicked) throw new Error('客户账户页面未找到可点击的“数据修复”按钮');
  await waitFor(`window.__repairResponses?.length >= ${round}`, `第 ${round} 次修复响应`);
  await waitFor(`document.body.innerText.includes('修复完成') && !document.body.innerText.includes('修复中…')`,
    `第 ${round} 次修复完成反馈`);
}
async function feedback() {
  return evaluate(`(() => {
    const texts = [...document.querySelectorAll('div')].map(el => el.innerText?.trim())
      .filter(text => text && text.startsWith('修复完成：'));
    return texts.sort((a, b) => a.length - b.length)[0] || '';
  })()`);
}

try {
  let page;
  const deadline = Date.now() + 20000;
  while (Date.now() < deadline && !page) {
    try {
      const pages = await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json();
      page = pages.find(item => item.type === 'page');
    } catch {}
    if (!page) await sleep(150);
  }
  if (!page) throw new Error('Edge CDP 页面未就绪');
  ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true });
    ws.addEventListener('error', reject, { once: true });
  });
  ws.addEventListener('message', event => {
    const message = JSON.parse(event.data);
    if (message.id) {
      const item = pending.get(message.id);
      if (!item) return;
      pending.delete(message.id);
      if (message.error) item.reject(new Error(JSON.stringify(message.error)));
      else item.resolve(message.result);
      return;
    }
    if (message.method === 'Runtime.exceptionThrown') {
      browserErrors.push(message.params.exceptionDetails?.exception?.description
        || message.params.exceptionDetails?.text || 'Runtime exception');
    }
    if (message.method === 'Page.javascriptDialogOpening') {
      confirmDialogs.push({ type: message.params.type, message: message.params.message });
      send('Page.handleJavaScriptDialog', { accept: true }).catch(() => {});
    }
    if (message.method === 'Network.requestWillBeSent') {
      const { requestId, request } = message.params;
      if (request.url.includes('/api/finance/customer-account/repair')) requestMethods.set(requestId, request.method);
    }
    if (message.method === 'Network.responseReceived') {
      const { requestId, response } = message.params;
      if (response.url.includes('/api/finance/customer-account/repair')) {
        repairNetwork.push({
          method: requestMethods.get(requestId) || '', path: new URL(response.url).pathname,
          httpStatus: response.status,
        });
      }
    }
  });
  await send('Page.enable');
  await send('Runtime.enable');
  await send('Network.enable');
  await send('Page.navigate', { url: `${FRONTEND}/login` });
  await waitFor(`location.origin === ${JSON.stringify(FRONTEND)} && document.readyState !== 'loading'`, '隔离登录页');
  await login();
  await send('Page.navigate', { url: `${FRONTEND}/finance/customer-account` });
  await waitFor(`document.body.innerText.includes('客户账户') && [...document.querySelectorAll('button')]
    .some(button => button.innerText.trim() === '数据修复')`, '客户账户页面');
  await evaluate(`(() => {
    window.__repairResponses = [];
    const originalFetch = window.fetch;
    window.fetch = async function(...args) {
      const response = await originalFetch.apply(this, args);
      if (String(args[0] || '').includes('/finance/customer-account/repair')) {
        const payload = await response.clone().json();
        window.__repairResponses.push({
          httpStatus: response.status, code: payload.code, message: payload.message || '', data: payload.data,
        });
      }
      return response;
    };
    return true;
  })()`);
  await screenshot('1004a-customer-account-before-repair.png');

  await clickRepair(1);
  const firstFeedback = await feedback();
  await screenshot('1004b-customer-account-after-first-repair.png');
  const first = await evaluate('window.__repairResponses[0]');
  if (first.httpStatus !== 200 || first.code !== '0') throw new Error(`第一次修复失败：${JSON.stringify(first)}`);
  if (expectedFirstMissing && Number(first.data?.missingForming) !== Number(expectedFirstMissing)) {
    throw new Error(`第一次补缺形成流水应为 ${expectedFirstMissing}，实际 ${first.data?.missingForming}`);
  }

  await clickRepair(2);
  const secondFeedback = await feedback();
  await screenshot('1004c-customer-account-after-second-repair.png');
  const second = await evaluate('window.__repairResponses[1]');
  if (second.httpStatus !== 200 || second.code !== '0') throw new Error(`第二次修复失败：${JSON.stringify(second)}`);
  if (Number(second.data?.missingForming) !== 0 || Number(second.data?.missingSettle) !== 0) {
    throw new Error(`第二次修复必须零补缺：${JSON.stringify(second)}`);
  }
  if (confirmDialogs.length !== 2 || confirmDialogs.some(dialog => dialog.type !== 'confirm')) {
    throw new Error(`原生确认弹窗次数异常：${JSON.stringify(confirmDialogs)}`);
  }
  if (repairNetwork.length !== 2 || repairNetwork.some(event => event.httpStatus !== 200)) {
    throw new Error(`修复网络请求异常：${JSON.stringify(repairNetwork)}`);
  }
  if (browserErrors.length) throw new Error(`浏览器运行错误：${browserErrors.join(' | ')}`);

  const output = {
    date: '2026-11-12',
    environment: 'real headless Edge -> 5174 frontend -> 18084 isolated backend -> g isolated H2',
    repairActionsDrivenThroughRealPcUi: true,
    nativeConfirmAcceptedThroughCdp: true,
    directSqlBusinessMutationUsed: false,
    productionOr8080Used: false,
    firstFeedback, secondFeedback,
    repairResponses: [first, second], repairNetwork, confirmDialogs, browserErrors,
    screenshots: [
      '1004a-customer-account-before-repair.png',
      '1004b-customer-account-after-first-repair.png',
      '1004c-customer-account-after-second-repair.png',
    ],
  };
  await writeFile(path.join(ROOT, '1004-customer-account-pc-repair.json'), `${JSON.stringify(output, null, 2)}\n`);
  console.log(JSON.stringify({ result: 'PASS', first, second, repairNetwork, confirmDialogs }, null, 2));
} finally {
  if (ws && ws.readyState === WebSocket.OPEN) {
    try { await send('Browser.close'); } catch {}
    ws.close();
  }
  if (!browser.killed) browser.kill();
}
