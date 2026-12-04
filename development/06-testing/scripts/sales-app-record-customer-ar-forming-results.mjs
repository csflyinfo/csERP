import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('必须显式设置 SALES_APP_E2E_ISOLATED=YES；禁止对真实环境归档');
}
const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const runtimeDir = path.resolve(scriptDir, '../runtime/sales-app-e2e-20261101-g');
const resultPath = path.join(runtimeDir, 'clipboard-response-drop-device-result.json');
const read = name => fs.readFileSync(path.join(runtimeDir, name), 'utf8');
const json = name => JSON.parse(read(name));
const requireText = (name, fragments) => {
  const text = read(name).replace(/\r\n/g, '\n');
  for (const fragment of fragments) {
    if (!text.includes(fragment)) throw new Error(`${name} 缺少证据：${fragment}`);
  }
  return text;
};
const equal = (actual, expected, label) => {
  if (!Object.is(actual, expected)) throw new Error(`${label}：期望 ${expected}，实际 ${actual}`);
};
const money = (actual, expected, label) => {
  if (Math.abs(Number(actual) - expected) >= 0.0001) {
    throw new Error(`${label}：期望 ${expected}，实际 ${actual}`);
  }
};

requireText('997-customer-ar-forming-before.log', [
  'Tests run: 5, Failures: 1, Errors: 4, Skipped: 0',
  'EmptyResultDataAccessException',
]);
requireText('999-customer-ar-forming-after.log', [
  'Tests run: 6, Failures: 0, Errors: 0, Skipped: 0', 'BUILD SUCCESS',
]);
requireText('1000-customer-ar-related-regression.log', [
  'Tests run: 29, Failures: 0, Errors: 0, Skipped: 0', 'BUILD SUCCESS',
]);
requireText('1001-fly-order-ar-forming-reverse.log', ['BUILD SUCCESS']);
requireText('1002-backend-full-regression.log', [
  'Tests run: 248, Failures: 0, Errors: 0, Skipped: 0', 'BUILD SUCCESS',
]);
requireText('1006b-customer-ar-backend-package.log', ['BUILD SUCCESS']);

const before = json('1003-customer-ar-forming-before-repair.json');
equal(before.stage, 'BEFORE_REPAIR', 'A 阶段');
money(before.initialBalance, -38, '修复前初始余额');
money(before.afterABalance, -37.8, 'A 后余额');
equal(before.orderA.arNo, 'AR202611120039', 'A 应收');
equal(before.formingFlowA.bizKey, undefined, 'A API 证据不应伪造未返回的 bizKey 字段');
equal(before.formingFlowA.bizType, 'AR_SIGN', 'A 形成类型');
money(before.formingFlowA.increaseAmount, 0.2, 'A 形成金额');

const repair = json('1004-customer-account-pc-repair.json');
equal(repair.repairActionsDrivenThroughRealPcUi, true, '真实 PC 修复');
equal(repair.directSqlBusinessMutationUsed, false, '修复未直改 SQL');
equal(repair.repairResponses.length, 2, '修复响应次数');
equal(repair.repairResponses[0].data.missingForming, 39, '第一次补形成流水');
equal(repair.repairResponses[0].data.missingSettle, 0, '第一次补结算流水');
equal(repair.repairResponses[1].data.missingForming, 0, '第二次形成幂等');
equal(repair.repairResponses[1].data.missingSettle, 0, '第二次结算幂等');
equal(repair.repairNetwork.length, 2, '修复网络请求次数');
if (repair.repairNetwork.some(row => row.httpStatus !== 200 || row.path !== '/api/finance/customer-account/repair')) {
  throw new Error('修复网络摘要存在非 200 或错误路径');
}
equal(repair.confirmDialogs.length, 2, '原生确认次数');
equal(repair.browserErrors.length, 0, 'PC 浏览器错误');

const after = json('1005-customer-ar-forming-after-repair.json');
equal(after.stage, 'AFTER_REPAIR', 'B/C 阶段');
equal(after.reporterRecovery, true, '报告脚本恢复标记');
money(after.afterRepairBalance, -28.4, 'PC 修复后余额');
equal(after.orderB.arNo, 'AR202611120040', 'B 应收');
equal(after.formingFlowB.bizType, 'AR_SIGN', 'B 形成类型');
money(after.afterBBalance, -28.2, 'B 后余额');
equal(after.orderC.arNo, 'AR202611120041', 'C 应收');
money(after.afterCBalance, -28, 'C 撤签前余额');
money(after.afterCUnsignBalance, -28.2, 'C 撤签后余额');
equal(after.formingFlowCAfterUnsign.length, 0, 'C 撤签后形成流水');
equal(after.unsign.status, 'PENDING', 'C 撤签发货状态');
for (const row of [...before.http, ...after.http]) {
  if (row.upstreamStatus !== 200 || row.code !== '0') throw new Error(`业务接口失败：${JSON.stringify(row)}`);
  if ('token' in row || 'password' in row || 'body' in row) throw new Error('HTTP 摘要含敏感或响应体字段');
}

const h2 = requireText('1008-customer-ar-forming-final.txt', [
  'AR202611120039 | XSFH202611120040 | 0.20',
  'AR202611120040 | XSFH202611120041 | 0.20',
  'EXPECTED_C_AR_COUNT\n0',
  'EXPECTED_C_FORMING_FLOW_COUNT\n0',
  'MISSING_FORMING_FLOW_COUNT\n0',
  'MISSING_SETTLE_FLOW_COUNT\n0',
  'ORPHAN_FORMING_FLOW_COUNT\n0',
  'DUPLICATE_FORMING_KEY_COUNT\n0',
  'BALANCE_CHAIN_MISMATCH_COUNT\n0',
  'E2EC001       | -28.20     | -28.20',
  'E2EC002       | 34.00      | 34.00',
  'ACCOUNT_CACHE_TRUTH_MISMATCH_COUNT\n0',
  'EXPECTED_CUSTOMER_ONE_FINAL_STATE_COUNT\n1',
  '补缺形成流水 0 条、结算流水 0 条，重排余额链 4 条，差异 0 项',
  '补缺形成流水 39 条、结算流水 0 条，重排余额链 4 条，差异 0 项',
]).replace(/\r\n/g, '\n');
if (/Exception|Column .* not found|Syntax error/i.test(h2)) throw new Error('H2 终检包含 SQL 错误');
const sql = read('1008-customer-ar-forming-final.sql');
const sqlWithoutComments = sql.split(/\r?\n/).filter(line => !line.trimStart().startsWith('--')).join('\n');
if (/\b(INSERT|UPDATE|DELETE|MERGE|CALL|ALTER|DROP|CREATE)\b/i.test(sqlWithoutComments)) {
  throw new Error('终检 SQL 含非只读语句');
}
for (const key of ['A', 'B', 'C']) {
  const pattern = new RegExp(`E2E-AR-FORMING-20261112-${key} \\| SALES_ORDER_CREATE \\| COMPLETED \\| 1`);
  if (!pattern.test(h2)) throw new Error(`${key} 订单幂等终检不是唯一 COMPLETED`);
}

const evidence = [
  '997-customer-ar-forming-before.log', '998-customer-ar-forming-after-first.log',
  '999-customer-ar-forming-after.log', '1000-customer-ar-related-regression.log',
  '1001-fly-order-ar-forming-reverse.log', '1002-backend-full-regression.log',
  '1003-customer-ar-forming-before-repair.json', '1003-customer-ar-forming-before-repair.log',
  '1004-customer-account-pc-repair.json',
  'screenshots/1004a-customer-account-before-repair.png',
  'screenshots/1004b-customer-account-after-first-repair.png',
  'screenshots/1004c-customer-account-after-second-repair.png',
  '1005-customer-ar-forming-after-repair.json',
  '1006-customer-ar-backend-package.log', '1006b-customer-ar-backend-package.log',
  '1007-customer-ar-backend-18084.log',
  '1008-customer-ar-forming-final.sql', '1008-customer-ar-forming-final.txt',
  '../../../../development/06-testing/scripts/sales-app-customer-ar-forming-e2e.mjs',
  '../../../../development/06-testing/scripts/sales-app-customer-account-repair-pc-e2e.mjs',
  '../../../../backend/src/test/java/com/erp/finance/CustomerArFormingFlowTest.java',
  '../../../../backend/src/main/java/com/erp/finance/account/CustomerAccountService.java',
  '../../../../backend/src/main/java/com/erp/sales/SalesReceiptController.java',
  '../../../../backend/src/main/java/com/erp/sales/SalesReturnController.java',
  '../../../../backend/src/main/java/com/erp/finance/init/ArInitService.java',
  '../../../../backend/src/main/java/com/erp/finance/FinanceController.java',
  '../../../../backend/src/main/java/com/erp/sales/FlyOrderController.java',
];
const missing = evidence.filter(name => !fs.existsSync(path.resolve(runtimeDir, name)));
if (missing.length) throw new Error(`证据文件缺失：${missing.join(', ')}`);
const screenshotsActuallyViewed = [
  'screenshots/1004a-customer-account-before-repair.png',
  'screenshots/1004b-customer-account-after-first-repair.png',
  'screenshots/1004c-customer-account-after-second-repair.png',
];

const result = json('clipboard-response-drop-device-result.json');
result.customerArFormingLifecycleAcceptance = {
  date: '2026-11-12',
  sliceCompleted: true,
  scope: 'PRD-35 在线应收形成流水、未结算撤销联动、已结算守卫、历史修复幂等与真实接口闭环；不扩展为整体APP或完整视觉验收',
  environment: {
    branch: 'feat/sales-mobile-app', backend: '127.0.0.1:18084', frontend: '127.0.0.1:5174',
    database: 'sales-app-e2e-20261101-g/e2e (isolated H2)', productionOr8080Used: false,
  },
  rootCause: '新 fin_ar 在线形成时未同步增加客户账户形成流水，后续结算却在线扣减，造成账户缓存相对应收真值少 9.40；不是 SK202611120040 撤销造成。',
  regression: {
    redBeforeImplementation: '5 tests: 1 failure + 4 errors，四类形成读取均为 expected 1 actual 0',
    formingTestsPassed: 6, relatedTestsPassed: 29, backendFullTestsPassed: 248,
    formingTypes: ['AR_SIGN', 'AR_RETURN', 'AR_EXPENSE', 'AR_OPENING'],
    settledArRemovalRejected: true, formingFailureRollsBackWholeSignTransaction: true,
    repairDoesNotDuplicateOnlineFlow: true, flyOrderReverseCovered: true,
  },
  onlineAcceptance: {
    initialBalance: -38, afterABalance: -37.8, afterRepairBalance: -28.4,
    afterBBalance: -28.2, afterCBalance: -28, afterCUnsignBalance: -28.2,
    orderA: before.orderA, formingFlowA: before.formingFlowA,
    orderB: after.orderB, formingFlowB: after.formingFlowB,
    orderC: after.orderC, formingFlowCBeforeUnsign: after.formingFlowCBeforeUnsign,
    formingFlowCAfterUnsign: [], cReceiptStatusAfterUnsign: 'PENDING',
    businessHttpRequestCount: before.http.length + after.http.length,
    allBusinessHttpRequests200AndCode0: true,
  },
  realPcRepair: {
    first: repair.repairResponses[0].data, second: repair.repairResponses[1].data,
    nativeConfirmCount: 2, networkRequestCount: 2, browserErrors: 0,
    screenshotsActuallyViewed,
  },
  h2Final: {
    missingFormingFlowCount: 0, missingSettleFlowCount: 0, orphanFormingFlowCount: 0,
    duplicateFormingKeyCount: 0, balanceChainMismatchCount: 0, accountCacheTruthMismatchCount: 0,
    customerOneCachedBalance: -28.2, customerOneTrueArBalance: -28.2,
    customerTwoCachedBalance: 34, customerTwoTrueArBalance: 34,
    aAndBFormingFlowCountEach: 1, cArAndFormingFlowCount: 0,
    abcOrderIdempotencyCompletedRowsEach: 1,
    selectOnly: true,
  },
  reporterRecovery: {
    initialResultAssemblyFailedAfterBusinessAssertions: true,
    error: 'ReferenceError: formingFlowCAfterUnsign is not defined（结果对象与 console 两处）',
    fixedBeforeFinalRun: true,
    realBUnsignUsedToRestoreAfterRepairBaseline: true,
    finalRunPassed: true,
    repeatedSignAndUnsignAuditCountsRetainedIn1008: true,
    noBusinessResultFabricated: true,
  },
  packageRetry: {
    firstFailedBecauseRunningJarLocked: true, stoppedOnlyIsolatedBackendBeforeSuccessfulPackage: true,
    isolatedBackendRestartedWithNewJar: true,
  },
  directSqlBusinessMutationUsed: false,
  flutterOrVueProductionCodeChanged: false,
  apkRebuiltOrReinstalled: false,
  fullPrototypeVisualComparisonCompleted: false,
  entireAppAcceptanceCompleted: false,
  evidence,
};
Object.assign(result.assertions, {
  customerArOnlineFourFormingTypesVerified: true,
  customerArUnsettledRemovalDeletesFormingFlowVerified: true,
  customerArSettledRemovalGuardVerified: true,
  customerArFormingFailureRollbackVerified: true,
  customerArFormingRepairIdempotencyVerified: true,
  customerArFormingCacheTruthAndBalanceChainH2Verified: true,
  customerArFormingRealApiAndPcRepairVerified: true,
  receiptCustomerAccountBalanceBaselineReconciled: true,
  backendFull248TestsPassed: true,
  entireAppAcceptanceCompleted: false,
});
fs.writeFileSync(resultPath, `${JSON.stringify(result, null, 2)}\n`);
const reparsed = json('clipboard-response-drop-device-result.json');
const validation = {
  date: '2026-11-12', resultFile: path.basename(resultPath), jsonParsedAfterWrite: true,
  newEvidencePathCount: evidence.length,
  missingNewEvidencePaths: evidence.filter(name => !fs.existsSync(path.resolve(runtimeDir, name))),
  screenshotsActuallyViewedCount: screenshotsActuallyViewed.length,
  redBeforeImplementationRetained: true, formingTestsPassed: 6, relatedTestsPassed: 29,
  backendFullTestsPassed: 248,
  firstRepairMissingForming: 39, secondRepairMissingForming: 0, secondRepairMissingSettle: 0,
  missingFormingFlowCount: 0, missingSettleFlowCount: 0, balanceChainMismatchCount: 0,
  accountCacheTruthMismatchCount: 0, customerOneFinalBalance: -28.2,
  receiptCustomerAccountBalanceBaselineReconciled: reparsed.assertions.receiptCustomerAccountBalanceBaselineReconciled,
  customerArFormingRealApiAndPcRepairVerified: reparsed.assertions.customerArFormingRealApiAndPcRepairVerified,
  entireAppAcceptanceCompleted: reparsed.assertions.entireAppAcceptanceCompleted,
};
fs.writeFileSync(path.join(runtimeDir, '1009-customer-ar-forming-validation.json'), `${JSON.stringify(validation, null, 2)}\n`);
console.log(JSON.stringify(validation, null, 2));
