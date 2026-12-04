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
const customerName = '联调客户二';
const receiptNo = 'SK202611100001';
const arNo = 'AR202611100001';

const clipboard = read('969-receipt-chinese-customer2-clipboard.txt');
if (!clipboard.includes('hasPrimaryClip=true') || !clipboard.includes(`text[0]=${customerName}`)) {
  throw new Error('APP UID 下系统剪贴板未精确设置为联调客户二');
}
const opened = read('969-receipt-filter-open.xml');
const openedInput = opened.match(/<node[^>]*class="android.widget.EditText"[^>]*>/)?.[0];
if (!openedInput?.includes('focused="true"') || !openedInput.includes('text=""')) {
  throw new Error('查询弹层输入框未真实聚焦或不是空白初始状态');
}
const pasted = read('971-receipt-chinese-pasted.xml');
const pastedInput = pasted.match(/<node[^>]*class="android.widget.EditText"[^>]*>/)?.[0];
if (!pastedInput?.includes(`text="${customerName}"`) || !pastedInput.includes('focused="true"')) {
  throw new Error('真实 Ctrl+V 后 EditText.text 不等于联调客户二');
}

const resultXml = read('972-receipt-chinese-filter-result.xml');
const descriptions = [...resultXml.matchAll(/content-desc="([^"]*)"/g)].map((match) => match[1]);
if (!descriptions.includes(`查询：${customerName}`)) throw new Error('页面未显示中文客户名称筛选 chip');
const cards = descriptions.filter((text) => text.includes('SK2026'));
if (cards.length !== 1) throw new Error(`中文筛选结果应收记录不是恰好 1 张：${cards.length}`);
const card = cards[0];
for (const expected of [receiptNo, arNo, customerName, '6.00', '待确认到账', '微信']) {
  if (!card.includes(expected)) throw new Error(`筛选结果缺少真实字段：${expected}`);
}
if (card.includes('联调客户一') || resultXml.includes('SK202611120039')) {
  throw new Error('中文客户二筛选结果混入其他客户收款记录');
}

const network = JSON.parse(read('973-receipt-chinese-filter-network.json'));
const lastResponse = network.findLast((event) => event.action === 'response'
  && event.method === 'POST' && event.path === '/api/sales/app/receipt/page');
const lastForward = network.findLast((event) => event.action === 'forward'
  && event.method === 'POST' && event.path === '/api/sales/app/receipt/page');
if (lastResponse?.upstreamStatus !== 200 || !lastForward || lastForward.sequence >= lastResponse.sequence) {
  throw new Error('中文筛选缺少同一真实请求链的 HTTP 200 响应证据');
}
if (network.some((event) => Object.keys(event).some((key) => !['sequence', 'time', 'action', 'method', 'path', 'upstreamStatus'].includes(key)))) {
  throw new Error('网络证据包含允许字段之外的内容');
}

const evidence = [
  '964-receipt-current.xml', 'screenshots/964-receipt-current.png',
  '965-receipt-home.xml', '966-receipt-customers.xml', '967-receipt-mine.xml', '968-receipt-list.xml',
  '969-receipt-chinese-customer2-clipboard.txt', '969-receipt-filter-open.xml',
  '971-receipt-chinese-pasted.xml', 'screenshots/971-receipt-chinese-pasted.png',
  '972-receipt-chinese-filter-result.xml', 'screenshots/972-receipt-chinese-filter-result.png',
  '973-receipt-chinese-filter-network.json',
  '../../../../development/06-testing/scripts/android-clipboard-probe/ClipboardProbe.java',
];
const missing = evidence.filter((name) => !fs.existsSync(path.resolve(runtimeDir, name)));
if (missing.length) throw new Error(`证据文件缺失：${missing.join(', ')}`);

const result = JSON.parse(read('clipboard-response-drop-device-result.json'));
result.receiptChineseCustomerNameFilterAcceptance = {
  date: '2026-11-12',
  sliceCompleted: true,
  scope: '屏18真实设备中文客户名称输入、真实接口筛选及结果排他性；不扩展为屏17/18完整视觉、其他视口或整体APP完成',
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
  navigation: 'APP工作台保留隔离会话，经我的→收款记录进入真实列表并打开查询收款记录弹层',
  input: {
    clipboardSetAndReadBackUnderAppUid: true,
    clipboardText: customerName,
    keycodePaste279DidNotPopulateFlutterInput: true,
    successfulMethod: 'real /dev/input/event2 Ctrl+V sequence: Ctrl down/up + V down/up with SYN events',
    focusedEditTextTextAfterPaste: customerName,
    dartControllerOrApiParameterUsedAsInputSubstitute: false,
  },
  network: {
    method: 'POST',
    path: '/api/sales/app/receipt/page',
    forwardSequence: lastForward.sequence,
    responseSequence: lastResponse.sequence,
    upstreamStatus: lastResponse.upstreamStatus,
    safeMetadataOnly: true,
  },
  result: {
    filterChip: `查询：${customerName}`,
    visibleReceiptCardCount: cards.length,
    receiptNo,
    arNo,
    customerName,
    amount: 6.0,
    paymentMethod: 'WECHAT',
    status: '待确认到账',
    otherCustomerReceiptsExcluded: true,
  },
  screenshotsActuallyViewed: [
    'screenshots/971-receipt-chinese-pasted.png',
    'screenshots/972-receipt-chinese-filter-result.png',
  ],
  directSqlBusinessMutationUsed: false,
  fullVisualAndOtherViewportsVerified: false,
  entireAppAcceptanceCompleted: false,
  evidence,
};

if (result.receiptResultListAndCancellationAcceptance?.receiptList) {
  result.receiptResultListAndCancellationAcceptance.receiptList.customerNameChineseDeviceInputVerified = true;
  const boundaries = result.receiptResultListAndCancellationAcceptance.remainingBoundaries;
  if (Array.isArray(boundaries)) {
    result.receiptResultListAndCancellationAcceptance.remainingBoundaries = boundaries
      .filter((item) => item !== '中文客户名称因ADB中文输入限制尚未完成设备筛选，不记作通过');
  }
}
Object.assign(result.assertions, {
  receiptChineseCustomerNameDeviceFilterVerified: true,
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
  pastedEditTextText: customerName,
  filteredReceiptCardCount: cards.length,
  receiptNo,
  arNo,
  amount: 6.0,
  httpStatus: lastResponse.upstreamStatus,
  receiptChineseCustomerNameDeviceFilterVerified: reparsed.assertions.receiptChineseCustomerNameDeviceFilterVerified,
  receiptFullVisualAndOtherViewportsVerified: reparsed.assertions.receiptFullVisualAndOtherViewportsVerified,
  entireAppAcceptanceCompleted: reparsed.assertions.entireAppAcceptanceCompleted,
};
fs.writeFileSync(path.join(runtimeDir, '974-receipt-chinese-filter-result-validation.json'), `${JSON.stringify(validation, null, 2)}\n`);
console.log(JSON.stringify(validation, null, 2));
