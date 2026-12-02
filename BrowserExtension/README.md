# Openly 浏览器扩展

1. 在 Openly → 浏览器接管中选择浏览器并点击「安装扩展…」。Openly 会复制扩展文件夹路径。已有辅助功能授权时，Openly 会在浏览器中打开管理页。也可在浏览器地址栏输入 `chrome://extensions/` 或 `edge://extensions/`。启用开发者模式，选择「加载已解压的扩展程序」，用粘贴的路径选择扩展文件夹。
2. 复制扩展 ID，回到 Openly → 浏览器接管，粘贴 ID 并点击「连接扩展」。
3. 在需要使用的每个个人资料中安装。需要选择无痕窗口时，在扩展详情中允许无痕访问。

在 Openly 的高级打开面板中选择浏览器。扩展连接就绪时会读取已打开的窗口和标签组。短暂出现的连接页会在完成后关闭。窗口与标签组路由仍通过一次性连接页完成。网页点击使用扩展后台转发，原生桥仅在请求期间启动。

移动 Openly.app 后请重新点击“连接扩展”，以更新本机程序路径。

在 Openly → 权限设置 → 浏览器扩展与窗口预览中，可以按浏览器账号打开扩展管理页。完成加载和连接后，点击该账号的「检查版本与窗口」查看加载版本、窗口标题和标签页数量。若加载版本低于 Openly 随包版本，请在扩展管理页点击「重新加载」，再刷新相关网页。若扩展最初从另行复制的文件夹加载，先更新那份文件夹。

Firefox 和已连接原生桥的 Safari 扩展会在打开工具栏菜单时报告版本。返回 Openly 后可查看最近报告的版本和随包版本。

## 网页链接接管

- 从扩展图标打开「扩展设置」，可选择拦截普通链接、站内链接、新标签页链接和带地址的图片热区或 SVG 链接。支持 MAIN 世界的构建还可尝试接管用户直接点击触发的 `window.open`，限明确的 HTTP／HTTPS 地址、`_blank` 且指定 `noopener` 或 `noreferrer`。表单、下载、页内跳转和修饰键点击保持浏览器行为。
- 选择「在页面内询问」或「在 Openly 中询问」。页面内的「忽略此网站」会打开加入黑名单窗口，保存后放行当前点击。通过该按钮加入的忽略项在两种名单模式下均生效，可从黑名单移出。
- 网站名单按来源页面的域名匹配。扩展菜单可以加入或移出当前精确域名。一个名单项可以包含多条规则，支持从建议中多选，也可以逐行输入地址、加入候选后继续勾选。用 `example.com` 匹配根域，另加 `*.example.com` 匹配子域。菜单会提示通配符的命中来源。「移出」只排除当前域名，其他匹配网站继续生效。可在设置中恢复该域名的匹配或删除整项。
- 网页弹层和 Openly 原生选择器中的「当前」表示本次点击原本的标签页或新标签页动作。原生选择器可以交回来源浏览器。来源标签页关闭或超时后，这个动作不再可用。

## Firefox 和 Safari

打包后的扩展资源位于 Openly.app 的 `Contents/Resources/BrowserExtensions`。也可运行 `python3 scripts/package-browser-extensions.py` 在 `.build/browser-extensions` 生成开发用文件夹。

- **Firefox**：从 `about:debugging#/runtime/this-firefox` 临时加载 Firefox 文件夹里的 `manifest.json`，然后在 Openly「权限设置 → 浏览器扩展与对接」的 Firefox 区点击「连接扩展」。普通发行版长期安装需要 Firefox 扩展签名。Firefox 网页接管通过固定扩展 ID 连接原生桥。
- **Safari**：支持临时加载扩展文件夹的 Safari 版本可以用 Safari 文件夹测试页面内询问。原生对接需要随 Openly 分发的 Safari Web Extension。构建时同时提供 `OPENLY_SIGNING_IDENTITY` 和该签名团队可用的 `OPENLY_SAFARI_APP_GROUP`，再运行 `python3 scripts/package-app.py release`。在 Safari 扩展设置启用 Openly 并授予所需网站访问。Safari 构建使用 DOM 点击路径。
- Chrome、Edge 的现有 Profile、窗口和标签组路由继续使用其扩展桥。Firefox 和 Safari 的网页点击支持不等同于 Chromium 的 Profile 和标签组路由。
