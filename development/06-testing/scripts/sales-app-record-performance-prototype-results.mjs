import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('必须显式设置 SALES_APP_E2E_ISOLATED=YES');
}
const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const runtime = path.join(repoRoot, 'development/06-testing/runtime/sales-app-e2e-20261101-g');
const resultPath = path.join(runtime, 'clipboard-response-drop-device-result.json');
const result = JSON.parse(fs.readFileSync(resultPath, 'utf8'));
const read = name => fs.readFileSync(path.join(runtime, name), 'utf8');
const readJson = name => JSON.parse(read(name));
const assert = (condition, message) => { if (!condition) throw new Error(message); };
const normalized = value => value.replaceAll('\r\n', '\n');
const requireText = (name, expected) => {
  assert(normalized(read(name)).includes(expected), `${name} 缺少：${expected}`);
};

const viewport = readJson('1029-performance-viewports-result.json');
const masked = readJson('1020-performance-masked-device-result.json');
const redGreen = readJson('1032-performance-red-green-summary.json');
assert(viewport.entireAppAcceptanceCompleted === false, '三视口结果错误扩张为整体APP完成');
assert(masked.entireAppAcceptanceCompleted === false, '脱敏结果错误扩张为整体APP完成');
assert(viewport.deviceApiConfiguredThroughRealLoginPage === true, '设备地址未经真实登录页保存');
assert(viewport.adminLoginAndWarehouseSelectionVerified === true, 'admin真实登录选仓未完成');
assert(viewport.renderOverflowLogCount === 0, '三视口存在RenderFlex/overflow日志');
assert(JSON.stringify(viewport.viewports.map(row => row.name)) === JSON.stringify(['baseline', 'narrow360', 'wide432']), '三视口种类不完整');
for (const row of viewport.viewports) {
  assert(row.realDataReadBack === true && row.businessWriteSubmitted === false, `${row.name} 数据或写入边界不符`);
  assert(row.topHorizontalOutliers?.length === 0, `${row.name} 存在首屏横向越界`);
}
const requiredMaskedChecks = [
  'nonSuperAdminRealSalesAccount', 'nonZeroBusinessBaselineBeforeMasking',
  'apiNestedAmountsNullAndNonSensitiveCountsPreserved', 'realDeviceLoginAndWarehouseSelection',
  'maskedTopRealDeviceVerified', 'maskedTrendNoFakeZeroOrHighestMonthRealDeviceVerified',
  'maskedTop5RealDeviceVerified', 'originalRoleFieldGrantsRestoredThroughRealApi',
  'sameTokenReadsRealAmountsAfterRoleRestore', 'restoredAmountsRealDeviceVerified',
];
for (const key of requiredMaskedChecks) assert(masked.checks?.[key] === true, `金额脱敏缺少真实检查：${key}`);
assert(masked.authorization?.originalRoleFieldGrantsRestored === true, '原角色字段权限未恢复');
assert(masked.authorization?.temporaryPasswordPersistedInEvidence === false, '临时密码不得进入证据');
assert(masked.credentialsOrTokensIncluded === false, '脱敏证据不得包含凭据或token');
assert(masked.baseline?.amounts && Object.hasOwn(masked.baseline.amounts, 'overdueArBalance'), '脱敏基线缺少逾期应收');

requireText('1032-performance-service-test.log', 'BUILD SUCCESS');
requireText('1033-backend-full-test.log', 'BUILD SUCCESS');
requireText('1034-flutter-full-test.log', '+436: All tests passed!');
requireText('1035-flutter-analyze.log', 'No issues found!');
requireText('1037-backend-package.log', 'BUILD SUCCESS');
assert(redGreen.backendRed?.failures === 4 && redGreen.green?.flutterFullTests?.testsRun === 436, '先红后绿记录不完整');

const reportDir = path.join(repoRoot, 'backend/target/surefire-reports');
const backendTotals = { tests: 0, failures: 0, errors: 0, skipped: 0, reportFiles: 0 };
for (const file of fs.readdirSync(reportDir).filter(name => name.endsWith('.txt'))) {
  const text = fs.readFileSync(path.join(reportDir, file), 'utf8');
  const match = text.match(/Tests run: (\d+), Failures: (\d+), Errors: (\d+), Skipped: (\d+)/);
  if (!match) continue;
  backendTotals.tests += Number(match[1]);
  backendTotals.failures += Number(match[2]);
  backendTotals.errors += Number(match[3]);
  backendTotals.skipped += Number(match[4]);
  backendTotals.reportFiles++;
}
assert(backendTotals.tests > 0 && backendTotals.failures === 0 && backendTotals.errors === 0, '后端全量报告存在失败或为空');

const hashLines = read('1038-performance-installed-apk.sha256').trim().split(/\r?\n/);
const localHash = hashLines[0]?.trim().split(/\s+/)[1];
const deviceHash = hashLines[1]?.trim().split(/\s+/)[1];
const apkPath = path.join(repoRoot, 'sales_app/build/app/outputs/flutter-apk/app-debug.apk');
const rebuiltHash = createHash('sha256').update(fs.readFileSync(apkPath)).digest('hex');
assert(/^[a-f0-9]{64}$/.test(localHash) && localHash === deviceHash && rebuiltHash === localHash, '本地/设备/重算APK哈希不一致');

const publicEvent = ({ sequence, time, action, method, path: requestPath, upstreamStatus }) => ({
  sequence, time, action, method, path: requestPath, upstreamStatus,
});
const eventRows = read('response-drop-proxy-events.jsonl').trim().split(/\r?\n/).filter(Boolean).map(JSON.parse);
const between = (from, to) => eventRows
  .filter(row => row.time >= from && row.time <= to)
  .map(publicEvent);
const viewportEvents = between(viewport.startedAtUtc, viewport.finishedAtUtc);
const maskedEvents = between(masked.startedAtUtc, masked.finishedAtUtc);
const summaryPath = '/api/sales/app/performance/summary';
for (const [label, events] of [['三视口', viewportEvents], ['金额脱敏', maskedEvents]]) {
  assert(events.some(row => row.action === 'forward' && row.path === summaryPath), `${label}缺少设备代理业绩请求`);
  assert(events.some(row => row.action === 'response' && row.path === summaryPath && row.upstreamStatus === 200), `${label}缺少设备代理业绩200响应`);
}
const proxySummary = {
  date: '2026-11-12',
  viewportWindow: { startedAtUtc: viewport.startedAtUtc, finishedAtUtc: viewport.finishedAtUtc, events: viewportEvents },
  maskedWindow: { startedAtUtc: masked.startedAtUtc, finishedAtUtc: masked.finishedAtUtc, events: maskedEvents },
  fields: ['sequence', 'time', 'action', 'method', 'path', 'upstreamStatus'],
  requestOrResponseBodiesIncluded: false,
  credentialsOrTokensIncluded: false,
};
fs.writeFileSync(path.join(runtime, '1040-performance-prototype-proxy-summary.json'), `${JSON.stringify(proxySummary, null, 2)}\n`);

const screenshotsActuallyViewed = [
  '1031-device-api-reconfigured.png',
  '1021-performance-baseline-top.png', '1021-performance-baseline-trend.png', '1021-performance-baseline-rankings.png',
  '1024-performance-360dp-top.png', '1024-performance-360dp-trend.png', '1024-performance-360dp-rankings.png',
  '1027-performance-432dp-top.png', '1027-performance-432dp-trend.png', '1027-performance-432dp-rankings.png',
  '1016-performance-masked-top.png', '1017-performance-masked-trend.png',
  '1018-performance-masked-rankings.png', '1019-performance-restored-top.png',
];
const evidence = [
  '../../scripts/sales-app-performance-viewports-device.mjs',
  '../../scripts/sales-app-performance-masked-device-e2e.mjs',
  '../../scripts/sales-app-record-performance-prototype-results.mjs',
  '../../../../backend/src/main/java/com/erp/sales/app/SalesAppPerformanceService.java',
  '../../../../backend/src/test/java/com/erp/sales/app/SalesAppPerformanceServiceTest.java',
  '../../../../sales_app/lib/models/performance.dart',
  '../../../../sales_app/lib/ui/performance/performance_page.dart',
  '../../../../sales_app/test/performance_test.dart',
  '1032-performance-red-green-summary.json', '1032-performance-service-test.log',
  '1033-backend-full-test.log', '1034-flutter-full-test.log', '1035-flutter-analyze.log',
  '1036-performance-debug-apk-build.log', '1037-backend-package.log', '1038-performance-backend.log',
  '1038-performance-installed-apk.sha256', '1039-performance-viewports-run.log',
  '1042-performance-masked-run.log', '1040-performance-prototype-proxy-summary.json',
  '1029-performance-viewports-result.json', '1029-performance-viewports-logcat.log',
  '1031-device-api-reconfigured.xml', '1031-device-api-reconfigured.png',
  '1020-performance-masked-device-result.json',
  ...viewport.viewports.flatMap(row => {
    const prefix = row.top.replace(/-top\.png$/, '');
    return [`${prefix}-top.xml`, `${prefix}-top.png`, `${prefix}-trend.xml`, `${prefix}-trend.png`, `${prefix}-rankings.xml`, `${prefix}-rankings.png`];
  }),
  '1016-performance-masked-top.xml', '1016-performance-masked-top.png',
  '1017-performance-masked-trend.xml', '1017-performance-masked-trend.png',
  '1018-performance-masked-rankings.xml', '1018-performance-masked-rankings.png',
  '1019-performance-restored-top.xml', '1019-performance-restored-top.png',
];
const missing = evidence.filter(item => !fs.existsSync(path.join(runtime, item)));
assert(missing.length === 0, `缺少屏28新切片证据：${missing.join(', ')}`);
for (const screenshot of screenshotsActuallyViewed) assert(evidence.includes(screenshot), `实际查看截图未归档：${screenshot}`);

result.performancePrototypeViewportMaskAcceptance = {
  date: '2026-11-12',
  sliceCompleted: true,
  scope: '屏28真实逾期应收、字段脱敏、无歧义原型展示差异、基线/360dp/432dp真实设备页面检查及非超管撤权/恢复闭环；不冒充完整HTML视觉或整体APP验收',
  implementation: {
    overdueRule: '同一业务员、当前仓、数据范围内，非CANCELLED、unreceived_amount>0、due_date非空且早于今天的fin_ar未收金额合计；与期间无关',
    overdueField: 'overdueArBalance', overdueMaskPermission: 'VIEW_AR_BALANCE',
    returnTileUsesNegativeRedForPositiveValues: true, zeroOrNullReturnDoesNotInventNegative: true,
    receivableTileUsesAmberAndRealOverdueCaption: true,
    trendAverageAndHighestUseCurrencySymbol: true, goodsTop5UsesCurrencySymbol: true,
    customerAvatarUsesTwoCharactersAndPrototypePalette: true,
    customerRecoveryRateImplemented: false,
    customerRecoveryRateReason: '产品方案未定义分母和期间口径，继续展示真实订单数，不擅自创造财务公式',
  },
  tests: {
    backendRedFailuresBeforeImplementation: redGreen.backendRed.failures,
    backendPerformance: redGreen.green.backendPerformanceTests,
    backendFull: backendTotals,
    flutterPerformance: redGreen.green.flutterPerformanceTests,
    flutterFull: redGreen.green.flutterFullTests,
    flutterAnalyzeNoIssues: true,
    trendOverflow17PixelsCaughtAndFixed: true,
  },
  environment: {
    device: 'emulator-5554', applicationId: 'com.erp.sales.sales_app', buildType: 'debug',
    deviceApiBase: viewport.deviceApiBase, controlApiBase: 'http://127.0.0.1:18084/api',
    database: 'sales-app-e2e-20261101-g/e2e (isolated H2)', productionOr8080Used: false,
    currentDebugApkSha256: rebuiltHash, productionCodeChangedInThisAcceptanceSlice: true,
  },
  realDeviceViewports: viewport.viewports,
  realBaseline: viewport.baseline,
  maskedRealAccount: {
    username: masked.account.username, employeeCode: masked.account.employeeCode,
    roleCode: masked.account.roleCode, superAdmin: masked.account.superAdmin,
    authorization: masked.authorization, checks: masked.checks,
  },
  deviceProxySummary: '1040-performance-prototype-proxy-summary.json',
  screenshotsActuallyViewed,
  fullHtmlPrototypeVisualComparisonCompleted: false,
  remainingBoundaries: [
    '三视口页面检查与静态原型差异修复不等于逐像素完整HTML视觉对照',
    '客户回款率因口径未定义而未实现，客户榜继续显示真实订单数',
    '屏15正数逾期业务行与其他页面/视口仍未完成',
    '真实相机、外部地图、第三方推送继续人工验收',
    'MySQL、正式签名、真实手机GPS和实体硬件仍未验收',
  ],
  entireAppAcceptanceCompleted: false,
  evidence,
};
Object.assign(result.assertions, {
  performanceOverdueArBalanceRealApiAndDeviceVerified: true,
  performanceOtherViewportsVerified: true,
  performanceBaseline360432RealDevicePageChecksVerified: true,
  performanceMaskedAmountRealDeviceVerified: true,
  performanceOriginalRoleFieldGrantsRestored: true,
  performanceUnambiguousPrototypeDifferencesFixed: true,
  performanceCustomerRecoveryRateFormulaDefined: false,
  performanceFullPrototypeVisualVerified: false,
  performanceFullVisualAndOtherViewportsVerified: false,
  entireAppAcceptanceCompleted: false,
});
fs.writeFileSync(resultPath, `${JSON.stringify(result, null, 2)}\n`);
JSON.parse(read('clipboard-response-drop-device-result.json'));
const validation = {
  date: '2026-11-12', resultFile: path.basename(resultPath), jsonParsedAfterWrite: true,
  newEvidencePathCount: evidence.length, missingNewEvidencePaths: [],
  screenshotsActuallyViewedCount: screenshotsActuallyViewed.length,
  backendFullTests: backendTotals, flutterFullTests: 436,
  currentDebugApkSha256: rebuiltHash,
  performanceOtherViewportsVerified: result.assertions.performanceOtherViewportsVerified,
  performanceMaskedAmountRealDeviceVerified: result.assertions.performanceMaskedAmountRealDeviceVerified,
  performanceOriginalRoleFieldGrantsRestored: result.assertions.performanceOriginalRoleFieldGrantsRestored,
  performanceFullVisualAndOtherViewportsVerified: result.assertions.performanceFullVisualAndOtherViewportsVerified,
  entireAppAcceptanceCompleted: result.assertions.entireAppAcceptanceCompleted,
};
fs.writeFileSync(path.join(runtime, '1041-performance-prototype-result-validation.json'), `${JSON.stringify(validation, null, 2)}\n`);
console.log(JSON.stringify(validation, null, 2));
