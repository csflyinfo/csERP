import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { writeFile } from 'node:fs/promises';
import path from 'node:path';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('仅允许显式确认的隔离环境：SALES_APP_E2E_ISOLATED=YES');
}
const ROOT = 'E:/work/erp-wms-tms/development/06-testing/runtime/sales-app-e2e-20261101-g';
const PORT = 9228;
const ORPHAN_AR = 'AR202611010001';
const ORPHAN_OWNER = 'SK-E2E-ORPHAN-20261110';
const VALID_AR = 'AR202611100001';
const VALID_OWNER = 'SK202611100001';
const suffix = `${Date.now().toString(36).toUpperCase()}${randomBytes(2).toString('hex').toUpperCase()}`;
const noneUser = { username: `e2elknone${suffix.toLowerCase()}`, password: `Aa1!${randomBytes(15).toString('base64url')}` };
const viewUser = { username: `e2elkview${suffix.toLowerCase()}`, password: `Aa1!${randomBytes(15).toString('base64url')}` };
const unlockUser = { username: `e2elkunlock${suffix.toLowerCase()}`, password: `Aa1!${randomBytes(15).toString('base64url')}` };
const createdUsers = [];
const enabledMenus = [];
const restoredMenus = [];
let adminToken = '';
let usersDisabled = false;
let menusRestored = false;
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const browser = spawn('C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', [
  '--headless=new', `--remote-debugging-port=${PORT}`,
  `--user-data-dir=${ROOT}/edge-receipt-proof-profile`,
  '--no-first-run', '--no-default-browser-check', '--disable-extensions',
  '--window-size=1440,1000', 'http://127.0.0.1:5174/login',
], { stdio: 'ignore' });
let ws;
let sequence = 0;
const pending = new Map();
const browserErrors = [];
const unlockRequests = [];
const unlockRequestMeta = new Map();
const unlockResponses = [];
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
async function api(url, body = null, token = '', method = '') {
  return evaluate(`(async () => {
    const requestBody = ${JSON.stringify(body)};
    const hasBody = ${body == null ? 'false' : 'true'};
    const response = await fetch(${JSON.stringify(`/api${url}`)}, {
      method: ${JSON.stringify(method || (body == null ? 'GET' : 'POST'))},
      headers: {
        ...(hasBody ? { 'Content-Type': 'application/json' } : {}),
        Authorization: 'Bearer ' + (${JSON.stringify(token)} || localStorage.getItem('erp-token')),
      },
      ...(hasBody ? { body: JSON.stringify(requestBody) } : {}),
    });
    const responseText = await response.text();
    let payload = {};
    if (responseText) {
      try { payload = JSON.parse(responseText); }
      catch { payload = { code: String(response.status), message: responseText.slice(0, 300) }; }
    }
    return { httpStatus: response.status, code: payload.code ?? String(response.status), message: payload.message || '', data: payload.data };
  })()`);
}
async function loginAs(credentials) {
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
    return {
      httpStatus: response.status, code: payload.code, message: payload.message,
      roleCodes: payload.data?.user?.roleCodes || [],
      mustChangePwd: payload.data?.user?.mustChangePwd,
      loggedIn: !!localStorage.getItem('erp-token'),
    };
  })()`);
  if (result.httpStatus !== 200 || result.code !== '0' || !result.loggedIn) {
    throw new Error(`隔离账号登录失败：${JSON.stringify(result)}`);
  }
  return result;
}
function findMenuEntry(nodes, code, parents = []) {
  for (const node of nodes || []) {
    const menuPath = [...parents, node];
    if (node.code === code) return { node, menuPath };
    const found = findMenuEntry(node.children, code, menuPath);
    if (found) return found;
  }
  return null;
}
const findMenuPath = (nodes, code) => findMenuEntry(nodes, code)?.menuPath.map(node => node.menuId) || null;
async function createRole(roleCode, grants) {
  const result = await api('/system/rbac/role/create', {
    roleCode, roleName: `E2E 结算锁 ${roleCode}`, roleGroup: 'BIZ', appType: 'ERP',
    remark: 'E2E isolated sales-lock permission acceptance', fieldCodes: [], dataScopes: [], ...grants,
  });
  if (result.httpStatus !== 200 || result.code !== '0' || !result.data?.roleId) {
    throw new Error(`创建隔离角色失败：${JSON.stringify(result)}`);
  }
  return result.data.roleId;
}
async function createUser(credentials, roleId) {
  const result = await api('/system/rbac/user/create', {
    ...credentials, displayName: 'E2E 结算锁验收', roleIds: [roleId], primaryRoleId: roleId,
    employeeId: '', warehouseIds: [], dataScopes: [], mustChangePwd: false,
    remark: 'E2E isolated sales-lock permission acceptance',
  });
  if (result.httpStatus !== 200 || result.code !== '0' || !result.data?.userId) {
    throw new Error(`创建隔离用户失败：${JSON.stringify(result)}`);
  }
  createdUsers.push(result.data.userId);
  return result.data.userId;
}
function compact(result) {
  return {
    httpStatus: result.httpStatus, code: result.code, message: result.message,
    recordCount: result.data?.records?.length,
    unlockedCount: result.data?.unlockedCount,
    alreadyNormalCount: result.data?.alreadyNormalCount,
  };
}
function expectStatus(result, status, label) {
  const expectedCode = status === 200 ? '0' : String(status);
  if (result.httpStatus !== status || result.code !== expectedCode) {
    throw new Error(`${label} 状态错误：${JSON.stringify(compact(result))}`);
  }
}
const targetRow = `[...document.querySelectorAll('.tablebox tbody tr')].find(r => r.innerText.includes(${JSON.stringify(ORPHAN_AR)}))`;
async function filterOrphan() {
  const applied = await evaluate(`(() => {
    const keyword = [...document.querySelectorAll('.query-inline .fi input')].find(i => i.placeholder === '关键字');
    const type = document.querySelector('.query-inline .fi select');
    if (!keyword || !type) return false;
    keyword.value = ${JSON.stringify(ORPHAN_AR)};
    keyword.dispatchEvent(new Event('input', { bubbles: true }));
    type.value = 'LOCK_RECEIPT_NOT_FOUND';
    type.dispatchEvent(new Event('change', { bubbles: true }));
    [...document.querySelectorAll('.query-inline > button')].find(b => b.textContent.trim() === '查询').click();
    return true;
  })()`);
  if (!applied) throw new Error('巡检筛选控件不存在');
  await waitFor(`!!${targetRow} && document.querySelectorAll('.tablebox tbody tr').length === 1`, '孤儿锁筛选行');
}
async function disableUsers() {
  if (usersDisabled || !adminToken || !createdUsers.length) return [];
  const statuses = [];
  for (const userId of createdUsers) {
    const result = await api('/system/rbac/user/disable', { userId }, adminToken);
    statuses.push({ userId, httpStatus: result.httpStatus, code: result.code });
  }
  if (statuses.some(s => s.httpStatus !== 200 || s.code !== '0')) {
    throw new Error(`隔离账号停用失败：${JSON.stringify(statuses)}`);
  }
  usersDisabled = true;
  await evaluate(`localStorage.setItem('erp-token', ${JSON.stringify(adminToken)}); true`);
  return statuses;
}
async function restoreMenus() {
  if (menusRestored || !adminToken) return [];
  await evaluate(`localStorage.setItem('erp-token', ${JSON.stringify(adminToken)}); true`);
  for (const menu of enabledMenus) {
    if (menu.restored) continue;
    const result = await api(`/system/menu-manage/${menu.menuId}/enabled`, { enabled: false }, adminToken, 'PUT');
    restoredMenus.push({
      menuId: menu.menuId,
      menuCode: menu.code,
      restored: true,
      httpStatus: result.httpStatus,
      responseCode: result.code,
    });
    if (result.httpStatus !== 200 || result.code !== '0') {
      throw new Error(`恢复菜单停用失败：${JSON.stringify(restoredMenus.at(-1))}`);
    }
    menu.restored = true;
  }
  menusRestored = true;
  return restoredMenus;
}
let noneRoleId, viewRoleId, unlockRoleId;
let noneUserId, viewUserId, unlockUserId;
try {
  let pages;
  for (let i = 0; i < 80; i++) {
    try {
      pages = await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json();
      if (pages.some(p => p.type === 'page')) break;
    } catch {}
    await sleep(250);
  }
  const page = pages?.find(p => p.type === 'page');
  if (!page) throw new Error('Edge CDP 页面未就绪');
  ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true });
    ws.addEventListener('error', reject, { once: true });
  });
  ws.addEventListener('message', event => {
    const message = JSON.parse(event.data);
    if (message.id && pending.has(message.id)) {
      const task = pending.get(message.id);
      pending.delete(message.id);
      if (message.error) task.reject(new Error(message.error.message)); else task.resolve(message.result);
    } else if (message.method === 'Runtime.exceptionThrown') {
      browserErrors.push(message.params.exceptionDetails?.exception?.description || message.params.exceptionDetails?.text);
    } else if (message.method === 'Network.requestWillBeSent') {
      const request = message.params.request;
      if (request.url.includes('/finance/sales-lock/unlock')) {
        let arNos = [];
        try { arNos = JSON.parse(request.postData || '{}').arNos || []; } catch {}
        const meta = { arNos, method: request.method };
        unlockRequests.push(meta);
        unlockRequestMeta.set(message.params.requestId, meta);
      }
    } else if (message.method === 'Network.responseReceived') {
      const response = message.params.response;
      if (response.url.includes('/finance/sales-lock/unlock')) {
        unlockResponses.push({
          status: response.status,
          arNos: unlockRequestMeta.get(message.params.requestId)?.arNos || [],
        });
      }
    }
  });
  await send('Page.enable');
  await send('Runtime.enable');
  await send('Network.enable');
  await send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1000, deviceScaleFactor: 1, mobile: false });
  await send('Page.navigate', { url: 'http://127.0.0.1:5174/login' });
  await waitFor("!!localStorage.getItem('erp-token') || !!document.querySelector('.login-submit')", '管理员登录态或登录页');
  if (!await evaluate("!!localStorage.getItem('erp-token')")) {
    await evaluate("document.querySelector('.login-submit').click(); true");
    await waitFor("!!localStorage.getItem('erp-token') && location.pathname !== '/login'", '管理员 PC 登录');
  }
  adminToken = await evaluate("localStorage.getItem('erp-token')");
  let managementTree = await api('/system/menu/tree?appType=ERP');
  if (managementTree.httpStatus === 401 || managementTree.httpStatus === 403) {
    await evaluate("localStorage.removeItem('erp-token'); true");
    await send('Page.navigate', { url: 'http://127.0.0.1:5174/login' });
    await waitFor("!!document.querySelector('.login-submit')", '管理员重新登录页');
    await evaluate("document.querySelector('.login-submit').click(); true");
    await waitFor("!!localStorage.getItem('erp-token') && location.pathname !== '/login'", '管理员重新登录');
    adminToken = await evaluate("localStorage.getItem('erp-token')");
    managementTree = await api('/system/menu/tree?appType=ERP');
  }
  if (managementTree.httpStatus !== 200 || managementTree.code !== '0') {
    throw new Error(`菜单管理树读取失败：${JSON.stringify(compact(managementTree))}`);
  }
  const managedTarget = findMenuEntry(managementTree.data, 'fin.sales_lock');
  if (!managedTarget) throw new Error('菜单管理树中找不到 fin.sales_lock');
  for (const menu of managedTarget.menuPath) {
    if (menu.enabled === false) {
      const enabled = await api(`/system/menu-manage/${menu.menuId}/enabled`, { enabled: true }, adminToken, 'PUT');
      if (enabled.httpStatus !== 200 || enabled.code !== '0') throw new Error(`启用隔离菜单失败：${menu.code}`);
      enabledMenus.push({ menuId: menu.menuId, code: menu.code, restored: false });
    }
  }
  const grantTree = await api('/system/menu/grant-tree?appType=ERP');
  if (grantTree.httpStatus !== 200 || grantTree.code !== '0') throw new Error('授权树读取失败');
  const menuPath = findMenuPath(grantTree.data, 'fin.sales_lock');
  if (!menuPath) throw new Error('授权树中找不到 fin.sales_lock');

  noneRoleId = await createRole(`E2E_LOCK_NONE_${suffix}`, { menuIds: [], funcCodes: [] });
  viewRoleId = await createRole(`E2E_LOCK_VIEW_${suffix}`, {
    menuIds: menuPath, funcCodes: ['fin.sales_lock.view'], fieldCodes: ['VIEW_FUND_FLOW', 'VIEW_AR_BALANCE'],
  });
  unlockRoleId = await createRole(`E2E_LOCK_UNLOCK_${suffix}`, {
    menuIds: menuPath, funcCodes: ['fin.sales_lock.view', 'fin.sales_lock.unlock'],
    fieldCodes: ['VIEW_FUND_FLOW', 'VIEW_AR_BALANCE'],
  });
  noneUserId = await createUser(noneUser, noneRoleId);
  viewUserId = await createUser(viewUser, viewRoleId);
  unlockUserId = await createUser(unlockUser, unlockRoleId);

  const noneLogin = await loginAs(noneUser);
  await send('Page.navigate', { url: 'http://127.0.0.1:5174/finance/sales-lock' });
  await waitFor("location.pathname === '/dashboard'", '无权限路由回首页');
  const noneUi = await evaluate(`({
    finalPath: location.pathname,
    inspectionPageShown: document.body.innerText.includes('应收结算锁巡检'),
    unlockButtonShown: [...document.querySelectorAll('button')].some(b => b.textContent.trim() === '解锁'),
  })`);
  if (noneUi.inspectionPageShown || noneUi.unlockButtonShown) throw new Error(`无权限 UI 边界错误：${JSON.stringify(noneUi)}`);
  const noPermission = {
    inspect: await api('/finance/sales-lock/inspect', { type: 'ALL', keyword: ORPHAN_AR }),
    unlock: await api('/finance/sales-lock/unlock', { arNos: [VALID_AR], reason: '无权限账号必须拒绝，不得改变有效锁' }),
  };
  expectStatus(noPermission.inspect, 403, '无权限巡检');
  expectStatus(noPermission.unlock, 403, '无权限强解');
  await screenshot('578-pc-lock-no-permission.png');

  const viewLogin = await loginAs(viewUser);
  await send('Page.navigate', { url: 'http://127.0.0.1:5174/finance/sales-lock' });
  await waitFor("location.pathname === '/finance/sales-lock' && document.body.innerText.includes('应收结算锁巡检')", '只读角色巡检页');
  await filterOrphan();
  const viewUi = await evaluate(`(() => { const r=${targetRow}; return {
    text:r.innerText,
    unlockButtonShown:[...r.querySelectorAll('button')].some(b => b.textContent.trim() === '解锁'),
    summaryCards:[...document.querySelectorAll('.amount-card')].map(x => x.innerText),
  }; })()`);
  if (!viewUi.text.includes(ORPHAN_OWNER) || !viewUi.text.includes('锁主收款单不存在') || viewUi.unlockButtonShown) {
    throw new Error(`只读页面内容或按钮边界错误：${JSON.stringify(viewUi)}`);
  }
  const viewAllowed = await api('/finance/sales-lock/inspect', { type: 'LOCK_RECEIPT_NOT_FOUND', keyword: ORPHAN_AR });
  expectStatus(viewAllowed, 200, '只读巡检');
  const viewRecord = viewAllowed.data.records.find(r => r.arNo === ORPHAN_AR);
  if (!viewRecord?.unlockable || viewRecord.receiptNo !== ORPHAN_OWNER) throw new Error('只读巡检未返回真实可解锁异常');
  const viewDenied = await api('/finance/sales-lock/unlock', { arNos: [VALID_AR], reason: '只读账号必须拒绝，不得改变有效锁' });
  expectStatus(viewDenied, 403, '只读强解');
  await screenshot('579-pc-lock-view-only.png');

  const unlockLogin = await loginAs(unlockUser);
  await send('Page.navigate', { url: 'http://127.0.0.1:5174/finance/sales-lock' });
  await waitFor("location.pathname === '/finance/sales-lock' && document.body.innerText.includes('应收结算锁巡检')", '解锁角色巡检页');
  await filterOrphan();
  const unlockUi = await evaluate(`(() => { const r=${targetRow}; return {
    text:r.innerText,
    buttons:[...r.querySelectorAll('button')].map(b => b.textContent.trim()),
    viewportWidth:innerWidth,
    rootScrollWidth:document.documentElement.scrollWidth,
    tableClientWidth:document.querySelector('.tablebox .scroll').clientWidth,
    tableScrollWidth:document.querySelector('.tablebox .scroll').scrollWidth,
  }; })()`);
  if (!unlockUi.buttons.includes('解锁')) throw new Error(`授权角色没有解锁入口：${JSON.stringify(unlockUi)}`);
  await screenshot('580-pc-lock-unlockable-list.png');
  await send('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 1, mobile: false });
  await sleep(350);
  const narrowLayout = await evaluate(`(() => { const r=${targetRow}; const c=document.querySelector('.content'); const p=document.querySelector('.lock-page-ops'); const m=p.querySelector('.muted'); const pr=p.getBoundingClientRect(); const mr=m.getBoundingClientRect(); return {
    viewportWidth:innerWidth,
    rootScrollWidth:document.documentElement.scrollWidth,
    contentClientWidth:c.clientWidth,
    contentScrollWidth:c.scrollWidth,
    contentScrollLeft:c.scrollLeft,
    pageOpsLeft:pr.left,
    pageOpsRight:pr.right,
    descriptionLeft:mr.left,
    descriptionRight:mr.right,
    summaryGridColumns:getComputedStyle(document.querySelector('.amount-cards')).gridTemplateColumns,
    tableClientWidth:document.querySelector('.tablebox .scroll').clientWidth,
    tableScrollWidth:document.querySelector('.tablebox .scroll').scrollWidth,
    targetRowStillPresent:!!r,
  }; })()`);
  if (narrowLayout.rootScrollWidth > 390 || narrowLayout.contentScrollWidth > narrowLayout.contentClientWidth + 1
      || narrowLayout.contentScrollLeft !== 0 || narrowLayout.pageOpsLeft < -1 || narrowLayout.pageOpsRight > 391
      || narrowLayout.descriptionLeft < -1 || narrowLayout.descriptionRight > 391) {
    throw new Error(`巡检页窄屏布局仍有横向裁切：${JSON.stringify(narrowLayout)}`);
  }
  await screenshot('580b-pc-lock-narrow-list.png');
  await send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1000, deviceScaleFactor: 1, mobile: false });
  await sleep(250);

  const validPendingGuard = await api('/finance/sales-lock/unlock', {
    arNos: [VALID_AR], reason: '有效待处理锁主必须拒绝强制解锁',
  });
  expectStatus(validPendingGuard, 400, '有效待处理锁主强解拦截');
  if (!validPendingGuard.message.includes(VALID_OWNER) || !validPendingGuard.message.includes('有效待处理')) {
    throw new Error(`有效锁主拦截文案错误：${JSON.stringify(compact(validPendingGuard))}`);
  }

  await evaluate(`(() => { const r=${targetRow}; [...r.querySelectorAll('button')].find(b => b.textContent.trim() === '解锁').click(); return true; })()`);
  const modal = `[...document.querySelectorAll('.modal-lite')].find(m => m.innerText.includes('强制解锁应收结算锁') && m.innerText.includes(${JSON.stringify(ORPHAN_AR)}))`;
  await waitFor(`!!${modal}`, '强制解锁弹层');
  const modalText = await evaluate(`${modal}.innerText`);
  if (!modalText.includes(ORPHAN_OWNER) || !modalText.includes('写入解锁审计') || !modalText.includes('不能')) {
    throw new Error(`强解弹层警示不完整：${modalText}`);
  }
  const modalLayout = await evaluate(`(() => { const m=${modal}; const b=m.querySelector('.modal-lite-box'); const body=m.querySelector('.modal-lite-body'); const t=m.querySelector('textarea'); const br=b.getBoundingClientRect(); const tr=t.getBoundingClientRect(); return {
    viewportWidth:innerWidth, boxLeft:br.left, boxRight:br.right,
    bodyScrollWidth:body.scrollWidth, bodyClientWidth:body.clientWidth,
    textareaLeft:tr.left, textareaRight:tr.right,
  }; })()`);
  if (modalLayout.boxLeft < -1 || modalLayout.boxRight > 1441
      || modalLayout.bodyScrollWidth > modalLayout.bodyClientWidth + 1
      || modalLayout.textareaLeft < modalLayout.boxLeft - 1 || modalLayout.textareaRight > modalLayout.boxRight + 1) {
    throw new Error(`强解弹层横向溢出：${JSON.stringify(modalLayout)}`);
  }
  await send('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 1, mobile: false });
  await sleep(250);
  const narrowModalLayout = await evaluate(`(() => { const m=${modal}; const b=m.querySelector('.modal-lite-box'); const body=m.querySelector('.modal-lite-body'); const t=m.querySelector('textarea'); const br=b.getBoundingClientRect(); const tr=t.getBoundingClientRect(); return {
    viewportWidth:innerWidth, boxLeft:br.left, boxRight:br.right,
    bodyScrollWidth:body.scrollWidth, bodyClientWidth:body.clientWidth,
    textareaLeft:tr.left, textareaRight:tr.right,
    rootScrollWidth:document.documentElement.scrollWidth,
  }; })()`);
  if (narrowModalLayout.rootScrollWidth > 390 || narrowModalLayout.boxLeft < -1 || narrowModalLayout.boxRight > 391
      || narrowModalLayout.bodyScrollWidth > narrowModalLayout.bodyClientWidth + 1
      || narrowModalLayout.textareaLeft < narrowModalLayout.boxLeft - 1
      || narrowModalLayout.textareaRight > narrowModalLayout.boxRight + 1) {
    throw new Error(`强解弹层窄屏横向溢出：${JSON.stringify(narrowModalLayout)}`);
  }
  await screenshot('580c-pc-lock-narrow-unlock-dialog.png');
  await send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1000, deviceScaleFactor: 1, mobile: false });
  await sleep(250);
  await evaluate(`(() => { const m=${modal}; [...m.querySelectorAll('.modal-lite-foot button')].find(b => b.textContent.trim() === '确认强制解锁').click(); return true; })()`);
  await waitFor("document.body.innerText.includes('请填写解锁原因')", '空原因本地拦截');
  const blankReason = {
    feedbackVisible: await evaluate("document.body.innerText.includes('请填写解锁原因')"),
    orphanUnlockRequestCount: unlockRequests.filter(r => r.arNos.includes(ORPHAN_AR)).length,
  };
  if (blankReason.orphanUnlockRequestCount !== 0) throw new Error('空原因不应发送解锁请求');
  await screenshot('581-pc-lock-blank-reason.png');

  const reason = 'E2E 隔离异常锁演练：锁主收款单不存在，核对后强制解锁';
  await evaluate(`(() => { const m=${modal}; const t=m.querySelector('textarea'); t.value=${JSON.stringify(reason)}; t.dispatchEvent(new Event('input',{bubbles:true})); return true; })()`);
  await screenshot('582-pc-lock-unlock-confirm.png');
  await evaluate(`(() => { const m=${modal}; [...m.querySelectorAll('.modal-lite-foot button')].find(b => b.textContent.trim() === '确认强制解锁').click(); return true; })()`);
  await waitFor(`!${modal} && document.body.innerText.includes('强制解锁完成') && !${targetRow}`, '孤儿锁真实解锁与列表刷新');
  const uiOrphanResponses = unlockResponses.filter(r => r.arNos.includes(ORPHAN_AR));
  const uiOrphanRequests = unlockRequests.filter(r => r.arNos.includes(ORPHAN_AR));
  if (uiOrphanRequests.length !== 1 || uiOrphanResponses.length !== 1 || uiOrphanResponses[0].status !== 200) {
    throw new Error(`真实 UI 解锁请求次数或状态错误：${JSON.stringify({ uiOrphanRequests, uiOrphanResponses })}`);
  }
  const afterUi = await evaluate(`({
    feedback:[...document.querySelectorAll('*')].filter(e => e.children.length === 0 && e.textContent.includes('强制解锁完成')).map(e => e.textContent.trim()).at(-1) || '',
    targetRowPresent:!!${targetRow},
    filteredRowCount:document.querySelectorAll('.tablebox tbody tr').length,
  })`);
  await screenshot('583-pc-lock-unlocked.png');
  const afterInspect = await api('/finance/sales-lock/inspect', { type: 'ALL', keyword: ORPHAN_AR });
  expectStatus(afterInspect, 200, '解锁后巡检');
  if (afterInspect.data.records.some(r => r.arNo === ORPHAN_AR)) throw new Error('解锁后目标异常仍存在');
  const repeat = await api('/finance/sales-lock/unlock', {
    arNos: [ORPHAN_AR], reason: 'E2E 隔离异常锁重复执行安全性复核',
  });
  expectStatus(repeat, 200, '重复解锁安全性');
  if (repeat.data.unlockedCount !== 0 || repeat.data.alreadyNormalCount !== 1) {
    throw new Error(`重复解锁结果错误：${JSON.stringify(compact(repeat))}`);
  }

  const disabledUsers = await disableUsers();
  await restoreMenus();
  if (browserErrors.length) throw new Error(`浏览器脚本异常：${JSON.stringify(browserErrors)}`);
  const result = {
    date: '2026-11-12',
    environment: '5174 frontend -> 18084 backend -> g isolated H2',
    isolatedEnvironmentExplicitlyConfirmed: true,
    productionOr8080Used: false,
    directSqlBusinessMutationUsed: false,
    directSqlAnomalyFixtureMutation: {
      used: true,
      targetArNo: ORPHAN_AR,
      before: { settleStatus: 'NORMAL', settlingReceiptNo: null },
      temporary: { settleStatus: 'SETTLING', settlingReceiptNo: ORPHAN_OWNER },
      amountStatusFieldsChanged: false,
      backup: '576-before-lock-inspection-backup.zip',
      evidence: '577-lock-inspection-prepare-orphan.txt',
    },
    passwordHandling: {
      generatedAtRuntime: true,
      plaintextWrittenToScriptLogOrResult: false,
      persistedByServerAsHash: true,
    },
    users: {
      noPermission: { userId: noneUserId, username: noneUser.username, roleId: noneRoleId, login: noneLogin },
      viewOnly: { userId: viewUserId, username: viewUser.username, roleId: viewRoleId, login: viewLogin },
      unlock: { userId: unlockUserId, username: unlockUser.username, roleId: unlockRoleId, login: unlockLogin },
    },
    noPermission: { ui: noneUi, inspect: compact(noPermission.inspect), unlock: compact(noPermission.unlock) },
    viewOnly: { ui: viewUi, inspect: compact(viewAllowed), unlockDenied: compact(viewDenied), record: viewRecord },
    unlockRole: { listUi: unlockUi, narrowLayout, modalLayout, narrowModalLayout },
    validPendingGuard: {
      arNo: VALID_AR, receiptNo: VALID_OWNER, ...compact(validPendingGuard),
      stateChangedByRequest: false,
    },
    blankReason,
    realPcUnlock: {
      arNo: ORPHAN_AR, previousOwner: ORPHAN_OWNER,
      uiRequestCount: uiOrphanRequests.length,
      uiResponseCount: uiOrphanResponses.length,
      uiHttpStatus: uiOrphanResponses[0].status,
      afterUi,
      targetAbsentFromInspectionAfterUnlock: true,
      unlockPerformedThroughRealPcUi: true,
      directSqlUnlockUsed: false,
    },
    repeatSafety: compact(repeat),
    disabledUsers,
    enabledMenus: enabledMenus.map(({ menuId, code }) => ({ menuId, code })),
    restoredMenus,
    browserErrors,
    screenshots: [
      '578-pc-lock-no-permission.png', '579-pc-lock-view-only.png',
      '580-pc-lock-unlockable-list.png', '580b-pc-lock-narrow-list.png',
      '580c-pc-lock-narrow-unlock-dialog.png',
      '581-pc-lock-blank-reason.png', '582-pc-lock-unlock-confirm.png',
      '583-pc-lock-unlocked.png',
    ],
    h2FinalReadbackRequired: '584-lock-inspection-final.sql',
    entireAppAcceptanceCompleted: false,
  };
  await writeFile(path.join(ROOT, 'pc-lock-inspection-result.json'), JSON.stringify(result, null, 2));
  console.log(JSON.stringify({
    orphanAr: ORPHAN_AR, uiUnlockRequestCount: uiOrphanRequests.length,
    uiUnlockHttpStatus: uiOrphanResponses[0].status,
    validPendingGuardHttpStatus: validPendingGuard.httpStatus,
    repeatUnlockedCount: repeat.data.unlockedCount,
    repeatAlreadyNormalCount: repeat.data.alreadyNormalCount,
    disabledUserCount: disabledUsers.length,
    narrowLayout,
  }));
} catch (error) {
  try { if (ws) await screenshot('578-pc-lock-inspection-failure.png'); } catch {}
  await writeFile(path.join(ROOT, 'pc-lock-inspection-error.json'), JSON.stringify({
    error: String(error.stack || error), unlockRequests, unlockResponses, browserErrors,
  }, null, 2));
  throw error;
} finally {
  try { await disableUsers(); } catch {}
  try { await restoreMenus(); } catch {}
  try { ws?.close(); } catch {}
  browser.kill();
}
