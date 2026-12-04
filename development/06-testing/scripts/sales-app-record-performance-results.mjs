import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const runtime = path.join(repoRoot, 'development/06-testing/runtime/sales-app-e2e-20261101-g');
const resultPath = path.join(runtime, 'clipboard-response-drop-device-result.json');
const result = JSON.parse(fs.readFileSync(resultPath, 'utf8'));
const read = (name) => fs.readFileSync(path.join(runtime, name), 'utf8');
const eventRows = read('response-drop-proxy-events.jsonl').trim().split(/\r?\n/).map(JSON.parse);
const publicEvent = ({ sequence, time, action, method, path: requestPath, upstreamStatus }) => ({
  sequence, time, action, method, path: requestPath, upstreamStatus,
});
const summaryPath = '/api/sales/app/performance/summary';
const lastArmIndex = eventRows.findLastIndex((row) => row.action === 'armed-drop-next' && row.path === summaryPath);
if (lastArmIndex < 0) throw new Error('缺少业绩首屏断流武装事件');
const lastArmTime = eventRows[lastArmIndex].time;
const periodEvents = eventRows
  .filter((row) => row.path === summaryPath && row.time >= '2026-11-12T05:09:00.000Z' && row.time < lastArmTime)
  .map(publicEvent);
const dropEvents = eventRows.slice(lastArmIndex)
  .filter((row) => row.path === summaryPath || row.action === 'passthrough')
  .map(publicEvent);
const periodRequests = periodEvents.filter((row) => row.action === 'forward');
const droppedRequests = dropEvents.filter((row) => row.action === 'forward-will-drop-response');
const successfulRetries = dropEvents.filter((row) => row.action === 'response' && row.upstreamStatus === 200);
if (periodRequests.length !== 6 || periodEvents.some((row) => row.action === 'response' && row.upstreamStatus !== 200)) {
  throw new Error('业绩期间/刷新代理事件数量或状态不符合本轮证据');
}
if (droppedRequests.length !== 1 || successfulRetries.length !== 1) {
  throw new Error('业绩断流与手动重试不是各一次');
}
const proxySummary = {
  periodAndPrerefreshEvents: periodEvents,
  responseDropAndManualRetryEvents: dropEvents,
  successfulPeriodOrPrerefreshRequestCount: periodRequests.length,
  droppedRequestCount: droppedRequests.length,
  successfulManualRetryCount: successfulRetries.length,
  sensitiveFieldsIncluded: false,
};
fs.writeFileSync(path.join(runtime, '890-performance-proxy-summary.json'), `${JSON.stringify(proxySummary, null, 2)}\n`);

const h2 = read('889-performance-final-h2.txt');
for (const expected of [
  'MONTH       | 2026-11-01  | 2026-11-12 | 117.40       | 111.40       | 34.00         | 72.00',
  'LAST_MONTH  | 2026-10-01  | 2026-10-31 | 0            | 0            | 0             | 0',
  'QUARTER     | 2026-10-01  | 2026-11-12 | 117.40       | 111.40       | 34.00         | 72.00',
  'YEAR        | 2026-01-01  | 2026-11-12 | 117.40       | 111.40       | 34.00         | 72.00',
  'E2EC001', '83.40', '41', 'E2EC002', '34.00', 'E2EG001', '117.40', '10.70', '5.40',
]) {
  if (!h2.includes(expected)) throw new Error(`业绩 H2 终检缺少：${expected}`);
}
const restored = read('887-performance-refresh-restored.xml');
if (!restored.includes('净销售额') || !restored.includes('117.40') || restored.includes('无法连接服务器')) {
  throw new Error('业绩手动重试后的设备回读不符合预期');
}

const evidence = [
  '877-performance-month.xml', '877-performance-month.png',
  '878-performance-last-month.xml', '878-performance-last-month.png',
  '879-performance-last-month-bottom.xml', '879-performance-last-month-bottom.png',
  '880-performance-scrolled-top.xml',
  '881-performance-quarter.xml', '881-performance-quarter.png',
  '882-performance-year.xml', '882-performance-year.png',
  '883-performance-month-restored.xml',
  '884-performance-month-rankings.xml', '884-performance-month-rankings.png',
  '885-performance-before-refresh.xml',
  '886-performance-drop-armed.json',
  '886-performance-refresh-error.xml', '886-performance-refresh-error.png',
  '887-performance-refresh-restored.xml', '887-performance-refresh-restored.png',
  '887-performance-proxy-status.json',
  '888-performance-caliber-dialog.xml', '888-performance-caliber-dialog.png',
  '889-performance-final-h2.sql', '889-performance-final-h2.txt',
  '890-performance-proxy-summary.json',
  '../../scripts/sales-app-record-performance-results.mjs',
];
const missing = evidence.filter((item) => !fs.existsSync(path.join(runtime, item)));
if (missing.length) throw new Error(`缺少业绩证据：${missing.join(', ')}`);
const installedSha = read('852-handover-current-ip-installed-apk.sha256').trim().split(/\s+/)[0];
if (!/^[a-f0-9]{64}$/.test(installedSha)) throw new Error('设备内 APK SHA-256 格式不正确');

result.performanceAcceptance = {
  date: '2026-11-12',
  sliceCompleted: true,
  scope: '屏28四期间、六月趋势、本月非空Top5、上月真实空态、口径弹层及首屏断流手动重试；不扩展为完整视觉、其他视口或整体APP完成',
  environment: {
    device: 'emulator-5554', androidSdk: 28, applicationId: 'com.erp.sales.sales_app', buildType: 'debug',
    apiBase: 'http://172.18.0.67:18085/api', upstream: '127.0.0.1:18084',
    database: 'sales-app-e2e-20261101-g/e2e (isolated H2)', productionOr8080Used: false,
    currentDebugApkSha256: installedSha,
    productionCodeChangedInThisAcceptanceSlice: false,
  },
  realPeriods: {
    month: { orderAmount: 117.4, signedSales: 111.4, returnAmount: 34, netSales: 77.4, receiptAmount: 72, arBalance: 5.4 },
    lastMonth: { orderAmount: 0, signedSales: 0, returnAmount: 0, netSales: 0, receiptAmount: 0, arBalance: 5.4 },
    quarter: { orderAmount: 117.4, signedSales: 111.4, returnAmount: 34, netSales: 77.4, receiptAmount: 72, arBalance: 5.4 },
    year: { orderAmount: 117.4, signedSales: 111.4, returnAmount: 34, netSales: 77.4, receiptAmount: 72, arBalance: 5.4 },
    signedMinusReturnEqualsNetSales: true,
    arBalanceIsCurrentSnapshotAndDoesNotZeroForLastMonth: true,
    monthQuarterYearUseSameUnderlyingBusinessDataset: true,
    monthQuarterYearClaimedAsIndependentDatasets: false,
    h2SelectOnlyReadbackMatched: true,
  },
  trendAndRankings: {
    sixMonthLabels: ['6月', '7月', '8月', '9月', '10月', '11月'],
    nonzeroMonthsInH2: ['2026-11'], monthlyAverage: 19.57, highestMonthAmount: 117.4,
    currentMonthCustomers: [
      { customerCode: 'E2EC001', customerName: '联调客户一', orderAmount: 83.4, orderCount: 41 },
      { customerCode: 'E2EC002', customerName: '联调客户二', orderAmount: 34, orderCount: 1 },
    ],
    currentMonthGoods: [{ goodsCode: 'E2EG001', goodsName: '联调饮用水', orderAmount: 117.4, totalQty: 10.7 }],
    lastMonthApprovedOrderCount: 0,
    lastMonthCustomerAndGoodsTop5RealEmptyStatesVisible: true,
  },
  responseDropRealDevice: {
    armedOnlyForPath: summaryPath, droppedUpstreamStatus: 200,
    visibleError: '无法连接服务器，请检查网络后重试', manualRetryButtonVisible: true,
    manualRetryUpstreamStatus: 200, sameMonthMetricsRestored: true,
    proxyPassRestoredAndDropNextPathEmpty: true,
    proxySummaryContainsOnlyNonSensitiveFields: true,
  },
  caliberHelpDialogRealDeviceVerified: true,
  screenshotsActuallyViewed: [
    '877-performance-month.png', '878-performance-last-month.png', '879-performance-last-month-bottom.png',
    '881-performance-quarter.png', '882-performance-year.png', '884-performance-month-rankings.png',
    '886-performance-refresh-error.png', '887-performance-refresh-restored.png', '888-performance-caliber-dialog.png',
  ],
  remainingBoundaries: [
    '屏28完整视觉和其他视口尚未系统验收',
    '金额字段脱敏仅保留既有Widget测试，本轮真实设备仍为有金额权限账号',
    '本月、本季、本年数值相同不是三个独立业务数据集',
    '真实相机、外部地图、第三方推送继续人工验收',
  ],
  entireAppAcceptanceCompleted: false,
  evidence,
};
Object.assign(result.assertions, {
  performanceFourPeriodRealDeviceVerified: true,
  performanceCurrentMonthNonEmptyTop5RealDeviceAndH2Verified: true,
  performanceLastMonthRealEmptyTop5AndCurrentArSnapshotVerified: true,
  performanceSixMonthTrendRealDeviceAndH2Verified: true,
  performanceResponseDropAndManualRetryRealDeviceVerified: true,
  performanceCaliberHelpRealDeviceVerified: true,
  performanceFullVisualAndOtherViewportsVerified: false,
  performanceMaskedAmountRealDeviceVerified: false,
  entireAppAcceptanceCompleted: false,
});
fs.writeFileSync(resultPath, `${JSON.stringify(result, null, 2)}\n`);
JSON.parse(read('clipboard-response-drop-device-result.json'));
const validation = {
  date: '2026-11-12', resultFile: path.basename(resultPath), jsonParsedAfterWrite: true,
  newEvidencePathCount: evidence.length, missingNewEvidencePaths: [],
  performanceCurrentMonthNonEmptyTop5RealDeviceAndH2Verified: result.assertions.performanceCurrentMonthNonEmptyTop5RealDeviceAndH2Verified,
  performanceResponseDropAndManualRetryRealDeviceVerified: result.assertions.performanceResponseDropAndManualRetryRealDeviceVerified,
  entireAppAcceptanceCompleted: result.assertions.entireAppAcceptanceCompleted,
  currentDebugApkSha256: installedSha,
};
fs.writeFileSync(path.join(runtime, '891-performance-result-validation.json'), `${JSON.stringify(validation, null, 2)}\n`);
console.log(JSON.stringify(validation, null, 2));
