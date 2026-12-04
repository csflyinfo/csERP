import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('必须显式设置 SALES_APP_E2E_ISOLATED=YES；禁止读取或归档真实环境网络日志');
}

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const runtimeDir = path.resolve(scriptDir, '../runtime/sales-app-e2e-20261101-g');
const inputPath = path.join(runtimeDir, 'response-drop-proxy-events.jsonl');
const outputPath = path.join(runtimeDir, '994-receipt-viewport-network.json');
const startTime = '2026-11-12T08:20:00.000Z';
const allowedPaths = new Set([
  '/api/sales/app/receipt/create',
  '/api/sales/app/receipt/cancel',
  '/api/sales/app/receipt/page',
]);
const allowedKeys = ['sequence', 'time', 'action', 'method', 'path', 'upstreamStatus'];
const events = [];
const input = readline.createInterface({
  input: fs.createReadStream(inputPath, { encoding: 'utf8' }),
  crlfDelay: Infinity,
});
let lineNumber = 0;
for await (const line of input) {
  lineNumber += 1;
  if (!line.trim()) continue;
  let event;
  try {
    event = JSON.parse(line);
  } catch {
    throw new Error(`代理日志第 ${lineNumber} 行不是有效 JSON`);
  }
  if (typeof event.time !== 'string' || event.time < startTime || !allowedPaths.has(event.path)) continue;
  const safe = {};
  for (const key of allowedKeys) {
    if (event[key] !== undefined) safe[key] = event[key];
  }
  events.push(safe);
}

for (const pathName of ['/api/sales/app/receipt/create', '/api/sales/app/receipt/cancel']) {
  const forward = events.findLast((event) => event.action === 'forward' && event.path === pathName);
  const response = events.findLast((event) => event.action === 'response' && event.path === pathName);
  if (!forward || !response || response.upstreamStatus !== 200 || forward.sequence >= response.sequence) {
    throw new Error(`缺少 ${pathName} 的真实 HTTP 200 请求/响应链`);
  }
}
if (events.some((event) => Object.keys(event).some((key) => !allowedKeys.includes(key)))) {
  throw new Error('网络摘要包含白名单之外的字段');
}
fs.writeFileSync(outputPath, `${JSON.stringify(events, null, 2)}\n`);
const reparsed = JSON.parse(fs.readFileSync(outputPath, 'utf8'));
console.log(JSON.stringify({
  output: path.basename(outputPath),
  eventCount: reparsed.length,
  createResponses: reparsed.filter((event) => event.action === 'response' && event.path === '/api/sales/app/receipt/create').map((event) => event.upstreamStatus),
  cancelResponses: reparsed.filter((event) => event.action === 'response' && event.path === '/api/sales/app/receipt/cancel').map((event) => event.upstreamStatus),
  safeMetadataOnly: true,
}, null, 2));
