import { socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0001;
const TAG = 'DavHttp';
const CONNECT_TIMEOUT = 10000;
const IDLE_TIMEOUT = 25000;

export class DavResult {
  status: number = 0;
  bodyBase64: string = '';
  error: string = '';
}

interface UrlParts {
  secure: boolean;
  host: string;
  port: number;
  pathQ: string;
}

function parseUrl(u: string): UrlParts | null {
  let rest = '';
  let secure = false;
  if (u.indexOf('https://') === 0) {
    secure = true;
    rest = u.substring(8);
  } else if (u.indexOf('http://') === 0) {
    secure = false;
    rest = u.substring(7);
  } else {
    return null;
  }
  const slash = rest.indexOf('/');
  const authority = slash >= 0 ? rest.substring(0, slash) : rest;
  let pathQ = slash >= 0 ? rest.substring(slash) : '/';
  const at = authority.lastIndexOf('@');
  const hostPort = at >= 0 ? authority.substring(at + 1) : authority;
  let host = hostPort;
  let port = secure ? 443 : 80;
  if (hostPort.indexOf('[') === 0) {
    const rb = hostPort.indexOf(']');
    host = hostPort.substring(0, rb + 1);
    if (rb + 2 < hostPort.length) {
      const p = parseInt(hostPort.substring(rb + 2), 10);
      if (!isNaN(p)) {
        port = p;
      }
    }
  } else {
    const c = hostPort.lastIndexOf(':');
    if (c >= 0) {
      host = hostPort.substring(0, c);
      const p = parseInt(hostPort.substring(c + 1), 10);
      if (!isNaN(p)) {
        port = p;
      }
    }
  }
  if (host.length === 0) {
    return null;
  }
  const parts: UrlParts = { secure: secure, host: host, port: port, pathQ: pathQ };
  return parts;
}

function buildRequest(method: string, up: UrlParts, user: string, pass: string,
  bodyBytes: Uint8Array | null): string {
  const lines: string[] = [];
  lines.push(method + ' ' + up.pathQ + ' HTTP/1.1');
  lines.push('Host: ' + up.host + (up.port === (up.secure ? 443 : 80) ? '' : ':' + up.port));
  lines.push('User-Agent: TodoSticky-HarmonyOS/1.0');
  lines.push('Accept: */*');
  lines.push('Connection: close');
  if (method === 'PROPFIND') {
    lines.push('Depth: 1');
    lines.push('Content-Type: application/xml; charset=utf-8');
  }
  if (user.length > 0 || pass.length > 0) {
    const b64: string = new util.Base64Helper().encodeToStringSync(
      new Uint8Array(util.TextEncoder.create('utf-8').encodeInto(user + ':' + pass)));
    lines.push('Authorization: Basic ' + b64);
  }
  const len: number = bodyBytes !== null ? bodyBytes.length : 0;
  if (len > 0) {
    lines.push('Content-Length: ' + len);
    if (method !== 'PROPFIND') {
      lines.push('Content-Type: application/json; charset=utf-8');
    }
  }
  return lines.join('\r\n') + '\r\n\r\n';
}

/** chunked 解码：hex 长度行 + 数据 + CRLF，终止于 0 长度块 */
function dechunk(data: Uint8Array): Uint8Array {
  const out: number[] = [];
  let i = 0;
  while (i < data.length) {
    let j = i;
    while (j < data.length && data[j] !== 0x0d) {
      j++;
    }
    if (j + 1 >= data.length) {
      break;
    }
    const sizeHex = util.TextDecoder.create('ascii').decodeToString(data.slice(i, j)).trim();
    const size = parseInt(sizeHex.split(';')[0], 16);
    if (isNaN(size) || size === 0) {
      break;
    }
    const start = j + 2;
    const end = start + size;
    for (let k = start; k < end && k < data.length; k++) {
      out.push(data[k]);
    }
    i = end + 2;
  }
  return new Uint8Array(out);
}

function findSeq(data: Uint8Array, seq: number[], from: number): number {
  for (let i = from; i + seq.length <= data.length; i++) {
    let ok = true;
    for (let k = 0; k < seq.length; k++) {
      if (data[i + k] !== seq[k]) {
        ok = false;
        break;
      }
    }
    if (ok) {
      return i;
    }
  }
  return -1;
}

function parseResponse(chunks: Uint8Array[]): DavResult {
  let total = 0;
  for (const c of chunks) {
    total += c.length;
  }
  const buf = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) {
    buf.set(c, off);
    off += c.length;
  }
  const sep = findSeq(buf, [0x0d, 0x0a, 0x0d, 0x0a], 0);
  if (sep < 0) {
    const r = new DavResult();
    r.error = '响应格式错误（无头部终止）';
    return r;
  }
  const headText = util.TextDecoder.create('utf-8').decodeToString(buf.slice(0, sep));
  const headLines = headText.split('\r\n');
  const statusMatch = headLines[0].match(/^HTTP\/1\.[01]\s+(\d+)/);
  const result = new DavResult();
  result.status = statusMatch !== null ? parseInt(statusMatch[1], 10) : 0;
  let chunked = false;
  for (let i = 1; i < headLines.length; i++) {
    const m = headLines[i].match(/^([A-Za-z\-]+):\s*(.*)$/);
    if (m && m[1].toLowerCase() === 'transfer-encoding' && m[2].toLowerCase().indexOf('chunked') >= 0) {
      chunked = true;
    }
  }
  let body = buf.slice(sep + 4);
  if (chunked) {
    body = dechunk(body);
  }
  result.bodyBase64 = body.length > 0 ? new util.Base64Helper().encodeToStringSync(body) : '';
  return result;
}

function errOf(e: object): string {
  const b = e as BusinessError;
  return (b && b.code ? 'code ' + b.code + ': ' : '') + (b && b.message ? b.message : JSON.stringify(e));
}

/**
 * WebDAV 客户端：手写 HTTP/1.1 over socket。
 *
 * 为什么不走 @ohos.net.http / rcp：两者的方法枚举都没有 PROPFIND、MKCOL
 * （rcp 的 HttpMethod 只有 GET/POST/HEAD/PUT/DELETE/PATCH/OPTIONS；http 模块
 * 的 RequestMethod 到 API 26 也只补到 PATCH），WebDAV 两个核心动词都发不出去。
 * socket 层 TCPSocket/TLSSocket 自己拼报文，动词随便用；connect 的 address
 * 支持域名（系统内部解析 DNS），HTTPS 用 skipRemoteValidation 兼容自签证书
 * （与安卓壳 HostnameVerifier 全接受的语义对齐）。
 */
export function davRequest(method: string, url: string, user: string, pass: string,
  bodyText: string | null): Promise<DavResult> {
  return new Promise<DavResult>((resolve) => {
    const up = parseUrl(url);
    if (up === null) {
      const r = new DavResult();
      r.error = '不支持的地址（需 http:// 或 https://）';
      resolve(r);
      return;
    }
    let bodyBytes: Uint8Array | null = null;
    if (bodyText !== null && bodyText.length > 0) {
      bodyBytes = new Uint8Array(util.TextEncoder.create('utf-8').encodeInto(bodyText));
    }
    const head = buildRequest(method, up, user, pass, bodyBytes);
    const chunks: Uint8Array[] = [];
    let settled = false;
    let idleTimer = -1;

    const dec = socket.constructTCPSocketInstance();
    const tlsOpts: socket.TLSConnectOptions = {
      address: { address: up.host, port: up.port, family: 1 },
      secureOptions: { protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13] },
      skipRemoteValidation: true,
      timeout: CONNECT_TIMEOUT
    };
    const tcpOpts: socket.TCPConnectOptions = {
      address: { address: up.host, port: up.port, family: 1 },
      timeout: CONNECT_TIMEOUT
    };

    const finish = (r: DavResult): void => {
      if (settled) {
        return;
      }
      settled = true;
      if (idleTimer >= 0) {
        clearTimeout(idleTimer);
      }
      try {
        dec.off('message');
        dec.off('close');
        dec.off('error');
      } catch (e) {
        // 已关闭时 off 可能抛错，忽略
      }
      try {
        dec.close().catch(() => {
          // 已断开时 close 的 Promise 会 reject，忽略
        });
      } catch (e) {
        // 同步抛错也忽略
      }
      resolve(r);
    };

    const armIdle = (): void => {
      if (idleTimer >= 0) {
        clearTimeout(idleTimer);
      }
      idleTimer = setTimeout(() => {
        const r = parseResponse(chunks);
        if (r.status === 0) {
          r.error = '等待响应超时';
        }
        hilog.warn(DOMAIN, TAG, 'idle timeout %{public}s %{public}s', method, url);
        finish(r);
      }, IDLE_TIMEOUT);
    };

    dec.on('message', (info: socket.SocketMessageInfo) => {
      chunks.push(new Uint8Array(info.message));
      armIdle();
    });
    dec.on('close', () => {
      finish(parseResponse(chunks));
    });
    dec.on('error', (err: BusinessError) => {
      const r = parseResponse(chunks);
      if (r.status === 0) {
        r.error = errOf(err);
      }
      finish(r);
    });

    const sendAll = (): void => {
      // 报文头是 ASCII，body 可能含中文；拼成一段 ArrayBuffer 一次性发，
      // 避免两次 send 之间被 chunk 边界切开干扰解析。
      const headBytes = new Uint8Array(util.TextEncoder.create('utf-8').encodeInto(head));
      let packet: Uint8Array;
      if (bodyBytes !== null) {
        packet = new Uint8Array(headBytes.length + bodyBytes.length);
        packet.set(headBytes, 0);
        packet.set(bodyBytes, headBytes.length);
      } else {
        packet = headBytes;
      }
      const ab: ArrayBuffer = packet.buffer.slice(packet.byteOffset,
        packet.byteOffset + packet.byteLength) as ArrayBuffer;
      const sendOpts: socket.TCPSendOptions = { data: ab };
      dec.send(sendOpts).then(() => {
        armIdle();
      }).catch((err: BusinessError) => {
        const r = new DavResult();
        r.error = '发送失败：' + errOf(err);
        finish(r);
      });
    };

    const onConnected = (): void => {
      sendAll();
    };

    if (up.secure) {
      dec.connect(tlsOpts).then(onConnected).catch((err: BusinessError) => {
        const r = new DavResult();
        r.error = '连接失败：' + errOf(err);
        finish(r);
      });
    } else {
      dec.connect(tcpOpts).then(onConnected).catch((err: BusinessError) => {
        const r = new DavResult();
        r.error = '连接失败：' + errOf(err);
        finish(r);
      });
    }
  });
}
