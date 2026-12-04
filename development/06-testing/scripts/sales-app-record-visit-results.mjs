import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const runtime = path.join(repoRoot, 'development/06-testing/runtime/sales-app-e2e-20261101-g');
const resultPath = path.join(runtime, 'clipboard-response-drop-device-result.json');
const result = JSON.parse(fs.readFileSync(resultPath, 'utf8'));
const read = (name) => fs.readFileSync(path.join(runtime, name), 'utf8');
const publicEvent = ({ sequence, time, action, method, path: requestPath, upstreamStatus }) => ({
  sequence, time, action, method, path: requestPath, upstreamStatus,
});
const events = read('response-drop-proxy-events.jsonl').trim().split(/\r?\n/).map(JSON.parse)
  .filter((row) => row.time >= '2026-11-12T05:28:00.000Z'
    && (row.path === '/api/sales/app/visit/records'
      || row.path === '/api/sales/app/visit/detail'
      || row.path === '/api/sales/app/visit-plan/list'
      || row.path === '/api/sales/app/visit-plan/save'))
  .map(publicEvent);
const forwards = (requestPath) => events.filter((row) => row.path === requestPath && row.action.startsWith('forward'));
if (forwards('/api/sales/app/visit/records').length !== 3
  || forwards('/api/sales/app/visit/detail').length !== 1
  || forwards('/api/sales/app/visit-plan/save').length !== 1
  || forwards('/api/sales/app/visit-plan/list').length !== 3
  || events.some((row) => row.action === 'response' && row.upstreamStatus !== 200)) {
  throw new Error('拜访记录/计划代理请求次数或状态不符合本轮证据');
}
const proxySummary = {
  events,
  recordPeriodRequestCount: 3,
  recordDetailRequestCount: 1,
  planSaveRequestCount: 1,
  planListRequestCount: 3,
  allUpstreamResponsesSuccessful: true,
  sensitiveFieldsIncluded: false,
};
fs.writeFileSync(path.join(runtime, '915-visit-proxy-summary.json'), `${JSON.stringify(proxySummary, null, 2)}\n`);

const h2 = read('914-visit-final-h2.txt').replace(/\r\n/g, '\n');
for (const expected of [
  'THIS_WEEK   | 0           | 0                  | 0               | 0',
  'LAST_WEEK   | 3           | 3                  | 3               | 6',
  'THIS_MONTH  | 4           | 5                  | 4               | 9',
  'VR18E0FC0FEA13', 'ORDER,RECEIPT,RETURN', 'VPAB12EA00C54D',
  '1   | K000001', '2   | E2EC001', 'REMOVED_CUSTOMER_REMAINING_COUNT\n0',
  'PLAN_HEADER_COUNT\n1',
]) {
  if (!h2.includes(expected)) throw new Error(`拜访 H2 终检缺少：${expected}`);
}
const savedList = read('913-plan-saved-list-1114.xml');
if (!savedList.includes('E2E-PLAN-1114-REORDER')
  || savedList.indexOf('E2E New Store 1101') > savedList.indexOf('联调客户一')) {
  throw new Error('保存后的计划列表顺序或备注不符合预期');
}

const evidence = [
  '892-mine-for-visits.xml',
  '893-visit-records-this-week.xml', '893-visit-records-this-week.png',
  '894-visit-records-last-week.xml', '894-visit-records-last-week.png',
  '895-visit-records-this-month.xml', '895-visit-records-this-month.png',
  '896-visit-record-detail.xml', '896-visit-record-detail.png',
  '897-workbench-for-visit-plan.xml',
  '898-visit-plan-list.xml', '898-visit-plan-list.png',
  '899-visit-plan-edit-today.xml', '899-visit-plan-edit-today.png',
  '900-visit-plan-edit-1114.xml',
  '901-visit-customer-picker.xml', '901-visit-customer-picker.png',
  '902-plan-first-customer.xml', '903-visit-customer-picker-second.xml', '904-plan-two-customers.xml',
  '905-visit-customer-picker-third.xml', '906-plan-three-customers.xml', '906-plan-three-customers.png',
  '907-plan-reordered.xml', '907-plan-reordered.png',
  '908-plan-removed.xml', '908-plan-removed.png', '909-plan-ready-to-save.xml',
  '910-plan-other-date.xml', '911-plan-draft-restored.xml', '911-plan-draft-restored.png',
  '912-plan-save-return.xml', '912-plan-save-return.png',
  '913-plan-saved-list-1114.xml', '913-plan-saved-list-1114.png',
  '914-visit-final-h2.sql', '914-visit-final-h2.txt', '915-visit-proxy-summary.json',
  '../../scripts/sales-app-record-visit-results.mjs',
];
const missing = evidence.filter((item) => !fs.existsSync(path.join(runtime, item)));
if (missing.length) throw new Error(`缺少拜访证据：${missing.join(', ')}`);
const installedSha = read('852-handover-current-ip-installed-apk.sha256').trim().split(/\s+/)[0];
if (!/^[a-f0-9]{64}$/.test(installedSha)) throw new Error('设备内 APK SHA-256 格式不正确');

result.visitRecordsAndPlanAcceptance = {
  date: '2026-11-12',
  sliceCompleted: true,
  scope: '屏33本周/上周/本月真实期间与统计、同记录详情路由；屏34日期切换、按日期草稿、真实添加三家、上下调序、移除、保存与H2顺序终检；不扩展为完整视觉、其他视口或整体APP完成',
  environment: {
    device: 'emulator-5554', androidSdk: 28, applicationId: 'com.erp.sales.sales_app', buildType: 'debug',
    apiBase: 'http://172.18.0.67:18085/api', upstream: '127.0.0.1:18084',
    database: 'sales-app-e2e-20261101-g/e2e (isolated H2)', productionOr8080Used: false,
    currentDebugApkSha256: installedSha,
    productionCodeChangedInThisAcceptanceSlice: false,
  },
  records: {
    thisWeek: { validCount: 0, checkinOnlyCount: 0, completedCount: 0, plannedCount: 0, completionRate: null, realEmptyState: true },
    lastWeek: { validCount: 3, checkinOnlyCount: 3, completedCount: 3, plannedCount: 6, completionRate: 50 },
    thisMonth: { validCount: 4, checkinOnlyCount: 5, completedCount: 4, plannedCount: 9, completionRate: 44 },
    currentWeekEmptyDoesNotMeanHistoryMissing: true,
    lastWeekRecordKindsIncludeValidAndCheckinOnly: true,
    selectedMonthRecordId: 'VR18E0FC0FEA13',
    selectedMonthRecordRouteOpenedSameDetail: true,
    selectedRecordResults: ['ORDER', 'RECEIPT', 'RETURN'],
    selectedRecordPlanSource: 'SELF',
    h2SelectOnlyReadbackMatched: true,
  },
  planEdit: {
    initialDate: '2026-11-12', editedDate: '2026-11-14', otherDateVisited: '2026-11-15',
    addedOrder: ['E2EC001', 'E2EC002', 'K000001'],
    reorderedOrder: ['E2EC002', 'K000001', 'E2EC001'],
    removedCustomerCode: 'E2EC002',
    finalSubmittedOrder: ['K000001', 'E2EC001'],
    perDateDraftRestoredAfterDateRoundTrip: true,
    remark: 'E2E-PLAN-1114-REORDER',
    planId: 'VPAB12EA00C54D', source: 'SELF', savedItemCount: 2,
    savedStatuses: ['PENDING', 'PENDING'], savedSequences: [1, 2],
    removedCustomerRemainingCount: 0, planHeaderCount: 1,
    saveApiRequestCount: 1, saveUpstreamStatus: 200,
    postSaveListReloadedAndDisplayedSameOrder: true,
    directSqlBusinessMutationUsed: false,
  },
  screenshotsActuallyViewed: [
    '893-visit-records-this-week.png', '894-visit-records-last-week.png', '895-visit-records-this-month.png',
    '896-visit-record-detail.png', '898-visit-plan-list.png', '899-visit-plan-edit-today.png',
    '901-visit-customer-picker.png', '906-plan-three-customers.png', '907-plan-reordered.png',
    '908-plan-removed.png', '911-plan-draft-restored.png', '912-plan-save-return.png', '913-plan-saved-list-1114.png',
  ],
  remainingBoundaries: [
    '屏33/34完整视觉和其他视口尚未系统验收',
    '本切片未重新执行真实相机、真实手机GPS、外部地图或第三方推送',
    '本周空态只代表当前隔离库2026-11-09至2026-11-12无记录',
  ],
  entireAppAcceptanceCompleted: false,
  evidence,
};
Object.assign(result.assertions, {
  visitRecordsThreePeriodsStatsAndDetailRealDeviceVerified: true,
  visitRecordsCurrentWeekRealEmptyStateVerified: true,
  visitPlanDateDraftReorderRemoveSaveRealDeviceVerified: true,
  visitPlanSavedOrderAndRemovalH2Verified: true,
  visitPlanSaveExactlyOneRealApiRequestObserved: true,
  visitRecordAndPlanFullVisualAndOtherViewportsVerified: false,
  entireAppAcceptanceCompleted: false,
});
fs.writeFileSync(resultPath, `${JSON.stringify(result, null, 2)}\n`);
JSON.parse(read('clipboard-response-drop-device-result.json'));
const validation = {
  date: '2026-11-12', resultFile: path.basename(resultPath), jsonParsedAfterWrite: true,
  newEvidencePathCount: evidence.length, missingNewEvidencePaths: [],
  visitRecordsThreePeriodsStatsAndDetailRealDeviceVerified: result.assertions.visitRecordsThreePeriodsStatsAndDetailRealDeviceVerified,
  visitPlanSavedOrderAndRemovalH2Verified: result.assertions.visitPlanSavedOrderAndRemovalH2Verified,
  entireAppAcceptanceCompleted: result.assertions.entireAppAcceptanceCompleted,
  currentDebugApkSha256: installedSha,
};
fs.writeFileSync(path.join(runtime, '916-visit-result-validation.json'), `${JSON.stringify(validation, null, 2)}\n`);
console.log(JSON.stringify(validation, null, 2));
