import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { resourceManager } from '@kit.LocalizationKit';
import { picker } from '@kit.CoreFileKit';
import { RawAssets } from '../common/RawAssets';
import { TodoHttp, TodoIO } from '../common/TodoNative';

const DOMAIN = 0x0000;
const TAG = 'TodoSticky';

/**
 * 虚拟域：ArkWeb 和 WebView 一样禁止 resource:// 做跨域请求，且 resource://
 * 下 localStorage 行为不可靠。编一个不会和公网冲突的 https 域名，在
 * onInterceptRequest 里把所有请求映射回 rawfile，localStorage（数据真源）
 * 就挂在这个域上持久化。
 */
const ORIGIN: string = 'https://todosticky.local';
const START_URL: string = ORIGIN + '/index.html';

@Entry
@Component
struct Index {
  private controller: webview.WebviewController = new webview.WebviewController();
  private assets: RawAssets | null = null;
  private todoHttp: TodoHttp | null = null;
  private todoIO: TodoIO | null = null;
  private hosts: Array<string> = [];
  private fallbackTried: boolean = false;

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.assets = new RawAssets(ctx.resourceManager);
    this.todoHttp = new TodoHttp(this.controller);
    this.todoIO = new TodoIO(ctx, this.controller);
    // 注入规则用全匹配：规则写死成具体域名一旦匹配不上（大小写、尾斜杠、
    // 内核差异），桥就完全不注入，页面「能开但同步全失效」，排查成本极高。
    this.hosts = ['*'];
  }

  /** 拦截虚拟域上的所有请求，按 rawfile 里的同名文件返回 */
  private intercept(event: OnInterceptRequestEvent): WebResourceResponse {
    const assets = this.assets;
    if (assets === null) {
      return this.notFound();
    }
    const url: string = event.request.getRequestUrl();
    if (url.indexOf(ORIGIN) !== 0) {
      return this.notFound();
    }
    let path: string = url.substring(ORIGIN.length);
    const q: number = path.indexOf('?');
    if (q >= 0) {
      path = path.substring(0, q);
    }
    const h: number = path.indexOf('#');
    if (h >= 0) {
      path = path.substring(0, h);
    }
    if (path.length === 0 || path === '/') {
      path = '/index.html';
    }
    return assets.responseFor(path.substring(1));
  }

  /**
   * 注册原生桥。注意：ArkWeb 的 .javaScriptProxy() 组件属性只支持注册一个
   * 对象，声明两个会互相覆盖（后注册的把先注册的顶掉），网页里 NativeHttp
   * 变 undefined、WebDAV 同步静默失效。多对象必须走 controller
   * registerJavaScriptProxy。注册发生在 controller 关联组件之后、页面加载
   * 之前，所以首次加载即可用，无需 refresh。
   */
  private registerProxies(): void {
    const http = this.todoHttp;
    const io = this.todoIO;
    if (http === null || io === null) {
      return;
    }
    try {
      this.controller.registerJavaScriptProxy(http as object, 'NativeHttp', ['httpAsync']);
      this.controller.registerJavaScriptProxy(io as object, 'NativeIO', ['saveTextAsync']);
      hilog.info(DOMAIN, TAG, 'proxies registered');
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'register proxies failed: %{public}s', JSON.stringify(e));
    }
  }

  private notFound(): WebResourceResponse {
    const resp = new WebResourceResponse();
    resp.setResponseCode(404);
    resp.setResponseMimeType('text/plain');
    resp.setResponseEncoding('utf-8');
    resp.setResponseData('not found');
    return resp;
  }

  /** 网页里的 <input type="file">（导入备份）走系统文件选择器 */
  private async pickFiles(event: OnShowFileSelectorEvent): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const docPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const uris: Array<string> = await docPicker.select(options);
      const list: Array<string> = uris.length > 0 ? uris : [];
      event.result.handleFileList(list);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'file picker failed: %{public}s', JSON.stringify(e));
      event.result.handleFileList([]);
    }
  }

  build() {
    Stack() {
      if (this.todoHttp !== null && this.todoIO !== null) {
        Web({ src: START_URL, controller: this.controller })
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .databaseAccess(true)
          .fileAccess(false)
          .imageAccess(true)
          .onlineImageAccess(true)
          .onControllerAttached(() => this.registerProxies())
          .javaScriptOnDocumentStart([
            {
              script: 'window.__TS_SHELL__=true;',
              scriptRules: this.hosts
            }
          ])
          .onInterceptRequest((event) => this.intercept(event))
          .onShowFileSelector((event) => {
            if (!event) {
              return false;
            }
            this.pickFiles(event);
            return true;
          })
          .onErrorReceive((event) => {
            if (!event || this.fallbackTried) {
              return;
            }
            const url: string = event.request.getRequestUrl();
            if (url.indexOf(ORIGIN) !== 0) {
              return;
            }
            // 极端情况下主文档没被拦到（内核版本差异），退回 resource:// 直读
            // rawfile，至少保证界面能打开（localStorage 会换域，但数据在
            // 首次运行时才建，损失可控）。
            this.fallbackTried = true;
            hilog.error(DOMAIN, TAG, 'intercept failed, fallback: %{public}s',
              event.error.getErrorInfo());
            this.controller.loadUrl('resource://rawfile/index.html');
          })
          .onConsole((event) => {
            if (event) {
              hilog.info(DOMAIN, TAG, '[web] %{public}s', event.message.getMessage());
            }
            return false;
          })
          .width('100%')
          .height('100%')
      }
    }
    .width('100%')
    .height('100%')
  }

  onBackPress(): boolean {
    try {
      if (this.controller.accessBackward()) {
        this.controller.backward();
        return true;
      }
    } catch (e) {
      // 页面未加载完时 accessBackward 会抛错，交给系统按退出处理
    }
    return false;
  }
}
