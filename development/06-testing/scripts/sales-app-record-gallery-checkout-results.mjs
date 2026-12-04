import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('必须显式设置 SALES_APP_E2E_ISOLATED=YES；禁止对真实环境归档');
}

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const runtimeDir = path.resolve(scriptDir, '../runtime/sales-app-e2e-20261101-g');
const resultPath = path.join(runtimeDir, 'clipboard-response-drop-device-result.json');
const proxyPath = path.join(runtimeDir, 'response-drop-proxy-events.jsonl');
const read = (name) => fs.readFileSync(path.join(runtimeDir, name), 'utf8');
const publicEvent = ({ sequence, time, action, method, path: requestPath, upstreamStatus }) => ({
  sequence,
  time,
  action,
  method,
  path: requestPath,
  upstreamStatus,
});

const customerObjectKey = 'SALES_APP/E2ES001/CUSTOMER/2026-11-12/baca5a14f4594a5bba5719717a1ce704.jpg';
const visitObjectKey = 'SALES_APP/E2ES001/VISIT/2026-11-12/5229b9b4222b4df8b671b6e67bd8f66e.jpg';
const relevantPaths = new Set([
  '/api/sales/app/upload/image',
  '/api/sales/app/customer-apply/submit',
  '/api/sales/app/customer-apply/page',
  '/api/sales/app/customer-apply/detail',
  '/api/sales/app/visit/checkin',
  '/api/sales/app/visit/checkout',
  '/api/sales/app/visit/detail',
  `/api/uploads/${customerObjectKey}`,
  `/api/uploads/${visitObjectKey}`,
]);
const events = read('response-drop-proxy-events.jsonl')
  .split(/\r?\n/)
  .filter(Boolean)
  .map((line) => JSON.parse(line))
  .filter((event) => event.sequence >= 80 && relevantPaths.has(event.path))
  .map(publicEvent);
const responsesFor = (requestPath, method) => events.filter(
  (event) => event.action === 'response'
    && event.path === requestPath
    && (!method || event.method === method)
    && event.upstreamStatus === 200,
);
const requireResponse = (requestPath, method, minimum = 1) => {
  const count = responsesFor(requestPath, method).length;
  if (count < minimum) throw new Error(`缺少真实 200 响应：${method} ${requestPath}，实际 ${count}`);
};
requireResponse('/api/sales/app/upload/image', 'POST', 2);
requireResponse('/api/sales/app/customer-apply/submit', 'POST');
requireResponse('/api/sales/app/customer-apply/detail', 'POST');
requireResponse('/api/sales/app/visit/checkin', 'POST');
requireResponse('/api/sales/app/visit/checkout', 'POST');
requireResponse('/api/sales/app/visit/detail', 'POST');
requireResponse(`/api/uploads/${customerObjectKey}`, 'GET', 2);
// 详情沿用列表已缓存的图片时不会产生第二次 GET；一次真实 200 加详情可视回读即可。
requireResponse(`/api/uploads/${visitObjectKey}`, 'GET');

const proxySummary = {
  date: '2026-11-12',
  source: path.basename(proxyPath),
  selection: 'sequence >= 80 and only the customer-apply/visit/upload paths used by this slice',
  publicFieldsOnly: ['sequence', 'time', 'action', 'method', 'path', 'upstreamStatus'],
  sensitiveFieldsIncluded: false,
  requestOrResponseBodiesIncluded: false,
  credentialsIncluded: false,
  customerApplyNo: 'CAPP202611120001',
  visitRecordId: 'VRC3BF7F458C49',
  customerObjectKey,
  visitObjectKey,
  events,
};
fs.writeFileSync(
  path.join(runtimeDir, '949-gallery-checkout-proxy-summary.json'),
  `${JSON.stringify(proxySummary, null, 2)}\n`,
);

const h2 = read('948-gallery-checkout-final-h2.txt').replace(/\r\n/g, '\n');
for (const expected of [
  'CAPP202611120001 | E2E_Gallery_Store_1112',
  'PENDING | E2ES001',
  customerObjectKey,
  'VRC3BF7F458C49 | E2EC001       | E2ES001       | COMPLETED | 1',
  'COMMUNICATION | E2E_Gallery_Visit_1112',
  visitObjectKey,
  'PIB61DFB8FD2D6 | E2EC001       | COMPLETED | VRC3BF7F458C49',
  'CHECKOUT_RECORD_COUNT\n1',
  'VISIT_PHOTO_COUNT\n1',
  'PENDING_APPLY_COUNT\n1',
]) {
  if (!h2.includes(expected)) throw new Error(`相册/离店 H2 终检缺少：${expected}`);
}
for (const log of ['924-customer-apply-overflow-green.log', '926-gallery-fix-full-test.log']) {
  const content = read(log);
  if (!content.includes('All tests passed!')) throw new Error(`测试日志未通过：${log}`);
}
if (!read('923-customer-apply-overflow-red.log').includes('RenderFlex overflowed by 16 pixels')) {
  throw new Error('缺少修复前真实溢出红灯证据');
}
if (!read('925-gallery-fix-analyze.log').includes('No issues found!')) {
  throw new Error('Flutter analyze 未通过');
}
if (!read('927-gallery-fix-apk-build.log').includes('Built build\\app\\outputs\\flutter-apk\\app-debug.apk')) {
  throw new Error('APK 构建日志未通过');
}
const localApkSha = read('928-gallery-fix-local-apk.sha256').match(/[a-f0-9]{64}/i)?.[0]?.toLowerCase();
const installedApkSha = read('928-gallery-fix-installed-apk.sha256').match(/[a-f0-9]{64}/i)?.[0]?.toLowerCase();
if (!localApkSha || localApkSha !== installedApkSha) throw new Error('本地与设备内 APK SHA-256 不一致');

const evidence = [
  '920-customer-apply-photo.xml', '920-customer-apply-photo.png',
  '921-apply-system-gallery.xml', '921-apply-system-gallery.png',
  '922-apply-gallery-uploaded.xml', '922-apply-gallery-uploaded.png',
  '923-customer-apply-overflow-red.log', '924-customer-apply-overflow-green.log',
  '925-gallery-fix-analyze.log', '926-gallery-fix-full-test.log',
  '927-gallery-fix-apk-build.log', '928-gallery-fix-local-apk.sha256',
  '928-gallery-fix-apk-install.log', '928-gallery-fix-installed-apk.sha256',
  '930-apply-layout-fixed.xml', '930-apply-layout-fixed.png',
  '931-apply-submit-result.xml', '931-apply-submit-result.png',
  '932-apply-progress-list.xml', '932-apply-progress-list.png',
  '933-apply-progress-photo.xml', '933-apply-progress-photo.png',
  '934-apply-photo-loaded.xml', '934-apply-photo-loaded.png',
  '936-customers-for-quick-visit.xml', '937-quick-visit-added.xml',
  '938-today-quick-plan.xml', '939-visit-checkin-gallery.xml',
  '940-visit-checkin-success.xml', '940-visit-checkin-success.png',
  '941-visit-result-gallery.xml', '942-visit-system-gallery.xml',
  '942-visit-system-gallery.png', '943-visit-gallery-uploaded.xml',
  '943-visit-gallery-uploaded.png', '944-visit-checkout-ready.xml',
  '944-visit-checkout-ready.png', '945-visit-checkout-result.xml',
  '945-visit-checkout-result.png', '946-visit-plan-completed.xml',
  '947-visit-detail-gallery.xml', '947-visit-detail-gallery.png',
  '948-gallery-checkout-final-h2.sql', '948-gallery-checkout-final-h2.txt',
  '949-gallery-checkout-proxy-summary.json',
];
const missing = evidence.filter((name) => !fs.existsSync(path.join(runtimeDir, name)));
if (missing.length) throw new Error(`证据文件缺失：${missing.join(', ')}`);

const result = JSON.parse(read('clipboard-response-drop-device-result.json'));
result.environment.apiBase = 'http://172.18.0.67:18085/api';
result.environment.apkSha256 = installedApkSha;
result.environment.apkInstalled = true;
result.galleryCheckoutAcceptance = {
  date: '2026-11-12',
  sliceCompleted: true,
  environment: 'emulator-5554 -> 18085 response proxy -> 18084 isolated backend -> g isolated H2',
  customerApply: {
    applyNo: 'CAPP202611120001',
    status: 'PENDING',
    systemDocumentsUiUsed: true,
    realUploadHttp200: true,
    authenticatedImageReadbackHttp200Count: responsesFor(`/api/uploads/${customerObjectKey}`, 'GET').length,
    objectKey: customerObjectKey,
    submittedThroughRealApi: true,
    detailReadbackVerified: true,
    approvedOrCustomerCreated: false,
    pendingH2Verified: true,
  },
  layoutFix: {
    defect: 'Existing-photo action Row overflowed on narrow device',
    deviceOverflowPixels: 13,
    widgetRegressionOverflowPixels: 16,
    fix: 'Fixed-width Row changed to Wrap with spacing/runSpacing',
    redThenGreenRegressionVerified: true,
    flutterAnalyzePassed: true,
    flutterFullTestsPassed: 434,
    debugApkBuildPassed: true,
    localAndInstalledApkSha256: installedApkSha,
  },
  visit: {
    recordId: 'VRC3BF7F458C49',
    customerCode: 'E2EC001',
    quickAddedFromRealCustomerList: true,
    nativeSingleLocationCheckinVerified: true,
    systemDocumentsUiUsed: true,
    realUploadHttp200: true,
    objectKey: visitObjectKey,
    result: 'COMMUNICATION',
    communication: 'E2E_Gallery_Visit_1112',
    nativeSingleLocationCheckoutVerified: true,
    status: 'COMPLETED',
    validVisit: true,
    planItemStatus: 'COMPLETED',
    scenePhotoCount: 1,
    detailCommunicationPhotoAndLocationsReadbackVerified: true,
    authenticatedImageReadbackHttp200Count: responsesFor(`/api/uploads/${visitObjectKey}`, 'GET').length,
    h2Verified: true,
  },
  directSqlBusinessMutationUsed: false,
  productionOr8080Used: false,
  realCameraCaptureVerified: false,
  fullVisualAndOtherViewportsVerified: false,
  entireAppAcceptanceCompleted: false,
  evidence,
};
Object.assign(result.assertions, {
  customerApplyGalleryUploadSubmitAndReadbackVerified: true,
  customerApplyPendingNotApprovedOrCreatedH2Verified: true,
  visitGalleryUploadCheckoutDetailVerified: true,
  visitGalleryCheckoutPlanPhotoLocationH2Verified: true,
  galleryActionOverflowRegressionFixedAndDeviceVerified: true,
  flutterFull434TestsPassed: true,
  galleryCheckoutFullVisualAndOtherViewportsVerified: false,
  entireAppAcceptanceCompleted: false,
});
fs.writeFileSync(resultPath, `${JSON.stringify(result, null, 2)}\n`);
const reparsed = JSON.parse(read('clipboard-response-drop-device-result.json'));
const validation = {
  date: '2026-11-12',
  resultFile: path.basename(resultPath),
  jsonParsedAfterWrite: true,
  newEvidencePathCount: evidence.length,
  missingNewEvidencePaths: evidence.filter((name) => !fs.existsSync(path.join(runtimeDir, name))),
  customerApplyGalleryUploadSubmitAndReadbackVerified: reparsed.assertions.customerApplyGalleryUploadSubmitAndReadbackVerified,
  visitGalleryUploadCheckoutDetailVerified: reparsed.assertions.visitGalleryUploadCheckoutDetailVerified,
  flutterFull434TestsPassed: reparsed.assertions.flutterFull434TestsPassed,
  entireAppAcceptanceCompleted: reparsed.assertions.entireAppAcceptanceCompleted,
  currentDebugApkSha256: reparsed.environment.apkSha256,
};
fs.writeFileSync(
  path.join(runtimeDir, '950-gallery-checkout-result-validation.json'),
  `${JSON.stringify(validation, null, 2)}\n`,
);
console.log(JSON.stringify(validation, null, 2));
