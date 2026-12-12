# TodoSticky 待办便签 — 开发总结与交接文档

> 整理日期：2026-12-11
> 用途：将 Windows 桌面版开发成果移交到另一台电脑，继续开发安卓 APK 版本
> 平台：Windows 10/11 x64 · PowerShell 5.1 · .NET Framework 4.x（系统自带）

---

## 一、项目概况

一个 Windows 桌面便签式待办事项小工具，追求**稳定、零依赖、低资源、UI 简洁**。

- **技术栈**：单文件 PowerShell 脚本（约 1880 行）+ WPF（`System.Windows`），无任何外部运行时依赖
- **数据**：单个 JSON 文件 `%APPDATA%\TodoSticky\tasks.json`（UTF-8 BOM）
- **交付形态**：`TodoSticky.exe`（ps2exe 打包，149KB，双击即用）或直接运行 `.ps1`
- **当前版本**：7.1.0.0（EXE），功能全部可用，正在目标机上运行

### 文件清单（`TodoSticky/` 目录）

| 文件 | 说明 |
|---|---|
| `TodoSticky.ps1` | 主程序（唯一源文件，**必须保留**，含 UTF-8 BOM） |
| `TodoSticky.exe` | ps2exe 打包产物（v7.1.0.0，149KB，内嵌图标） |
| `Start-Sticky.vbs` / `Start-Sticky.bat` | ps1 模式的静默启动器（EXE 模式下可不使用） |
| `app.ico` | 应用图标（7 尺寸 16~256px，琥珀色圆角方块+白色对勾） |
| `app_icon.png` / `icon_b64.txt` | 图标预览图 / ps1 内嵌用的 base64 |
| `make_icon.py` | 图标生成脚本（Python + Pillow） |

数据文件：`%APPDATA%\TodoSticky\tasks.json`；异常日志 `%APPDATA%\TodoSticky\error.log`。

---

## 二、功能清单（当前全部已实现）

1. **待办 / 已完两大视图**，左侧可收缩边栏导航（待办事项 / 已完事项 / 设置），边栏收缩态显示图标
2. **按分类分组展示**：分类可重命名（✎）、每个分类有"＋新建"按钮弹对话框建事项
3. **任务字段**：内容、节点日期（due）、进展描述（progress）、完成日期（doneDate）、分类（cat）、紧急等级（urg 1~5）
4. **紧急等级**：矢量徽标图标（1 短杠 / 2 单箭头 / 3 双箭头 / 4 感叹号 / 5 闪电，WPF Path 几何绘制）；配色 1灰蓝 `#90A4AE` / 2蓝 `#42A5F1` / 3黄橙 `#E8912D` / 4橙红 `#F2622E` / 5大红 `#E53935`；未完成待办的文字带等级浅色背景填充（`#DFE6E9 / #D2E7FB / #FBE8CB / #FBDAC6 / #F9D3D0`）；新建/编辑对话框内 ComboBox 带同色图标选项
5. **排序**：默认 | 节点日期（近→远，空最后）| 紧急等级（高→低），顶栏三按钮切换，持久化
6. **天数倒计时**：待办第二行右侧显示"逾期N天(红粗) / 今天截止(橙) / 明天截止(橙) / 剩N天(灰)"
7. **分类收缩/展开**：待办与已完各自独立记忆；已完分类收起后标题行加深蓝 `#1F4E79` 填充、文字转浅色
8. **归档流程**：待办行 ✎ 可编辑（内容/日期/分类/进展）；勾选完成弹确认框后归档到已完（置灰+删除线+完成日期）
9. **主题**：5 套（柠檬黄/薄荷绿/天空蓝/樱花粉/雾霭灰），画刷全局持有只改 Color
10. **备份/还原**：设置页可导出/导入 JSON 或 Markdown（`- [ ]`/`- [x]` 带 `截止:/完成:/分类:/进展:/紧急:` 字段），导入可选替换/合并
11. **窗口**：置顶开关、记住位置与尺寸、鼠标拖边缘调尺寸、单实例互斥、开机启动（Startup 快捷方式，EXE 模式自动指向 EXE）
12. **图标**：EXE 文件图标 + 窗口/任务栏按钮图标（ps1 内嵌 base64 PNG，两种运行模式均生效）

---

## 三、数据模型（安卓端务必保持兼容）

`%APPDATA%\TodoSticky\tasks.json`，UTF-8 带 BOM，顶层结构：

```json
{
  "tasks": [
    {
      "text": "任务内容",
      "done": false,
      "due": "2026-12-15",
      "progress": "进展描述",
      "doneDate": "",
      "cat": "示例分类",
      "urg": 3
    }
  ],
  "cats": ["未分类", "示例分类"],
  "topmost": false,
  "left": 4386.3, "top": 0, "width": 609.7, "height": 1038.9,
  "backupDir": "D:\\Docs",
  "theme": "雾霭灰",
  "sort": "urg",
  "sideCollapsed": false,
  "collapsedCats": [],
  "collapsedDoneCats": []
}
```

要点：
- `due` / `doneDate` 格式恒为 `yyyy-MM-dd`，可为空串
- `urg` 为 1~5 整数，缺省视为 3（`Normalize-Task` 负责旧数据补默认值——安卓端读旧数据时要做同样的容错）
- `sort` 取值 `none` / `due` / `urg`
- 桌面端每次启动会经 `Normalize-Task` 规范化后回写，所以字段总是齐全的
- 做 WebDAV 同步时建议直接同步这个 JSON（或包一层 `updatedAt` 时间戳做"新者胜出"合并）

---

## 四、代码结构（TodoSticky.ps1，按行号定位）

整体流程：加载数据 → 建 WPF 窗口 → 渲染三视图 → 事件驱动 → 每次变更即 `Save-Data`。

| 区块 | 函数（行号） |
|---|---|
| 数据层 | `Normalize-Task`(70) `Save-Data`(133) `Build-MdText`(158) `Export-Backup`(187) `Parse-Backup`(204) |
| 系统集成 | `Test-Autostart`(242) `Set-Autostart`(244) |
| 紧急等级 | `Get-UrgOf`(311) `Get-UrgIconGeometry`(322) `New-UrgBadge`(333) |
| 主题 | `Update-SwatchHighlight`(354) `Set-Theme`(368) |
| 控件工厂 | `New-CapButton`(432) `New-MiniButton`(446) `New-AccentButton`(459) `New-SideButton`(601) |
| 窗口拉伸 | `New-ResizeGrip`(706) `Start-Resize`(726) `Do-Resize`(737) `End-Resize`(760) |
| 渲染 | `New-SectionTitle`(806) `New-TaskRow`(881) `New-CatHeader`(1105) `Update-SortBar`(1222) `Sort-TaskList`(1237) `Render-Tasks`(1247) |
| 视图切换 | `Update-SideLabels`(1312) `Update-SideSel`(1321) `Show-View`(1343) `Apply-SideState`(1356) |
| 对话框 | `New-UrgCombo`(1383) `Get-UrgFromCombo`(1420) `Show-NewTaskDialog`(1427) `Show-EditTaskDialog`(1548) `Show-InputDialog`(1683) |
| 备份入口 | `Do-Backup`(1755) `Do-Restore`(1772) |

关键全局状态：`$global:Tasks`（任务数组）、`$global:Cats`、`$global:SortMode`、`$global:CollapsedCats` / `$global:CollapsedDoneCats`（hashtable）、`$global:Window`、主题画刷组、`$global:ScriptRoot`。

EXE 兼容的路径解析（ps2exe 打包后 `$MyInvocation.MyCommand.Path` 为空，此回退链是 EXE 能跑的关键，勿删）：

```powershell
$global:ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrEmpty($global:ScriptRoot)) {
    try {
        $global:ExePath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ([string]$global:ExePath -match '\.exe$' -and [string]$global:ExePath -notmatch 'powershell') {
            $global:ScriptRoot = Split-Path -Parent $global:ExePath
        }
    } catch { }
}
if ([string]::IsNullOrEmpty($global:ScriptRoot)) { $global:ScriptRoot = (Get-Location).Path }
```

---

## 五、开发历程（v1 → v7.1，同日完成）

| 版本 | 内容 |
|---|---|
| v1 | 基础版：增删待办、勾选完成、清除已完成、置顶、开机启动、记住窗口位置、单实例、error.log |
| v2 | 待办/已完双栏；due / progress / doneDate 字段；归档确认框、置灰删除线 |
| v3 | 分类体系（cat/cats）；对话框新建；行内进展编辑；JSON/MD 备份与导入（替换/合并） |
| v4 | 左侧收缩边栏 + 三视图（待办/已完/设置）+ 按分类分组 + 每分类新建；5 套主题 |
| v5 | 待办归档前可编辑（✎ 编辑对话框）；进展描述移入编辑对话框 |
| v6/6.1/6.2 | 鼠标拖边缘调窗口尺寸（透明窗口手写感应条方案）；两轮修复见坑 #6 #7 |
| v7 | 紧急等级 1~5（urg 字段、圆形徽标、对话框 ComboBox） |
| v7.1 | 徽标改矢量 Path 图标；待办文字按等级加浅色背景填充；任务栏/EXE 自定义图标 |
| v8 | 排序（默认/节点日期/紧急等级）+ 第二行天数倒计时 |
| v8.1 | 待办按分类收缩/展开（collapsedCats） |
| v8.2 | 已完按分类收缩（collapsedDoneCats）+ 收起深蓝填充 |
| v9 | ps2exe 打包单文件 EXE（含图标嵌入） |

---

## 六、踩坑记录（最有价值的部分，安卓/Web 端可参考避坑）

1. **中文 .ps1 必须 UTF-8 带 BOM**，否则 PowerShell 5.1 按 GBK 解码乱码。
2. **WPF 事件回调作用域**：回调里看不到脚本局部函数/变量——被事件调用的函数必须 `function global:`，共享变量必须 `$global:`（`$script:` 写入后外层读不到，曾导致对话框返回值恒 null）。这是本项目最隐蔽、最费时的坑。
3. `MessageBox.Show` 带 owner 重载在回调管道里 owner 为 null 会抛异常，用无 owner 重载。
4. `GridLength` 静态属性（`::Auto`/`::Star`）在 PS5.1 返回 null，须用构造函数；`BrushConverter` 方法是 `ConvertFrom` 不是 `Convert`。
5. **透明窗口（WindowStyle=None + AllowsTransparency）原生拉伸完全失效**：WindowChrome、WM_NCHITTEST 均不可用。最终方案：rootGrid 上覆盖 8 条隐形感应 Border（**必须用 alpha=1 的纯色刷**，`Transparent` 会点击穿透），CaptureMouse + 手动改 Width/Height/Left/Top。
6. **感应条必须对齐"看得见的边框"**：卡片有 8px 透明 margin，视觉边界与窗口边界错位，感应条放窗口外沿就"拖不动"。感应条 10px 覆盖 margin 内收到可见边框。
7. **End-Resize 必须 ReleaseMouseCapture**：否则第二次起鼠标事件被上次按住的感应条劫持，只有上次那条边能拖（用户感知的"拖拉异常"根因）。
8. **ps2exe 打包后 `$MyInvocation.MyCommand.Path` 为 null**，`Split-Path -Parent $null` 在 `$ErrorActionPreference=Stop` 下直接抛异常退出（exit code 0 假象）。用上文回退链修复。
9. ps2exe 图标参数是 **`-iconFile`**（不是 `-win32icon`）；调试 GUI EXE 静默失败的办法是编译一个带控制台版直接运行捕获报错。
10. 任务栏显示旧图标多半是 Windows 图标缓存，取消固定后重新固定新 EXE 即可。
11. 多屏高 DPI（175%）下 UIA 坐标是 DIP、截图像素是物理坐标，验证脚本要用 `GetWindowRect`/`PrintWindow`；WPF 模态对话框按尺寸搜不可靠，按 pid+窗口标题精确匹配最稳。

---

## 七、构建与打包（新电脑上复现）

### 运行 ps1 模式
```bat
powershell -NoProfile -ExecutionPolicy Bypass -File TodoSticky.ps1
:: 或双击 Start-Sticky.vbs（静默无控制台）
```

### 打包 EXE（需联网装一次 ps2exe）
```powershell
# 首次：补 NuGet 提供程序 + TLS12
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'
Install-PackageProvider -Name NuGet -Force -Scope CurrentUser
Install-Module ps2exe -Scope CurrentUser   # 1.0.18

# 编译（在 TodoSticky 目录下）
Invoke-ps2exe -inputFile 'TodoSticky.ps1' -outputFile 'TodoSticky.exe' `
  -noConsole -title '待办便签' -version '7.1.0.0' -iconFile 'app.ico'
```

### 修改图标
```bat
python make_icon.py   :: 需 Pillow；产出 app.ico / app_icon.png / icon_b64.txt
```
改完图标后需同步更新 ps1 里的 `$global:IconB64`（窗口/任务栏按钮图标），再重编译 EXE（文件图标）。

### 语法检查习惯
每次改完 ps1 先跑：
```powershell
$errs=$null; [void][System.Management.Automation.PSParser]::Tokenize((Get-Content -Raw .\TodoSticky.ps1),[ref]$errs); $errs.Count
```

---

## 八、安卓 APK 规划（下一台电脑的任务，尚未动工）

用户需求原话：**"帮我把这个做一个安卓的 apk，增加 webdav 的数据同步功能。apk 做成网页套壳，数据手机本地化。"**

已定方案（本机不开发安卓，工具链下载后已删除，见下）：

1. **手机版网页应用**（`android-app/assets/index.html`，单页 HTML/JS/CSS）
   - 功能对齐桌面版：待办/已完、分类分组与收缩、紧急等级矢量图标+文字背景填充、排序、倒计时、进展描述、新建/编辑对话框
   - 数据存 **localStorage**（手机本地化），字段与桌面 `tasks.json` 完全兼容（见第三节）
   - **WebDAV 同步**：设置页配 URL/账号/密码；推拉 `sync.json`；按 `updatedAt` 新者胜出
2. **WebView 套壳**（原生 Java，不用 Gradle）
   - `AndroidManifest.xml`：minSdk 21 / targetSdk 30，INTERNET 权限
   - `MainActivity`：加载 `file:///android_asset/index.html`，启用 DOM storage
   - **JS Bridge 原生 HTTP**：`JavascriptInterface` 提供 `http(method,url,user,pass,bodyBase64) → {status,bodyBase64}`，用 `HttpURLConnection` 实现——**关键：规避 WebView 对 WebDAV 的 CORS/认证限制**
   - 应用图标复用 `app.ico` 转多尺寸 PNG
3. **手工构建管线**（无 Android Studio/Gradle）：
   `aapt2 compile/link → javac(-bootclasspath android.jar) → d8 出 dex → aapt add assets → zipalign → keytool 自签证书 → apksigner 签名 → apksigner verify + aapt dump badging 验证`
4. **工具链下载**（本机决定不做安卓开发，已下载的工具链压缩包已全部删除，新电脑需全新下载。以下 URL 均在本机实测过）：
   - JDK：建议直接装任意 JDK 8/11/17（javac 与 d8 均兼容）。若用 Temurin JDK 8 zip：`https://api.adoptium.net/v3/binary/latest/8/ga/windows/x64/jdk/hotspot/normal/eclipse`（302 跳转，curl 需 `-L`，中断后用 `-C -` 续传）
   - platform 30：`https://dl.google.com/android/repository/platform-30_r03.zip`（52MB，实测可完整下载；解压后目录名为 android-11/，内含 android.jar）
   - build-tools：注意 **URL 必须带哈希前缀**，裸文件名会 404（本机因此拿到过 1.4KB 的 HTML 错误页）。实测可用的地址：
     `https://dl.google.com/android/repository/91936d4ee3ccc839f0addd53c9ebf087b1e39251.build-tools_r30.0.3-windows.zip`（54MB，含 aapt/aapt2/d8/zipalign/apksigner，解压后目录名也是 android-11/）
     哈希前缀可能随版本更新变化，最新值从 `https://dl.google.com/android/repository/repository2-3.xml` 里 grep `build-tools_r3x-windows.zip` 获取
   - 下载后务必用 `python -c "import zipfile; zipfile.ZipFile(f).testzip()"` 校验完整性再解压；HTML 错误页特征：文件极小且以 `<!DOCTYPE` 开头

### 建议移交清单
- `TodoSticky/` 整个目录（ps1 源文件必带，exe 供参考 UI）
- `app.ico`（安卓图标直接用它生成多尺寸 PNG）
- 一份 tasks.json 样例（自行构造几条示例任务即可，用于安卓端做导入兼容测试；个人真实数据不外发）
- 本文档

---

## 九、验证手段备忘（无 UI 自动化时的间接验证）

- 语法：PSParser Tokenize 错误数 = 0
- 存活：`Get-Process` 查进程 + `MainWindowTitle -eq '待办便签'`
- 无异常：`error.log` 最后写入时间戳没有更新
- 新代码生效：重启后 `tasks.json` 出现新字段（如 `sort`、`collapsedCats`）即证明加载/保存链路已跑通
