import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('必须显式设置 SALES_APP_E2E_ISOLATED=YES；禁止对真实环境归档');
}

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const runtimeDir = path.resolve(scriptDir, '../runtime/sales-app-e2e-20261101-g');
const resultPath = path.join(runtimeDir, 'clipboard-response-drop-device-result.json');
const read = (name) => fs.readFileSync(path.join(runtimeDir, name), 'utf8');
const requireText = (name, fragments) => {
  const text = read(name);
  for (const fragment of fragments) {
    if (!text.includes(fragment)) throw new Error(`${name} 缺少证据：${fragment}`);
  }
  return text;
};

const receiptNo = 'SK202611120040';
const arNo = 'AR202611120018';
const reason = 'E2E-VIEWPORT-CLEANUP';
for (const name of ['975-receipts-360dp.xml', '976-receipts-432dp.xml']) {
  requireText(name, ['收款记录', 'SK202611100001', '联调客户二', 'AR202611100001', '6.00', '待确认到账']);
}
for (const name of ['977-receipt-detail-360dp.xml', '978-receipt-detail-432dp.xml']) {
  requireText(name, ['收款详情', 'SK202611100001', '联调客户二', '¥6.00', '微信', 'AR202611100001']);
}
for (const name of ['979-receipt-detail-bottom-360dp.xml', '980-receipt-detail-bottom-432dp.xml']) {
  requireText(name, ['收款凭证（1 张）', 'XSFH202611100001', '登记时未收&#10;¥34.00', '撤销收款']);
}
requireText('984-receipt-visual-ar-normal.xml', [arNo, '未逾期', '未收 ¥0.20']);
requireText('985-receipt-visual-form.xml', ['共 1 笔', arNo, 'text="0.20"', 'content-desc="现金"', 'selected="true"', '确认收款 ¥0.20', '当前操作不会直接审核、核销或入资金账']);
for (const name of ['986-receipt-success-baseline.xml', '987-receipt-success-360dp.xml', '988-receipt-success-432dp.xml']) {
  requireText(name, ['收款结果', receiptNo, '联调客户一', '现金', arNo, '¥0.20', '已登记 · 待交账', '收款记录', '去交账']);
}
requireText('989-receipt-visual-created-list.xml', [receiptNo, '待交账', '联调客户一', '0.20', arNo]);
requireText('990-receipt-visual-cancel-action.xml', ['撤销收款']);
requireText('991-receipt-visual-cancel-dialog.xml', [receiptNo, '确认撤销', 'text=""', 'focused="true"']);
requireText('991b-receipt-cancel-reason.xml', [`text="${reason}"`, 'focused="true"', '确认撤销']);
requireText('992-receipt-visual-cancelled.xml', [
  '已作废', `撤销原因&#10;${reason}`, arNo, '当前状态以服务端返回为准：已作废',
  '收款已撤销，1 笔应收已解锁。', '原收款已作废且关联应收已解锁。', '重新登记收款',
]);

const h2 = requireText('993-receipt-viewport-final.txt', [
  `${receiptNo} E2ES001 E2E_WH_1 SALES_APP E2EC001 CASH 0.20 0.00 CANCELLED VOID ${reason} null null null null`,
  `${receiptNo} ${arNo} 0.20 0.20 0.00 0.20 UNVERIFIED NORMAL null`,
  '--> SALES_RECEIPT_CANCEL 1 1 1',
  '--> SALES_RECEIPT_CREATE 1 1 1',
  '--> CANCEL SUCCESS 1',
  '--> CREATE SUCCESS 1',
  '--> COUNTERPARTY 0',
  '--> CUSTOMER_ACCOUNT 0',
  '--> FUND 0',
  '--> HANDOVER_DETAIL 0',
  '--> RECONCILE 0',
]);
if (/Exception|Column .* not found|Syntax error/i.test(h2)) throw new Error('H2 终检包含 SQL 错误');
const terminalCount = h2.match(/SELECT COUNT\(\*\) AS expected_terminal_state_count[\s\S]*?--> (\d+)/)?.[1];
const unlockedCount = h2.match(/SELECT COUNT\(\*\) AS expected_unlocked_ar_count[\s\S]*?--> (\d+)/)?.[1];
if (terminalCount !== '1' || unlockedCount !== '1') throw new Error('H2 终态或应收解锁断言不是恰好 1');

const network = JSON.parse(read('994-receipt-viewport-network.json'));
const allowedKeys = ['sequence', 'time', 'action', 'method', 'path', 'upstreamStatus'];
if (network.some((event) => Object.keys(event).some((key) => !allowedKeys.includes(key)))) {
  throw new Error('网络摘要包含白名单之外的字段');
}
const networkResults = {};
for (const pathName of ['/api/sales/app/receipt/create', '/api/sales/app/receipt/cancel']) {
  const forward = network.findLast((event) => event.action === 'forward' && event.path === pathName);
  const response = network.findLast((event) => event.action === 'response' && event.path === pathName);
  if (!forward || !response || response.upstreamStatus !== 200 || forward.sequence >= response.sequence) {
    throw new Error(`缺少 ${pathName} 的真实 HTTP 200 请求/响应链`);
  }
  networkResults[pathName] = {
    forwardSequence: forward.sequence,
    responseSequence: response.sequence,
    upstreamStatus: response.upstreamStatus,
  };
}

const evidence = [
  '975-receipts-360dp.xml', 'screenshots/975-receipts-360dp.png',
  '976-receipts-432dp.xml', 'screenshots/976-receipts-432dp.png',
  '977-receipt-detail-360dp.xml', 'screenshots/977-receipt-detail-360dp.png',
  '978-receipt-detail-432dp.xml', 'screenshots/978-receipt-detail-432dp.png',
  '979-receipt-detail-bottom-360dp.xml', 'screenshots/979-receipt-detail-bottom-360dp.png',
  '980-receipt-detail-bottom-432dp.xml', 'screenshots/980-receipt-detail-bottom-432dp.png',
  '981-receipt-list-restored.xml', '982-receipt-visual-home.xml', '983-receipt-visual-ar-list.xml',
  '984-receipt-visual-ar-normal.xml', '985-receipt-visual-form.xml',
  '986-receipt-success-baseline.xml', 'screenshots/986-receipt-success-baseline.png',
  '987-receipt-success-360dp.xml', 'screenshots/987-receipt-success-360dp.png',
  '988-receipt-success-432dp.xml', 'screenshots/988-receipt-success-432dp.png',
  '989-receipt-visual-created-list.xml', '990-receipt-visual-cancel-action.xml',
  '991-receipt-visual-cancel-dialog.xml', '991b-receipt-cancel-reason.xml',
  'screenshots/991b-receipt-cancel-reason.png',
  '992-receipt-visual-cancelled.xml', 'screenshots/992-receipt-visual-cancelled.png',
  '993-receipt-viewport-final.sql', '993-receipt-viewport-final.txt',
  '994-receipt-viewport-network.json',
  '../../../../development/06-testing/scripts/sales-app-extract-receipt-viewport-network.mjs',
];
const missing = evidence.filter((name) => !fs.existsSync(path.resolve(runtimeDir, name)));
if (missing.length) throw new Error(`证据文件缺失：${missing.join(', ')}`);

const screenshotsActuallyViewed = [
  'screenshots/975-receipts-360dp.png', 'screenshots/976-receipts-432dp.png',
  'screenshots/977-receipt-detail-360dp.png', 'screenshots/978-receipt-detail-432dp.png',
  'screenshots/979-receipt-detail-bottom-360dp.png', 'screenshots/980-receipt-detail-bottom-432dp.png',
  'screenshots/986-receipt-success-baseline.png', 'screenshots/987-receipt-success-360dp.png',
  'screenshots/988-receipt-success-432dp.png', 'screenshots/992-receipt-visual-cancelled.png',
];
const result = JSON.parse(read('clipboard-response-drop-device-result.json'));
result.receiptViewportAndCleanupAcceptance = {
  date: '2026-11-12',
  sliceCompleted: true,
  scope: '屏17/18基线、360dp、432dp真实设备页面检查，新现金收款真实创建、结果回读、受控撤销和应收解锁；不扩展为完整原型视觉对照或整体APP完成',
  environment: {
    device: 'emulator-5554',
    androidSdk: 28,
    apiBase: 'http://172.18.0.67:18085/api',
    responseDropProxy: '18085 (control 18086)',
    upstream: '127.0.0.1:18084',
    database: 'sales-app-e2e-20261101-g/e2e (isolated H2)',
    debugApkSha256: '59929be5ef6892526635f53ea12ed322efcce468f5b78ed9cb94526caae60534',
    productionOr8080Used: false,
  },
  viewports: [
    { name: 'baseline', overrideDensity: 440, approximateLogicalWidthDp: 392.7 },
    { name: 'narrow', overrideDensity: 480, approximateLogicalWidthDp: 360 },
    { name: 'wide', overrideDensity: 400, approximateLogicalWidthDp: 432 },
  ],
  densityRestoredTo: 440,
  createdReceipt: {
    receiptNo,
    arNo,
    customerName: '联调客户一',
    amount: 0.20,
    paymentMethod: 'CASH',
    createdThroughRealAppUiAndApi: true,
    resultReadBackAtAllThreeViewports: true,
  },
  cancellation: {
    reason,
    confirmedThroughRealAppDialog: true,
    auditStatus: 'CANCELLED',
    salesAppStatus: 'VOID',
    unlockedArCount: Number(unlockedCount),
    arSettleStatus: 'NORMAL',
    settlingReceiptNo: null,
    receivedAmount: 0,
    unreceivedAmount: 0.20,
    createCompletedIdempotencyCount: 1,
    cancelCompletedIdempotencyCount: 1,
    createSuccessOperationLogCount: 1,
    cancelSuccessOperationLogCount: 1,
    reconcileRows: 0,
    fundLedgerRows: 0,
    customerAccountFlowRows: 0,
    counterpartyLedgerRows: 0,
    handoverDetailRows: 0,
  },
  network: networkResults,
  screenshotsActuallyViewed,
  visualBoundary: '已实际查看列出的截图，未见根级横向溢出；360dp列表单号有省略而详情完整。尚未完成与HTML原型的逐屏完整视觉对照，不能记作完整视觉通过。',
  directSqlBusinessMutationUsed: false,
  receiptOtherViewportsVerified: true,
  fullPrototypeVisualComparisonCompleted: false,
  entireAppAcceptanceCompleted: false,
  evidence,
};
Object.assign(result.assertions, {
  receiptOtherViewportsVerified: true,
  receiptVisualViewportCleanupVerified: true,
  receiptFullPrototypeVisualVerified: false,
  receiptFullVisualAndOtherViewportsVerified: false,
  entireAppAcceptanceCompleted: false,
});
fs.writeFileSync(resultPath, `${JSON.stringify(result, null, 2)}\n`);
const reparsed = JSON.parse(read('clipboard-response-drop-device-result.json'));
const validation = {
  date: '2026-11-12',
  resultFile: path.basename(resultPath),
  jsonParsedAfterWrite: true,
  newEvidencePathCount: evidence.length,
  missingNewEvidencePaths: evidence.filter((name) => !fs.existsSync(path.resolve(runtimeDir, name))),
  screenshotsActuallyViewedCount: screenshotsActuallyViewed.length,
  receiptNo,
  arNo,
  auditStatus: 'CANCELLED',
  salesAppStatus: 'VOID',
  unlockedArCount: Number(unlockedCount),
  createHttpStatus: networkResults['/api/sales/app/receipt/create'].upstreamStatus,
  cancelHttpStatus: networkResults['/api/sales/app/receipt/cancel'].upstreamStatus,
  forbiddenFinancialSideEffectRows: 0,
  receiptOtherViewportsVerified: reparsed.assertions.receiptOtherViewportsVerified,
  receiptVisualViewportCleanupVerified: reparsed.assertions.receiptVisualViewportCleanupVerified,
  receiptFullPrototypeVisualVerified: reparsed.assertions.receiptFullPrototypeVisualVerified,
  receiptFullVisualAndOtherViewportsVerified: reparsed.assertions.receiptFullVisualAndOtherViewportsVerified,
  entireAppAcceptanceCompleted: reparsed.assertions.entireAppAcceptanceCompleted,
};
fs.writeFileSync(path.join(runtimeDir, '995-receipt-viewport-validation.json'), `${JSON.stringify(validation, null, 2)}\n`);
console.log(JSON.stringify(validation, null, 2));
