# Repository Guidelines

## 项目结构

- `Sources/Core` 负责文件关联和恢复，`Sources/Manager` 负责原生管理界面，`Sources/Routing` 负责打开队列、窗口选择和浏览器转发，`Sources/Clipboard` 负责剪贴板规则。
- `BrowserExtension/` 存放扩展代码，`BridgeHost/` 和 `SafariExtension/` 提供原生桥接。应用资源在 `Sources/Resources/` 和 `Assets/`，测试在 `Tests/OpenlyTests/` 和 `scripts/`。

## 构建与验证

除非用户明确要求例外，所有调试和发布构建、打包及安装均使用 `Openly Local Code Signing`。执行下列命令前，在同一终端会话中运行 `export OPENLY_SIGNING_IDENTITY=62CA3F0954461F4FF52DA5A7BE10CC91348CF991`。单次例外不改变项目默认设置。

构建前用 `security find-identity -v -p codesigning` 确认该身份可用。用 `codesign --verify --deep --strict <app>` 验证应用，并用 `codesign -d -r- <app>` 核对标识符 `com.openly.app` 和上述证书指纹。证书不可用、签名失败或身份不符时停止，保留已安装版本。

使用 macOS 14+、Swift 6 和 macOS Command Line Tools。

- `swift build` 编译 SwiftPM 目标。用 `python3 scripts/package-app.py debug` 构建完整的 `.build/Openly.app`，发布构建使用 `release`。
- `bash scripts/test.sh` 编译 Swift 断言测试并运行 Python 桥接测试。新增 Swift 用例沿用 `test...` 方法命名并接入测试入口。先完成 debug 打包，再用 `bash scripts/test.sh --integration` 验证文件关联接管与恢复。
- 修改浏览器扩展后运行 `node scripts/test-browser-extension.cjs`。提交前运行 `git diff --check`。
- 每次修改应用代码或资源后，用 `bash scripts/install-app.sh --force` 重新打包、更新 `/Applications/Openly.app` 并验证启动。安装、启动和 UI 验收前，确认已退出所有 Openly 实例和桥接进程，再启动唯一的目标构建。安装脚本清理失败时应退出，安装完成后应提示人工检查权限。

## 代码风格与实现约定

- Swift 使用四空格缩进，类型用 `UpperCamelCase`，方法和属性用 `lowerCamelCase`。扩展 JavaScript 使用两空格缩进，文件名沿用 `site-rules.js` 等命名方式。新增 Swift 文件时检查 `Package.swift` 和 `scripts/test.sh` 的显式源文件列表。
- SwiftUI 选择器使用 `FocusState`、`focusScope` 和 `focusSection` 管理焦点，将方向键、Tab 和回车绑定到实际控件，使用 `onMoveCommand` 和控件上的 `onKeyPress`。
- 窗口选项必须对应真实 AX 对象、Apple Events 窗口 ID 或扩展窗口 ID。Chrome 和 Edge 的身份与标签组依赖扩展。获授权的 Apple Events 可按窗口 ID 在 Chrome、Edge 和 Safari 中打开标签页。两种浏览器来源均无可用窗口时，可用 AX 对象确认焦点，再按浏览器默认方式打开。窗口失效时保留请求并提示刷新。无权限或无窗口时显示授权或刷新提示，禁止使用占位窗口或 Quartz 窗口列表兜底。

## 实机验收

由用户在系统设置中为 Openly 手动授予辅助功能、Chromium Profile 所需的完全磁盘访问权限，以及浏览器 Apple Events 所需的自动化权限。验收窗口聚焦、文件和链接接管、Profile 或已有窗口和标签组前，确认 Openly 自身的权限。权限未就绪时运行构建、静态检查和普通自动化测试，并记录未完成的实机验收。

窗口列表异常时先干净重启，再用 `log show --last 5m --style compact --predicate 'subsystem == "com.openly.app" && (category == "windows" || category == "browser")'` 检查 PID、错误码、数量和标题。日志仅记录排查所需的数据。

## 提交与 Pull Request

提交标题简述改动，沿用历史中的 `fix:`、`docs:` 等前缀或简短的祈使句。PR 说明用户可见变化、已运行的测试和待完成的实机验收。有相关 issue 时附链接，界面变更附截图。
