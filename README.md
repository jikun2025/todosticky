# TodoSticky 待办便签

一个轻量待办便签工具，覆盖 Windows 桌面 / Android / HarmonyOS 三端。数据默认全部存本机，可通过 WebDAV 在多台设备间同步。

## 功能一览

- 待办 / 已完双视图，按分类分组，分类可收缩
- 任务字段：内容、截止日期、进展描述、完成日期、分类、紧急等级（1~5，矢量徽标 + 文字底色）
- 排序（默认 / 截止日期 / 紧急等级）、天数倒计时
- 5 套主题
- 导入 / 导出（JSON / Markdown），三端数据格式互相兼容
- WebDAV 同步：推拉 `sync.json`，按 `updatedAt` 新者胜出

## 目录结构

```
windows/     Windows 桌面版（PowerShell + WPF，ps2exe 打包）
android/     安卓版源码（WebView 套壳 + JS Bridge，无 Gradle 手工构建）
harmony/     鸿蒙版工程（HarmonyOS API 26 / Stage 模型 / ArkWeb 套壳）
docs/        开发总结与交接文档（含踩坑记录）
releases/    已签名安装包
```

## 各端说明

### Windows（`windows/`）

- 技术栈：单文件 PowerShell 脚本（`windows/TodoSticky.ps1`，约 2300 行）+ WPF，无任何外部运行时依赖
- 数据：`%APPDATA%\TodoSticky\tasks.json`
- 构建：`ps2exe` 将 ps1 打包为 exe（图标用 `windows/app.ico`），打包产物见 `releases/TodoSticky-v7.1.0-windows.exe`
- 构建与完整开发历程见 `docs/TodoSticky-开发交接文档.md`

### Android（`android/`）

- 架构：WebView 套壳单页应用（`assets/index.html` + `app.js`），数据存 localStorage
- WebDAV 走 `NativeHttp` JS Bridge（`HttpURLConnection` 直发 PROPFIND/MKCOL/GET/PUT，规避 WebView CORS/认证限制）
- 手工构建管线（无 Android Studio/Gradle）：`build.cmd` 一键产出 APK
- 构建要求：Android SDK build-tools 35.0.0 + platform 35、JDK 8（javac）、JDK 17（d8/apksigner）
- 签名：首次运行 `build.cmd` 会自动 `keytool` 生成自签 keystore（发布包使用的 keystore 不入库，覆盖安装需自行保留旧 keystore）

### HarmonyOS（`harmony/`）

- API 26.0.0（HarmonyOS 7.0）/ Stage 模型 / ArkWeb 套壳，数据存 localStorage（`domStorageAccess`）
- WebDAV 走 `@ohos.net.socket` 手写 HTTP/1.1（原生 http/rcp 模块不支持 PROPFIND/MKCOL 动词），TLS 跳过证书校验以兼容自签 WebDAV 服务器
- 构建：DevEco 命令行 `hvigorw assembleHap` 产出未签名 HAP，再用 SDK 自带 `hap-sign-tool` 本地签名（OpenHarmony 测试证书，仅适用于开发调试；上架需华为发布证书）
- 自签 HAP 安装需开开发者模式后用 `hdc install`

## 安装包（`releases/`）

预编译安装包建议从 [Releases: v1.0.0](https://github.com/jikun2025/todosticky/releases/tag/v1.0.0) 下载。

| 文件 | 说明 |
|---|---|
| `TodoSticky-v7.1.0-windows.exe` | Windows 桌面版（ps2exe 打包，双击即用） |
| `TodoSticky-v1.0.0.apk` | 安卓版（自签名，安装需允许未知来源） |
| `TodoSticky-hmos-v1.0.0.hap` | 鸿蒙版（OpenHarmony 本地测试证书签名，仅供开发调试安装） |

## 数据与隐私

- 仓库不含任何个人任务数据、账号凭据或同步服务器信息
- 所有端的数据都在使用设备的本地存储中；卸载应用即清空（WebDAV 远端与导出文件除外）
- WebDAV 地址 / 账号 / 密码在应用设置页自行配置，仅存本机
