import { util } from '@kit.ArkTS';
import { resourceManager } from '@kit.LocalizationKit';

const TEXT_EXT: string[] = ['html', 'htm', 'js', 'css', 'json', 'webmanifest', 'svg', 'txt', 'map'];

const MIME_MAP: Record<string, string> = {
  'html': 'text/html',
  'htm': 'text/html',
  'js': 'text/javascript',
  'css': 'text/css',
  'json': 'application/json',
  'webmanifest': 'application/manifest+json',
  'svg': 'image/svg+xml',
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'ico': 'image/x-icon',
  'woff': 'font/woff',
  'woff2': 'font/woff2',
  'ttf': 'font/ttf',
  'txt': 'text/plain',
  'map': 'application/json'
};

function extOf(name: string): string {
  const i = name.lastIndexOf('.');
  if (i < 0) {
    return '';
  }
  return name.substring(i + 1).toLowerCase();
}

export function mimeOf(name: string): string {
  const ext = extOf(name);
  const m = MIME_MAP[ext];
  return m !== undefined ? m : 'application/octet-stream';
}

export function isTextFile(name: string): boolean {
  return TEXT_EXT.indexOf(extOf(name)) >= 0;
}

/**
 * rawfile 的同步读取 + 内存缓存。
 *
 * onInterceptRequest 是同步回调，不能 await，所以只能用 getRawFileContentSync。
 * 整个前端资源只有 300 多 KB，首次读进内存后就不再碰磁盘。
 */
export class RawAssets {
  private rm: resourceManager.ResourceManager;
  private cache: Map<string, Uint8Array> = new Map<string, Uint8Array>();

  constructor(rm: resourceManager.ResourceManager) {
    this.rm = rm;
  }

  bytes(path: string): Uint8Array | null {
    const hit = this.cache.get(path);
    if (hit !== undefined) {
      return hit;
    }
    try {
      const data: Uint8Array = this.rm.getRawFileContentSync(path);
      this.cache.set(path, data);
      return data;
    } catch (e) {
      return null;
    }
  }

  text(path: string): string | null {
    const b = this.bytes(path);
    if (b === null) {
      return null;
    }
    try {
      return util.TextDecoder.create('utf-8').decodeToString(b);
    } catch (e) {
      return null;
    }
  }

  /** 造一个 200 响应；文件不存在时返回 404，避免网页拿到空白页不明所以 */
  responseFor(path: string): WebResourceResponse {
    const data = this.bytes(path);
    const resp = new WebResourceResponse();
    if (data === null) {
      resp.setResponseCode(404);
      resp.setResponseMimeType('text/plain');
      resp.setResponseEncoding('utf-8');
      resp.setResponseData('rawfile not found: ' + path);
      return resp;
    }
    resp.setResponseCode(200);
    resp.setResponseMimeType(mimeOf(path));
    if (isTextFile(path)) {
      resp.setResponseEncoding('utf-8');
      const txt = util.TextDecoder.create('utf-8').decodeToString(data);
      resp.setResponseData(txt);
    } else {
      const ab: ArrayBuffer = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength) as ArrayBuffer;
      resp.setResponseData(ab);
    }
    return resp;
  }

  /** 纯文本响应（用于兜底提示，可带状态码） */
  plainResponse(text: string, code: number): WebResourceResponse {
    const resp = new WebResourceResponse();
    resp.setResponseCode(code);
    resp.setResponseMimeType('text/plain');
    resp.setResponseEncoding('utf-8');
    resp.setResponseData(text);
    return resp;
  }
}
