import { spawn } from 'node:child_process';
import { writeFile } from 'node:fs/promises';
import path from 'node:path';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') throw new Error('SALES_APP_E2E_ISOLATED=YES is required');
const ROOT = 'E:/work/erp-wms-tms/development/06-testing/runtime/sales-app-e2e-20261101-g';
const RESULT_NO = process.env.SALES_APP_LAYOUT_RESULT_NO || '586';
const PHASE = process.env.SALES_APP_LAYOUT_PHASE || 'before';
const PORT = 9229;
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const browser = spawn('C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', [
  '--headless=new', `--remote-debugging-port=${PORT}`,
  `--user-data-dir=${ROOT}/edge-receipt-proof-profile`,
  '--no-first-run', '--no-default-browser-check', '--disable-extensions',
  '--window-size=390,844', 'http://127.0.0.1:5174/login',
], { stdio: 'ignore' });
let ws;
let id = 0;
const pending = new Map();
const errors = [];
function send(method, params = {}) {
  return new Promise((resolve, reject) => {
    const callId = ++id;
    pending.set(callId, { resolve, reject });
    ws.send(JSON.stringify({ id: callId, method, params }));
  });
}
async function evaluate(expression) {
  const result = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture: true });
  if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description || result.exceptionDetails.text);
  return result.result?.value;
}
async function waitFor(expression, label, timeout = 20000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    try { if (await evaluate(expression)) return; } catch {}
    await sleep(150);
  }
  throw new Error(`等待超时：${label}; ${(await evaluate('document.body.innerText')).slice(0, 1800)}`);
}
try {
  let pages;
  for (let i = 0; i < 60; i++) {
    try { pages = await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json(); if (pages.some(p => p.type === 'page')) break; } catch {}
    await sleep(200);
  }
  const page = pages?.find(p => p.type === 'page');
  if (!page) throw new Error('CDP page unavailable');
  ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { ws.addEventListener('open', resolve, { once: true }); ws.addEventListener('error', reject, { once: true }); });
  ws.addEventListener('message', event => {
    const message = JSON.parse(event.data);
    if (message.id && pending.has(message.id)) {
      const task = pending.get(message.id); pending.delete(message.id);
      if (message.error) task.reject(new Error(message.error.message)); else task.resolve(message.result);
    } else if (message.method === 'Runtime.exceptionThrown') {
      errors.push(message.params.exceptionDetails?.exception?.description || message.params.exceptionDetails?.text);
    }
  });
  await send('Page.enable'); await send('Runtime.enable');
  await send('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 1, mobile: false });
  await send('Page.navigate', { url: 'http://127.0.0.1:5174/finance/sales-receipt-confirm' });
  await waitFor("!!document.querySelector('.login-submit') || document.body.innerText.includes('SK202611100001')", '登录页或目标收款页');
  if (await evaluate("!!document.querySelector('.login-submit')")) {
    await evaluate("document.querySelector('.login-submit').click(); true");
    await waitFor("location.pathname !== '/login'", '真实管理员登录');
    await send('Page.navigate', { url: 'http://127.0.0.1:5174/finance/sales-receipt-confirm' });
  }
  await waitFor("document.body.innerText.includes('SK202611100001')", '目标收款行');
  await sleep(400);
  const diagnostic = await evaluate(`(() => {
    const describe = el => {
      const r = el.getBoundingClientRect(); const s = getComputedStyle(el);
      return {
        tag: el.tagName, id: el.id, class: typeof el.className === 'string' ? el.className.slice(0, 180) : '',
        text: (el.innerText || el.value || '').trim().replace(/\\s+/g, ' ').slice(0, 100),
        left: r.left, right: r.right, width: r.width,
        scrollWidth: el.scrollWidth, clientWidth: el.clientWidth,
        display: s.display, position: s.position, minWidth: s.minWidth,
        overflowX: s.overflowX, whiteSpace: s.whiteSpace,
        insideScroll: !!el.closest('.scroll'),
      };
    };
    const elements = [...document.querySelectorAll('body *')].filter(el => {
      const r = el.getBoundingClientRect(); const s = getComputedStyle(el);
      return s.display !== 'none' && s.visibility !== 'hidden' && r.width > 0 && r.height > 0;
    });
    const outside = elements.filter(el => !el.closest('.scroll')).filter(el => {
      const r = el.getBoundingClientRect(); return r.right > innerWidth + 0.5 || r.left < -0.5;
    }).map(describe).sort((a, b) => b.right - a.right).slice(0, 120);
    const selectors = ['#app', '.shell', '.top', '.brand', '.mark', '.hamb', '.tab-bar-top', '.tab-bar-top .tab', '.topbtn', '.user-menu-wrap', '.user', '.side', '.main', '.content', '.module-page', '.module-list', '.page-ops', '.query-inline', '.tips-inline', '.tablebox', '.toolbar', '.tablebox .scroll', '.pager', '.pagination'];
    const containers = {};
    for (const selector of selectors) containers[selector] = [...document.querySelectorAll(selector)].map(describe);
    return {
      viewportWidth: innerWidth, rootScrollWidth: document.documentElement.scrollWidth,
      bodyScrollWidth: document.body.scrollWidth, outside, containers,
    };
  })()`);
  const shot = await send('Page.captureScreenshot', { format: 'png', fromSurface: true });
  await writeFile(path.join(ROOT, 'screenshots', `${RESULT_NO}-pc-receipt-narrow-underlying-${PHASE}.png`), Buffer.from(shot.data, 'base64'));
  const result = { date: '2026-11-12', phase: PHASE, readOnly: true, businessMutationUsed: false, productionOr8080Used: false, diagnostic, browserErrors: errors };
  await writeFile(path.join(ROOT, `${RESULT_NO}-pc-receipt-narrow-overflow-diagnostic.json`), JSON.stringify(result, null, 2));
  console.log(JSON.stringify({ viewportWidth: diagnostic.viewportWidth, rootScrollWidth: diagnostic.rootScrollWidth, outsideCount: diagnostic.outside.length, browserErrors: errors }));
} finally {
  try { ws?.close(); } catch {}
  browser.kill();
}
