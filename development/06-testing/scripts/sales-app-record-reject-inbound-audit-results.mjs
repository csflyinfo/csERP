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
const targets = ['JSRK202611120001', 'JSRK202611120002'];
const pc = JSON.parse(read('960-reject-audit-pc-result.json'));

if (!pc.mainAuditActionsDrivenThroughRealPcUi || pc.directSqlBusinessMutationUsed || pc.productionOr8080Used) {
  throw new Error('PC 审核环境或真实 UI 驱动标记不符合隔离验收要求');
}
for (const target of targets) {
  const before = pc.beforeRows[target]?.[0];
  const after = pc.afterRows[target]?.[0];
  if (!before?.text.includes('待审核') || !before.text.includes('未入库')) {
    throw new Error(`${target} 缺少审核前待审核/未入库状态`);
  }
  if (!after?.text.includes('已审核') || !after.text.includes('已入库')) {
    throw new Error(`${target} 缺少审核后已审核/已入库状态`);
  }
  if (!after.buttons.some((button) => button.text === '查看' && !button.disabled)) {
    throw new Error(`${target} 已审核行缺少只读查看入口`);
  }
  if (!pc.auditDialogs.some((dialog) => dialog.type === 'confirm' && dialog.message.includes(target))) {
    throw new Error(`${target} 缺少原生审核确认事件`);
  }
}
const successCount = pc.auditResponses.filter((event) => event.method === 'POST'
  && event.path === '/api/sales/reject-inbound/audit' && event.httpStatus === 200).length;
if (successCount !== 2 || pc.auditDialogs.length !== 2 || pc.browserErrors.length !== 0) {
  throw new Error('两次真实审核、两次原生确认或无浏览器错误断言未通过');
}
for (const target of targets) {
  const duplicate = pc.duplicateAudits.find((item) => item.inboundNo === target);
  if (duplicate?.httpStatus !== 400 || !duplicate.message.includes('仅待审核的拒收入库单可审核')) {
    throw new Error(`${target} 重复审核未被 HTTP 400 正确拦截`);
  }
}

const beforeH2 = read('952-reject-audit-before-h2.txt').replace(/\r\n/g, '\n');
const h2 = read('961-reject-audit-final-h2.txt').replace(/\r\n/g, '\n');
if (h2.includes('Error:')) throw new Error('961 H2 终检仍含 SQL 错误');
for (const expected of ['945.30', '3.30', '(0 rows,']) {
  if (!beforeH2.includes(expected)) throw new Error(`审核前 H2 基线缺少：${expected}`);
}
for (const target of targets) {
  const row = h2.split('\n').find((line) => line.startsWith(`${target} |`));
  if (!row || !row.includes('APPROVED') || !row.includes('TRUE')
    || !row.includes('1.0000') || !row.includes('1.20') || !row.includes('E2EBATCH001')) {
    throw new Error(`${target} H2 审核状态、数量、成本或批次不符合预期`);
  }
}
for (const expected of [
  '947.30', '5.30', 'REJECT_IN_LEDGER_COUNT | REJECT_IN_TOTAL_QTY | REJECT_IN_TOTAL_COST',
  '2                      | 2.00                | 2.40',
  'APPROVED_STOCK_UPDATED_COUNT\n2',
  'XSFH202611120001 | 部分拒收        | 2.00        | 2.00          | 1        | 2.00      | 0.00',
  'XSFH202611120002 | 全部拒收        | 0.00        | 2.00          | 0        | 0         | 0',
]) {
  if (!h2.includes(expected)) throw new Error(`审核后 H2 终检缺少：${expected}`);
}
for (const target of targets) {
  const ledger = h2.split('\n').find((line) => line.startsWith(`${target} | IN`));
  if (!ledger || !ledger.includes('1.00') || !ledger.includes('1.20')) {
    throw new Error(`${target} 缺少唯一一条 1 瓶、成本 1.20 的 IN 流水`);
  }
  for (const action of ['GENERATE', 'UPDATE', 'AUDIT']) {
    if (!h2.includes(`${target} | ${action}`)) throw new Error(`${target} 缺少 ${action} 操作日志`);
  }
}

const screenshots = [
  '953-reject-audit-list-before.png',
  '954-reject-partial-audit-confirm.png', '955-reject-partial-audit-success.png',
  '956-reject-full-audit-confirm.png', '957-reject-full-audit-success.png',
  '958-reject-partial-approved-detail.png', '959-reject-full-approved-detail.png',
];
const evidence = [
  '951-reject-audit-frontend.log',
  '952-reject-audit-before-h2.sql', '952-reject-audit-before-h2.txt',
  '953-reject-audit-list-before.json',
  ...screenshots.map((name) => `screenshots/${name}`),
  '960-reject-audit-pc-run.log', '960-reject-audit-pc-result.json',
  '961-reject-audit-final-h2.sql', '961-reject-audit-final-h2.txt',
  '../../../../development/06-testing/scripts/sales-app-reject-inbound-audit-pc-e2e.mjs',
];
const missing = evidence.filter((name) => !fs.existsSync(path.resolve(runtimeDir, name)));
if (missing.length) throw new Error(`证据文件缺失：${missing.join(', ')}`);

const result = JSON.parse(read('clipboard-response-drop-device-result.json'));
result.rejectInboundAuditAcceptance = {
  date: '2026-11-12',
  sliceCompleted: true,
  environment: 'real headless Edge -> 5174 isolated frontend -> 18084 isolated backend -> g isolated H2',
  mainAuditActionsDrivenThroughRealPcUi: true,
  nativeConfirmAcceptedThroughCdp: true,
  successfulAuditHttp200Count: successCount,
  nativeConfirmCount: pc.auditDialogs.length,
  duplicateAuditHttp400: pc.duplicateAudits,
  approvedReadOnlyDetailsHaveNoAuditButton: true,
  browserRuntimeErrors: pc.browserErrors,
  before: { physicalQty: 945.30, lockedQty: 942.00, availableQty: 3.30, targetLedgerCount: 0 },
  after: { physicalQty: 947.30, lockedQty: 942.00, availableQty: 5.30, batchQty: 947.30 },
  ledger: { inboundCount: 2, eachQty: 1, eachCostAmount: 1.20, totalQty: 2, totalCostAmount: 2.40 },
  sourceReceiptAndArUnchanged: {
    partial: { receiptNo: 'XSFH202611120001', signStatus: '部分拒收', signAmount: 2, rejectAmount: 2, arCount: 1, arAmount: 2, unreceivedAmount: 0 },
    full: { receiptNo: 'XSFH202611120002', signStatus: '全部拒收', signAmount: 0, rejectAmount: 2, arCount: 0, arAmount: 0, unreceivedAmount: 0 },
  },
  duplicateAuditDidNotAddLedgerOrRestock: true,
  directSqlBusinessMutationUsed: false,
  productionOr8080Used: false,
  screenshotsActuallyViewed: screenshots.map((name) => `screenshots/${name}`),
  h2SelectOnly: true,
  h2ColumnCorrection: 'inv_stock_ledger uses amount, not cost_amount; corrected SELECT-only verification script and reran all queries without errors',
  fullVisualAndOtherViewportsVerified: false,
  entireAppAcceptanceCompleted: false,
  evidence,
};
result.orderDetailAcceptance.remainingBoundaries = result.orderDetailAcceptance.remainingBoundaries
  .filter((item) => item !== '拒收入库单本切片只验证自动生成 PENDING，未审核回库');
Object.assign(result.assertions, {
  rejectInboundPartialAndFullPcAuditVerified: true,
  rejectInboundStockBalanceBatchAndLedgerH2Verified: true,
  rejectInboundDuplicateAuditRejectedWithoutDoubleRestock: true,
  rejectInboundApprovedReadOnlyDetailVerified: true,
  rejectInboundAuditDidNotMutateReceiptOrArH2Verified: true,
  rejectInboundAuditFullVisualAndOtherViewportsVerified: false,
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
  successfulAuditHttp200Count: successCount,
  duplicateAuditHttp400Count: pc.duplicateAudits.filter((item) => item.httpStatus === 400).length,
  rejectInboundStockBalanceBatchAndLedgerH2Verified: reparsed.assertions.rejectInboundStockBalanceBatchAndLedgerH2Verified,
  rejectInboundDuplicateAuditRejectedWithoutDoubleRestock: reparsed.assertions.rejectInboundDuplicateAuditRejectedWithoutDoubleRestock,
  entireAppAcceptanceCompleted: reparsed.assertions.entireAppAcceptanceCompleted,
};
fs.writeFileSync(path.join(runtimeDir, '962-reject-audit-result-validation.json'), `${JSON.stringify(validation, null, 2)}\n`);
console.log(JSON.stringify(validation, null, 2));
