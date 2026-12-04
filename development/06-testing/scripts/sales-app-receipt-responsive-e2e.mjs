import { spawn } from 'node:child_process';
import { writeFile } from 'node:fs/promises';
import path from 'node:path';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') throw new Error('SALES_APP_E2E_ISOLATED=YES is required');
const ROOT = 'E:/work/erp-wms-tms/development/06-testing/runtime/sales-app-e2e-20261101-g';
const BASE = 'http://127.0.0.1:5174';
const PORT = 9230;
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const browser = spawn('C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', [
  '--headless=new', `--remote-debugging-port=${PORT}`,
  `--user-data-dir=${ROOT}/edge-receipt-proof-profile`,
  '--no-first-run', '--no-default-browser-check', '--disable-extensions',
  '--window-size=390,844', `${BASE}/login`,
], { stdio: 'ignore' });
let ws;
let id = 0;
const pending = new Map();
const browserErrors = [];
const requests = [];
const checks = {};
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
function assert(condition, message) {
  if (!condition) throw new Error(message);
}
async function screenshot(name) {
  const shot = await send('Page.captureScreenshot', { format: 'png', fromSurface: true });
  await writeFile(path.join(ROOT, 'screenshots', name), Buffer.from(shot.data, 'base64'));
}
async function measureViewport(width) {
  await send('Emulation.setDeviceMetricsOverride', { width, height: 844, deviceScaleFactor: 1, mobile: false });
  await waitFor(`document.querySelector('.shell')?.classList.contains('menu-collapsed') === ${width <= 768}`, `${width}px 导航响应状态`);
  await sleep(300);
  return evaluate(`(() => {
    const rect = selector => {
      const el = document.querySelector(selector); if (!el) return null;
      const r = el.getBoundingClientRect(); const s = getComputedStyle(el);
      return { left: r.left, right: r.right, width: r.width, top: r.top, bottom: r.bottom, display: s.display };
    };
    const selectors = ['.hamb', '.tab-bar-top', '.topbtn', '.user-menu-wrap'];
    const controls = Object.fromEntries(selectors.map(selector => [selector, rect(selector)]));
    const outside = [...document.querySelectorAll('body *')].filter(el => {
      if (el.closest('.scroll')) return false;
      const r = el.getBoundingClientRect(); const s = getComputedStyle(el);
      return s.display !== 'none' && s.visibility !== 'hidden' && r.width > 0 && r.height > 0
        && (r.right > innerWidth + 0.5 || r.left < -0.5);
    }).map(el => ({ tag: el.tagName, class: typeof el.className === 'string' ? el.className.slice(0, 100) : '', text: (el.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 80), right: el.getBoundingClientRect().right })).slice(0, 30);
    const pager = document.querySelector('.pager');
    return {
      viewportWidth: innerWidth, rootScrollWidth: document.documentElement.scrollWidth,
      bodyScrollWidth: document.body.scrollWidth, collapsed: document.querySelector('.shell')?.classList.contains('menu-collapsed'),
      main: rect('.main'), side: rect('.side'), controls, outside,
      pager: pager ? { clientHeight: pager.clientHeight, scrollHeight: pager.scrollHeight, clientWidth: pager.clientWidth, scrollWidth: pager.scrollWidth } : null,
    };
  })()`);
}
function verifyViewport(viewport, width) {
  assert(viewport.viewportWidth === width, `${width}px 视口设置失败`);
  assert(viewport.rootScrollWidth <= width && viewport.bodyScrollWidth <= width, `${width}px 存在根级横向溢出`);
  assert(viewport.outside.length === 0, `${width}px 存在非表格视口外元素：${JSON.stringify(viewport.outside)}`);
  assert(viewport.collapsed === (width <= 768), `${width}px 侧栏默认状态错误`);
  for (const [selector, r] of Object.entries(viewport.controls)) {
    assert(r && r.display !== 'none' && r.width > 0, `${width}px ${selector} 不可见`);
    assert(r.left >= -0.5 && r.right <= width + 0.5, `${width}px ${selector} 被挤出视口`);
  }
  assert(Math.abs(viewport.main.width - (width <= 768 ? width : width - 224)) < 1, `${width}px 主内容宽度错误`);
  if (width <= 520 && viewport.pager) {
    assert(viewport.pager.scrollWidth <= viewport.pager.clientWidth + 1, `${width}px 分页区横向裁切`);
    assert(viewport.pager.scrollHeight <= viewport.pager.clientHeight + 1, `${width}px 分页区纵向裁切`);
  }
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
      browserErrors.push(message.params.exceptionDetails?.exception?.description || message.params.exceptionDetails?.text);
    } else if (message.method === 'Network.requestWillBeSent') {
      const { method, url } = message.params.request;
      try { const parsed = new URL(url); if (parsed.origin === new URL(BASE).origin) requests.push({ method, path: parsed.pathname }); } catch {}
    }
  });
  await send('Page.enable'); await send('Runtime.enable'); await send('Network.enable');
  await send('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 1, mobile: false });
  await send('Page.navigate', { url: `${BASE}/finance/sales-receipt-confirm` });
  await waitFor("!!document.querySelector('.login-submit') || document.body.innerText.includes('SK202611100001')", '登录页或目标收款页');
  if (await evaluate("!!document.querySelector('.login-submit')")) {
    await evaluate("document.querySelector('.login-submit').click(); true");
    await waitFor("location.pathname !== '/login'", '真实管理员登录');
    await send('Page.navigate', { url: `${BASE}/finance/sales-receipt-confirm` });
  }
  await waitFor("document.body.innerText.includes('SK202611100001') && !!document.querySelector('.receipt-confirm-grid') === false", '目标收款行');
  await sleep(500);
  const targetRowBefore = await evaluate(`[...document.querySelectorAll('.tablebox tbody tr')].find(row => row.innerText.includes('SK202611100001'))?.innerText || ''`);
  assert(targetRowBefore.includes('待审核'), '目标收款不再是待审核，停止只读视觉复验');

  const viewports = [];
  const narrow = await measureViewport(390); verifyViewport(narrow, 390); viewports.push(narrow);
  await screenshot('588-pc-receipt-responsive-390.png');

  await evaluate("document.querySelector('.hamb').click(); true");
  await waitFor("getComputedStyle(document.querySelector('.side')).display !== 'none' && !!document.querySelector('.side-backdrop')", '窄屏导航抽屉展开');
  const drawer = await evaluate(`(() => {
    const side = document.querySelector('.side').getBoundingClientRect();
    const main = document.querySelector('.main').getBoundingClientRect();
    return { sideLeft: side.left, sideRight: side.right, sideWidth: side.width, mainWidth: main.width,
      backdrop: !!document.querySelector('.side-backdrop'), rootScrollWidth: document.documentElement.scrollWidth };
  })()`);
  assert(drawer.sideWidth > 200 && drawer.sideWidth <= 280 && drawer.sideLeft === 0, '窄屏导航抽屉尺寸错误');
  assert(drawer.mainWidth === 390 && drawer.rootScrollWidth === 390 && drawer.backdrop, '导航抽屉仍挤压主内容或产生根溢出');
  checks.narrowNavigationDrawerOpensWithoutShrinkingMain = true;
  await screenshot('589-pc-receipt-responsive-navigation-drawer.png');
  await evaluate("document.querySelector('.side-backdrop').click(); true");
  await waitFor("getComputedStyle(document.querySelector('.side')).display === 'none'", '遮罩收起导航');
  checks.narrowNavigationBackdropCloses = true;

  await evaluate("document.querySelector('.user').click(); true");
  await waitFor("!!document.querySelector('.user-dropdown')", '账户菜单展开');
  const accountMenu = await evaluate(`(() => { const r = document.querySelector('.user-dropdown').getBoundingClientRect(); return { left: r.left, right: r.right, text: document.querySelector('.user-dropdown').innerText }; })()`);
  assert(accountMenu.left >= 0 && accountMenu.right <= 390 && accountMenu.text.includes('个人中心') && accountMenu.text.includes('退出登录'), '窄屏账户菜单不完整或越界');
  checks.narrowAccountMenuRemainsUsable = true;
  await evaluate("document.querySelector('.user').click(); true");
  await waitFor("!document.querySelector('.user-dropdown')", '账户菜单关闭');

  const opened = await evaluate(`(() => {
    const row = [...document.querySelectorAll('.tablebox tbody tr')].find(item => item.innerText.includes('SK202611100001'));
    const button = row ? [...row.querySelectorAll('button')].find(item => item.innerText.trim() === '确认到账') : null;
    if (!button) return false; button.click(); return true;
  })()`);
  assert(opened, '目标收款行没有确认到账入口');
  await waitFor("document.querySelectorAll('.receipt-confirm-grid input').length === 4 && !document.body.innerText.includes('正在核对收款单状态')", '确认弹层详情加载');
  const modal = await evaluate(`(() => {
    const box = document.querySelector('.receipt-confirm-grid')?.closest('.modal-lite-box');
    const grid = document.querySelector('.receipt-confirm-grid');
    if (!box || !grid) return null;
    const br = box.getBoundingClientRect();
    const fields = [...grid.querySelectorAll('.fi')].map(el => { const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width }; });
    return { boxLeft: br.left, boxRight: br.right, viewportWidth: innerWidth, rootScrollWidth: document.documentElement.scrollWidth,
      columns: getComputedStyle(grid).gridTemplateColumns, fields,
      inputs: [...grid.querySelectorAll('.fi')].map(el => ({ label: el.querySelector('label')?.innerText || '', value: el.querySelector('input')?.value || '' })),
      text: box.innerText };
  })()`);
  assert(modal && modal.text.includes('SK202611100001') && modal.inputs.some(input => input.label === '收款金额' && input.value === '6.00'), '确认弹层未回读目标单详情');
  assert(modal.boxLeft >= 0 && modal.boxRight <= 390 && modal.rootScrollWidth === 390, '确认弹层或根页面横向越界');
  assert(modal.fields.length === 4 && modal.fields.every(field => field.left >= modal.boxLeft && field.right <= modal.boxRight), '确认弹层字段被挤出');
  assert(new Set(modal.fields.map(field => Math.round(field.top))).size === 4, '390px 确认弹层不是单列布局');
  checks.receiptConfirmDialogSingleColumnAndDetailReadBack = true;
  await screenshot('590-pc-receipt-responsive-confirm-dialog.png');
  await evaluate(`(() => { const foot = document.querySelector('.receipt-confirm-grid').closest('.modal-lite-box').querySelector('.modal-lite-foot'); [...foot.querySelectorAll('button')].find(button => button.innerText.trim() === '取消').click(); return true; })()`);
  await waitFor("!document.querySelector('.receipt-confirm-grid')", '取消并关闭确认弹层');
  checks.receiptConfirmDialogCancelledWithoutSubmission = true;

  for (const [width, file] of [[768, '591-pc-receipt-responsive-768.png'], [1024, '592-pc-receipt-responsive-1024.png'], [1440, '593-pc-receipt-responsive-1440.png']]) {
    const viewport = await measureViewport(width); verifyViewport(viewport, width); viewports.push(viewport);
    await screenshot(file);
  }
  const forbidden = requests.filter(request => request.path.endsWith('/finance/sales-handover/receipt/confirm') || request.path.endsWith('/finance/sales-handover/receipt/cancel'));
  assert(forbidden.length === 0, `视觉复验发送了业务写请求：${JSON.stringify(forbidden)}`);
  assert(browserErrors.length === 0, `浏览器异常：${browserErrors.join('; ')}`);
  checks.noReceiptConfirmationOrCancellationRequestSent = true;
  checks.allFourViewportsHaveNoRootOverflow = true;
  const result = {
    date: '2026-11-12', readOnlyBusinessVerification: true, businessMutationUsed: false,
    productionOr8080Used: false, baseUrl: BASE, targetReceiptNo: 'SK202611100001',
    targetRemainedPendingBeforeDialog: true, confirmationOrCancellationRequestCount: forbidden.length,
    checks, viewports, receiptDialog: modal, browserErrors,
    screenshots: ['588-pc-receipt-responsive-390.png', '589-pc-receipt-responsive-navigation-drawer.png', '590-pc-receipt-responsive-confirm-dialog.png', '591-pc-receipt-responsive-768.png', '592-pc-receipt-responsive-1024.png', '593-pc-receipt-responsive-1440.png'],
  };
  await writeFile(path.join(ROOT, '588-pc-receipt-responsive-result.json'), JSON.stringify(result, null, 2));
  console.log(JSON.stringify({ result: 'PASS', checks, viewportWidths: viewports.map(item => [item.viewportWidth, item.rootScrollWidth]), confirmationOrCancellationRequestCount: forbidden.length, browserErrors }));
} catch (error) {
  await writeFile(path.join(ROOT, '588-pc-receipt-responsive-error.json'), JSON.stringify({ date: '2026-11-12', error: error.message, stack: error.stack, checks, browserErrors }, null, 2));
  try { await screenshot('588-pc-receipt-responsive-error.png'); } catch {}
  throw error;
} finally {
  try { ws?.close(); } catch {}
  browser.kill();
}
