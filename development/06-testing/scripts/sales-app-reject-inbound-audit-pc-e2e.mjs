import { spawn } from 'node:child_process';
import { writeFile } from 'node:fs/promises';
import path from 'node:path';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('仅允许显式确认的隔离环境：SALES_APP_E2E_ISOLATED=YES');
}
const ROOT = 'E:/work/erp-wms-tms/development/06-testing/runtime/sales-app-e2e-20261101-g';
const FRONTEND = 'http://127.0.0.1:5174';
const PORT = 9229;
const TARGETS = ['JSRK202611120001', 'JSRK202611120002'];
const probeOnly = process.env.REJECT_AUDIT_PROBE_ONLY === 'YES';
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const browser = spawn('C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', [
  '--headless=new', `--remote-debugging-port=${PORT}`,
  `--user-data-dir=${ROOT}/edge-reject-audit-profile`,
  '--no-first-run', '--no-default-browser-check', '--disable-extensions',
  '--window-size=1440,1000', `${FRONTEND}/login`,
], { stdio: 'ignore' });
let ws;
let sequence = 0;
const pending = new Map();
const browserErrors = [];
const auditResponses = [];
const requestMethods = new Map();
const auditDialogs = [];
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
async function waitFor(expression, label, timeout = 25000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    try { if (await evaluate(expression)) return; } catch {}
    await sleep(150);
  }
  throw new Error(`等待超时：${label}; 页面=${(await evaluate('document.body.innerText')).slice(0, 3500)}`);
}
async function screenshot(name) {
  const result = await send('Page.captureScreenshot', { format: 'png', fromSurface: true });
  await writeFile(path.join(ROOT, 'screenshots', name), Buffer.from(result.data, 'base64'));
}
async function login() {
  const credentials = {
    username: 'admin',
    password: process.env.SALES_APP_E2E_PASSWORD || 'admin123',
  };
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
async function openList() {
  await send('Page.navigate', { url: `${FRONTEND}/reject-inbound` });
  await waitFor(`document.body.innerText.includes('拒收入库单') && document.querySelectorAll('tr').length > 1`, '拒收入库列表');
  await waitFor(`document.body.innerText.includes(${JSON.stringify(TARGETS[0])}) && document.body.innerText.includes(${JSON.stringify(TARGETS[1])})`, '两张目标拒收入库单');
}
async function rowProbe(inboundNo) {
  return evaluate(`(() => {
    const rows = [...document.querySelectorAll('tr')].filter(row => row.innerText.includes(${JSON.stringify(inboundNo)}));
    return rows.map((row, index) => ({
      index,
      text: row.innerText,
      buttons: [...row.querySelectorAll('button')].map((button, buttonIndex) => ({
        buttonIndex,
        text: button.innerText,
        ariaLabel: button.getAttribute('aria-label'),
        disabled: button.disabled,
      })),
      links: [...row.querySelectorAll('a')].map(link => ({ text: link.innerText, href: link.getAttribute('href') })),
      clickableClassNames: [...row.querySelectorAll('[class]')].filter(el => /link|click|btn/.test(el.className)).map(el => ({ tag: el.tagName, className: el.className, text: el.innerText?.slice(0, 100) })).slice(0, 20),
    }));
  })()`);
}
async function clickRowAction(inboundNo, action) {
  const clicked = await evaluate(`(() => {
    const row = [...document.querySelectorAll('tr')].find(item => item.innerText.includes(${JSON.stringify(inboundNo)}));
    if (!row) return false;
    const button = [...row.querySelectorAll('button')].find(item => item.innerText.trim() === ${JSON.stringify(action)});
    if (!button || button.disabled) return false;
    button.click();
    return true;
  })()`);
  if (!clicked) throw new Error(`${inboundNo} 列表未找到可点击的「${action}」`);
}
async function waitDrawer(inboundNo, status) {
  await waitFor(`(() => {
    const mask = document.querySelector('.reject-drawer-mask');
    const box = document.querySelector('.reject-drawer-box');
    return mask && getComputedStyle(mask).display !== 'none' && box
      && box.innerText.includes(${JSON.stringify(inboundNo)})
      && box.innerText.includes(${JSON.stringify(status)});
  })()`, `${inboundNo} ${status} 抽屉`);
}
async function clickDrawerButton(label) {
  const clicked = await evaluate(`(() => {
    const box = document.querySelector('.reject-drawer-box');
    if (!box) return false;
    const button = [...box.querySelectorAll('button')].find(item => item.innerText.trim() === ${JSON.stringify(label)});
    if (!button || button.disabled) return false;
    button.click();
    return true;
  })()`);
  if (!clicked) throw new Error(`抽屉未找到可点击的「${label}」`);
}
async function duplicateAudit(inboundNo) {
  return evaluate(`(async () => {
    const response = await fetch('/api/sales/reject-inbound/audit', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: 'Bearer ' + localStorage.getItem('erp-token'),
      },
      body: JSON.stringify({ bizId: ${JSON.stringify(inboundNo)} }),
    });
    const payload = await response.json();
    return {
      inboundNo: ${JSON.stringify(inboundNo)},
      httpStatus: response.status,
      code: payload.code || '',
      message: payload.message || '',
    };
  })()`);
}

try {
  let page;
  const deadline = Date.now() + 20000;
  while (Date.now() < deadline && !page) {
    try {
      const pages = await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json();
      page = pages.find((item) => item.type === 'page');
    } catch {}
    if (!page) await sleep(150);
  }
  if (!page) throw new Error('Edge CDP 页面未就绪');
  ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true });
    ws.addEventListener('error', reject, { once: true });
  });
  ws.addEventListener('message', (event) => {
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
      browserErrors.push(message.params.exceptionDetails?.exception?.description || message.params.exceptionDetails?.text || 'Runtime exception');
    }
    if (message.method === 'Page.javascriptDialogOpening') {
      auditDialogs.push({ type: message.params.type, message: message.params.message });
      send('Page.handleJavaScriptDialog', { accept: true }).catch(() => {});
    }
    if (message.method === 'Network.requestWillBeSent') {
      const { requestId, request } = message.params;
      if (request.url.includes('/api/sales/reject-inbound/audit')) requestMethods.set(requestId, request.method);
    }
    if (message.method === 'Network.responseReceived') {
      const { requestId, response } = message.params;
      if (response.url.includes('/api/sales/reject-inbound/audit')) {
        auditResponses.push({
          method: requestMethods.get(requestId) || '',
          path: new URL(response.url).pathname,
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
  await openList();
  const beforeRows = {};
  for (const target of TARGETS) beforeRows[target] = await rowProbe(target);
  await screenshot('953-reject-audit-list-before.png');
  await writeFile(path.join(ROOT, '953-reject-audit-list-before.json'), `${JSON.stringify({ beforeRows, probeOnly }, null, 2)}\n`);
  console.log(JSON.stringify({ beforeRows, probeOnly, auditResponses, browserErrors }, null, 2));
  if (probeOnly) {
    await send('Browser.close');
    ws.close();
    process.exit(0);
  }

  const afterRows = {};
  for (let index = 0; index < TARGETS.length; index++) {
    const target = TARGETS[index];
    await clickRowAction(target, '审核');
    await waitDrawer(target, '待审核');
    await waitFor(`[...document.querySelectorAll('.reject-drawer-box button')].some(button => button.innerText.trim() === '审核入库' && !button.disabled)`, `${target} 审核入库按钮`);
    await screenshot(index === 0 ? '954-reject-partial-audit-confirm.png' : '956-reject-full-audit-confirm.png');
    await clickDrawerButton('审核入库');
    await waitFor(`(() => {
      const row = [...document.querySelectorAll('tr')].find(item => item.innerText.includes(${JSON.stringify(target)}));
      const mask = document.querySelector('.reject-drawer-mask');
      return row && row.innerText.includes('已审核') && row.innerText.includes('已入库')
        && (!mask || getComputedStyle(mask).display === 'none');
    })()`, `${target} 审核后列表已审核/已入库`, 30000);
    afterRows[target] = await rowProbe(target);
    await screenshot(index === 0 ? '955-reject-partial-audit-success.png' : '957-reject-full-audit-success.png');
  }

  const duplicateAudits = [];
  for (const target of TARGETS) {
    const duplicate = await duplicateAudit(target);
    duplicateAudits.push(duplicate);
    if (duplicate.httpStatus !== 400 || !duplicate.message.includes('仅待审核的拒收入库单可审核')) {
      throw new Error(`${target} 重复审核未被正确拒绝：${JSON.stringify(duplicate)}`);
    }
  }

  for (let index = 0; index < TARGETS.length; index++) {
    const target = TARGETS[index];
    await clickRowAction(target, '查看');
    await waitDrawer(target, '已审核');
    const hasAuditButton = await evaluate(`[...document.querySelectorAll('.reject-drawer-box button')].some(button => button.innerText.trim() === '审核入库')`);
    if (hasAuditButton) throw new Error(`${target} 已审核只读详情仍显示审核入库`);
    await screenshot(index === 0 ? '958-reject-partial-approved-detail.png' : '959-reject-full-approved-detail.png');
    await clickDrawerButton('关闭');
    await waitFor(`(() => {
      const mask = document.querySelector('.reject-drawer-mask');
      return !mask || getComputedStyle(mask).display === 'none';
    })()`, `${target} 关闭详情`);
  }

  const successfulAudits = auditResponses.filter((event) => event.httpStatus === 200);
  const rejectedDuplicateEvents = auditResponses.filter((event) => event.httpStatus === 400);
  if (successfulAudits.length !== 2 || rejectedDuplicateEvents.length !== 2) {
    throw new Error(`审核请求次数异常：${JSON.stringify(auditResponses)}`);
  }
  if (auditDialogs.length !== 2 || auditDialogs.some((dialog) => dialog.type !== 'confirm')) {
    throw new Error(`原生确认弹窗次数异常：${JSON.stringify(auditDialogs)}`);
  }
  if (browserErrors.length) throw new Error(`浏览器运行错误：${browserErrors.join(' | ')}`);

  const output = {
    date: '2026-11-12',
    environment: 'real headless Edge -> 5174 frontend -> 18084 isolated backend -> g isolated H2',
    mainAuditActionsDrivenThroughRealPcUi: true,
    nativeConfirmAcceptedThroughCdp: true,
    directSqlBusinessMutationUsed: false,
    productionOr8080Used: false,
    beforeRows,
    afterRows,
    auditResponses,
    duplicateAudits,
    auditDialogs,
    browserErrors,
    screenshots: [
      '953-reject-audit-list-before.png',
      '954-reject-partial-audit-confirm.png', '955-reject-partial-audit-success.png',
      '956-reject-full-audit-confirm.png', '957-reject-full-audit-success.png',
      '958-reject-partial-approved-detail.png', '959-reject-full-approved-detail.png',
    ],
  };
  await writeFile(path.join(ROOT, '960-reject-audit-pc-result.json'), `${JSON.stringify(output, null, 2)}\n`);
  console.log(JSON.stringify({
    result: 'PASS',
    successfulAudits: successfulAudits.length,
    duplicateAudits,
    auditResponses,
    nativeConfirmCount: auditDialogs.length,
    browserErrors,
  }, null, 2));
} finally {
  if (ws && ws.readyState === WebSocket.OPEN) {
    try { await send('Browser.close'); } catch {}
    ws.close();
  }
  if (!browser.killed) browser.kill();
}
