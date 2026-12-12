import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { davRequest, DavResult } from './DavHttp';

const DOMAIN = 0x0002;
const TAG = 'TodoNative';

/**
 * 把字符串安全地塞进 runJavaScript 的源码里。
 * JSON.stringify 不转义 U+2028 / U+2029，而这两个字符在 JS 字面量里是非法的。
 */
export function jsStr(s: string): string {
  return JSON.stringify(s).split('\u2028').join('\\u2028').split('\u2029').join('\\u2029');
}

/** 网页里弹一条 toast（app.js 有 #toast 元素，壳注入时复用） */
export function runToast(controller: webview.WebviewController, msg: string): void {
  const js: string =
    '(function(){var t=document.getElementById("toast");if(t){t.textContent=' + jsStr(msg) +
      ';t.hidden=false;clearTimeout(window.__tsToastT);window.__tsToastT=setTimeout(function(){t.hidden=true},3000);}})();';
  controller.runJavaScript(js).catch((err: BusinessError) => {
    hilog.warn(DOMAIN, TAG, 'toast failed: %{public}s', JSON.stringify(err));
  });
}

/**
 * 挂在网页 window.NativeHttp 上的原生桥（鸿蒙侧）。
 *
 * 安卓壳的 NativeHttp.http 是同步的（JavascriptInterface 可以阻塞返回），
 * ArkWeb 的 javaScriptProxy 方法只能同步返回，socket 请求必须异步：
 * 网页生成一个全局回调名传进来，原生完成后用 runJavaScript 回填同一个回调。
 * 方法名 httpAsync 与网页 davHttp 的分支一一对应。
 */
export class TodoHttp {
  private controller: webview.WebviewController;

  constructor(controller: webview.WebviewController) {
    this.controller = controller;
  }

  private reply(cbName: string, status: number, error: string, bodyBase64: string): void {
    const js: string =
      'if(typeof window[' + jsStr(cbName) + ']==="function"){window[' + jsStr(cbName) + '](' +
        status + ',' + jsStr(error) + ',' + jsStr(bodyBase64) + ')}';
    this.controller.runJavaScript(js).catch((err: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'reply failed: %{public}s', JSON.stringify(err));
    });
  }

  /**
   * 网页 davHttp 的实际出口。status 为 0 表示网络层失败，error 带原因。
   * body 走 base64：PROPFIND 响应是 XML，可能含任意字节，base64 最稳。
   */
  httpAsync(cbName: string, method: string, url: string, user: string, pass: string,
    bodyB64: string): void {
    let bodyText: string | null = null;
    if (bodyB64 && bodyB64.length > 0) {
      try {
        const raw: Uint8Array = new util.Base64Helper().decodeSync(bodyB64);
        bodyText = util.TextDecoder.create('utf-8').decodeToString(raw);
      } catch (e) {
        this.reply(cbName, 0, '请求体解码失败', '');
        return;
      }
    }
    hilog.info(DOMAIN, TAG, 'dav %{public}s %{public}s', method, url);
    davRequest(method, url, user ? user : '', pass ? pass : '', bodyText)
      .then((r: DavResult) => {
        this.reply(cbName, r.status, r.error, r.bodyBase64);
      })
      .catch((err: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'davRequest failed: %{public}s', JSON.stringify(err));
        this.reply(cbName, 0, '网络请求失败', '');
      });
  }
}

/**
 * 挂在网页 window.NativeIO 上的文件桥。
 * ArkWeb 里 data:/blob: + a[download] 不会触发下载，导出改由原生走系统
 * 「另存为」文件选择器；内容用 base64 传（与安卓壳 NativeIO.saveText 一致），
 * 保存结果由原生直接 toast 回网页。
 */
export class TodoIO {
  private ctx: common.UIAbilityContext;
  private controller: webview.WebviewController;

  constructor(ctx: common.UIAbilityContext, controller: webview.WebviewController) {
    this.ctx = ctx;
    this.controller = controller;
  }

  saveTextAsync(filename: string, contentB64: string): void {
    this.saveWithPicker(filename, contentB64).catch((err: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'saveText failed: %{public}s', JSON.stringify(err));
      runToast(this.controller, '保存失败：' + (err && err.message ? err.message : '未知错误'));
    });
  }

  private async saveWithPicker(filename: string, contentB64: string): Promise<void> {
    const raw: Uint8Array = new util.Base64Helper().decodeSync(contentB64);
    const docPicker = new picker.DocumentViewPicker(this.ctx);
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [filename];
    const uris: Array<string> = await docPicker.save(options);
    if (uris.length === 0) {
      return;
    }
    const file = fileIo.openSync(uris[0],
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, raw.buffer.slice(raw.byteOffset,
        raw.byteOffset + raw.byteLength) as ArrayBuffer);
    } finally {
      fileIo.closeSync(file);
    }
    runToast(this.controller, '已保存：' + filename);
  }
}
