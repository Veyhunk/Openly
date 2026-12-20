# Openly

**打开方式，一目了然。** 原生 macOS 文件关联管理与打开接管工具，支持 macOS 14 及以上。

首次使用请看 [Openly 使用帮助](项目功能说明文档.md)，了解文件与网页接管、批量打开、浏览器身份和权限设置。

## 配置备份

在「通用 → 配置管理」中选择导出或导入的类别。导入时只更新所选类别，另一类沿用当前设置。

- **通用配置**保存窗口和菜单栏、启动监听、路由布局及剪贴板偏好。启用启动监听后可能触发本机已有的脚本。
- **用户配置**保存脚本路径和参数、启动提示文案、命令设置、替换规则、浏览器选择、自定义扩展名及有效关联。请使用可信来源，导入后核对关联变更。

「文件 → 导入配置」可识别两类文件和旧版完整备份。命令行使用 `Openly --export-config general` 或 `Openly --export-config user` 向标准输出导出 JSON，使用 `Openly --check-config 文件路径` 只读校验。

## 安装并重启本地版本

使用 `bash scripts/install-app.sh` 可按需复用或编译 Release。脚本先退出 Openly 和浏览器桥接进程，再安装并启动。安装完成后可在 Openly 的权限设置中核对 macOS 授权。脚本支持 `--force`、`--no-build` 和 `--no-launch`，并输出 `OPENLY_*` 状态字段。

持续使用本地重新构建的版本时，可以设置 `OPENLY_SIGNING_IDENTITY` 为钥匙串中的代码签名身份，并始终从同一个安装路径运行。默认临时签名的构建在重新编译后可能需要重新授权。

## 构建与使用

要求 Swift 6 工具链、macOS Command Line Tools；无需额外 Swift 包。

```bash
# 交互菜单：方向键 / 数字快捷键
./build.command

# 编译并打包 Openly 和浏览器桥接
python3 scripts/package-app.py release

# 打开构建产物
open .build/Openly.app
```

打包产物为 `.build/Openly.app`。日常使用前将它放入“应用程序”，再在“后缀管理”中接管所需类型，或在“浏览器接管”中接管网页链接。修改会先显示实际系统类型及连带后缀；失败和待验证项目保留逐项结果。

系统将接管的文件及网页链接发送给 Openly。Openly 在同一进程中管理打开队列与设置，并直接交给用户选定的目标。浏览器扩展按需通过 OpenlyBridge 通信。扫描结果与恢复记录保存在 `~/Library/Application Support/Openly/state.json`。

## 验证

```bash
swift build
bash scripts/test.sh
node scripts/test-browser-extension.cjs

# 在项目 .build/checks 内注册独立测试类型，验证接管与恢复
python3 scripts/package-app.py debug
bash scripts/test.sh --integration

# Release 主进程冷启动测量（需先打开管理页建立应用缓存）
python3 scripts/package-app.py release
swiftc -parse-as-library scripts/benchmark.swift -o .build/checks/benchmark
.build/checks/benchmark
```

`test.sh` 直接编译生产代码并执行断言，兼容缺少 XCTest 模块的 Command Line Tools 环境。测试失败返回非零退出码。浏览器扩展测试覆盖窗口枚举、标签组路由、目标失效、部分失败与无效请求；Native Messaging 测试覆盖一次性令牌、重放拒绝和过期请求。

窗口或浏览器列表异常时，先完全退出并重启 Openly，再查看日志：

```bash
log show --last 5m --style compact --predicate 'subsystem == "com.openly.app" && (category == "windows" || category == "browser")'
```

`windows` 日志记录 AX 权限状态、目标 PID、错误码、返回数量、标题和子角色；`browser` 日志记录每个 Profile 返回的窗口与标签组数量及窗口标题。

[验证记录](docs/implementation-validation.md) 区分自动化、实机与待验证项目。

## 发布打包

```bash
./scripts/project-launcher.sh package
./scripts/project-launcher.sh dmg
```

本地构建使用 ad-hoc 签名。面向外部分发时需使用开发者证书签名并公证。

## 代码入口

| 目录 | 职责 |
|---|---|
| `Sources/Core` | 文件类型规划、系统关联读写、本地恢复记录 |
| `Sources/Manager` | 原生管理界面、操作预览与结果、应用入口 |
| `Sources/Routing` | 打开面板、窗口能力、浏览器与 VS Code 转发 |
| `Sources/Services` | 应用扫描与内置描述库 |
| `BridgeHost` / `BrowserExtension` | 按需浏览器扩展桥接 |
| `Tests` / `scripts` | 自动化验证、原生打包与启动器 |

设计依据：[原生界面设计](docs/native-ui-redesign.md)、[接管技术报告](docs/open-routing-feasibility.md)。
