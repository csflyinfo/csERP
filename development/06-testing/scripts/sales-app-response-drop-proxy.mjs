import fs from 'node:fs';
import http from 'node:http';

if (process.env.SALES_APP_E2E_ISOLATED !== 'YES') {
  throw new Error('必须显式设置 SALES_APP_E2E_ISOLATED=YES');
}
const upstreamPort = Number(process.env.SALES_APP_E2E_UPSTREAM_PORT || 18084);
if (upstreamPort === 8080) throw new Error('禁止代理真实 8080 环境');
const listenPort = Number(process.env.SALES_APP_E2E_PROXY_PORT || 18085);
const controlPort = Number(process.env.SALES_APP_E2E_PROXY_CONTROL_PORT || 18086);
const eventFile = process.env.SALES_APP_E2E_PROXY_EVENTS;
if (!eventFile) throw new Error('必须指定隔离事件日志 SALES_APP_E2E_PROXY_EVENTS');

let dropNextPath = '';
let sequence = 0;
const writeEvent = (event) => {
  const row = { sequence: ++sequence, time: new Date().toISOString(), ...event };
  fs.appendFileSync(eventFile, `${JSON.stringify(row)}\n`, 'utf8');
  console.log(JSON.stringify(row));
};
const json = (res, status, value) => {
  const body = Buffer.from(JSON.stringify(value));
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': body.length });
  res.end(body);
};
const readBody = (req) => new Promise((resolve, reject) => {
  const chunks = [];
  req.on('data', (chunk) => chunks.push(chunk));
  req.on('end', () => resolve(Buffer.concat(chunks)));
  req.on('error', reject);
});
const requestSummary = (body) => {
  try {
    const value = JSON.parse(body.toString('utf8'));
    return { clientRequestId: value.clientRequestId || null, customerCode: value.customerCode || null };
  } catch {
    return { clientRequestId: null, customerCode: null };
  }
};

const proxy = http.createServer(async (req, res) => {
  const body = await readBody(req);
  const shouldDrop = dropNextPath && req.url === dropNextPath;
  if (shouldDrop) dropNextPath = '';
  const summary = requestSummary(body);
  writeEvent({ action: shouldDrop ? 'forward-will-drop-response' : 'forward', method: req.method, path: req.url, ...summary });
  const headers = { ...req.headers, host: `127.0.0.1:${upstreamPort}`, 'content-length': body.length };
  delete headers.connection;
  const upstream = http.request({
    hostname: '127.0.0.1', port: upstreamPort, path: req.url, method: req.method, headers,
  }, (upstreamRes) => {
    const chunks = [];
    upstreamRes.on('data', (chunk) => chunks.push(chunk));
    upstreamRes.on('end', () => {
      const responseBody = Buffer.concat(chunks);
      writeEvent({
        action: shouldDrop ? 'upstream-complete-response-dropped' : 'response',
        method: req.method, path: req.url, ...summary,
        upstreamStatus: upstreamRes.statusCode,
        responseBody: responseBody.toString('utf8').slice(0, 4000),
      });
      if (shouldDrop) {
        res.socket?.destroy();
        return;
      }
      const responseHeaders = { ...upstreamRes.headers, 'content-length': responseBody.length };
      delete responseHeaders.connection;
      delete responseHeaders['transfer-encoding'];
      res.writeHead(upstreamRes.statusCode || 502, responseHeaders);
      res.end(responseBody);
    });
  });
  upstream.on('error', (error) => {
    writeEvent({ action: 'upstream-error', method: req.method, path: req.url, ...summary, error: error.message });
    if (!res.headersSent) json(res, 502, { code: 'PROXY_UPSTREAM_ERROR', message: '隔离代理无法连接后端' });
    else res.destroy(error);
  });
  upstream.end(body);
});
proxy.on('clientError', (error, socket) => {
  writeEvent({ action: 'client-error', error: error.message });
  socket.destroy();
});

const control = http.createServer(async (req, res) => {
  if (req.method === 'POST' && req.url === '/drop-next') {
    const body = await readBody(req);
    const value = JSON.parse(body.toString('utf8') || '{}');
    if (typeof value.path !== 'string' || !value.path.startsWith('/api/sales/app/')) {
      json(res, 400, { ok: false, message: '仅允许 /api/sales/app/ 路径' });
      return;
    }
    dropNextPath = value.path;
    writeEvent({ action: 'armed-drop-next', path: dropNextPath });
    json(res, 200, { ok: true, dropNextPath });
    return;
  }
  if (req.method === 'POST' && req.url === '/pass') {
    dropNextPath = '';
    writeEvent({ action: 'passthrough' });
    json(res, 200, { ok: true });
    return;
  }
  if (req.method === 'GET' && req.url === '/status') {
    json(res, 200, { ok: true, dropNextPath, upstreamPort, listenPort });
    return;
  }
  json(res, 404, { ok: false });
});

proxy.listen(listenPort, '0.0.0.0', () => {
  writeEvent({ action: 'proxy-listening', listenPort, upstreamPort });
});
control.listen(controlPort, '127.0.0.1', () => {
  writeEvent({ action: 'control-listening', controlPort });
});
