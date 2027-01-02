<div align="center">

<img src=".github/readme/banner.webp" width="100%" alt="Parfait：第三方 pixiv 客户端，支持中国大陆直连">

[![最新版本](https://img.shields.io/github/v/release/Lopution/Parfait?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC)](https://github.com/Lopution/Parfait/releases/latest)
[![Android 10+](https://img.shields.io/badge/Android-10%2B-3DDC84?logo=android&logoColor=white)](#下载与安装)
[![License](https://img.shields.io/github/license/Lopution/Parfait)](LICENSE)
[![CI](https://img.shields.io/github/actions/workflow/status/Lopution/Parfait/ci.yml?branch=main&label=CI)](https://github.com/Lopution/Parfait/actions/workflows/ci.yml)
[![Last commit](https://img.shields.io/github/last-commit/Lopution/Parfait)](https://github.com/Lopution/Parfait/commits/main)
[![Code size](https://img.shields.io/github/languages/code-size/Lopution/Parfait)](https://github.com/Lopution/Parfait)
[![Downloads](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FLopution%2FParfait%2Fbadges%2Fdownloads.json)](https://github.com/Lopution/Parfait/releases)

**[⬇️ 下载最新版](https://github.com/Lopution/Parfait/releases/latest)** · **[常见问题](#常见问题)** · **[交流与反馈](#交流与反馈)**

简体中文 | [English](README.en.md)

</div>

> [!NOTE]
> 本项目是非官方的第三方客户端，与 pixiv Inc. 无关。作品版权归原作者所有，下载内容仅供个人收藏，请勿二次上传或商用。

Parfait 是 Android 上的第三方 pixiv 客户端，基于已停更的开源项目 Pixiv Func 重写，让你不用一直开着代理，也能顺畅看图、读小说、按本地偏好发现作品并批量下载。

- **免代理直连**：日常浏览与下载无需代理，只有首次登录需要（见[登录](#登录)）。内置统一 Rust 网络层，图片源默认「自动」按当前网络挑选最快线路；遇到加载慢或断连时，可用「分层连通性探测」定位原因。断网时在底栏上方显示无遮挡离线/待同步状态条，恢复联网自动补发收藏、关注与追更。
- **看图、阅读与本地个性化**：支持插画、漫画、动图（Rust 原生导出 GIF）与小说阅读（正文插图、章节跳转、pixiv 书签同步、离线书架、单篇/全系列 TXT 导出与本地 TXT 导入）。插画与漫画推荐支持端侧「本地个性化」排序、探索偏好调节与「不感兴趣」，所有偏好记录均保存在本机。
- **批量下载**：支持多选下载或一键下载画师全部作品（含动图导出 GIF）；支持按作者、系列或多图自动归类子文件夹、页码补零和自定义命名模板；保存到文件夹时可同步导出 TXT 作品简介，并支持单独指定小说 TXT 导出目录。
- **顺滑界面与无追踪**：全自研 Parfait 界面组件配 120Hz 顺滑交互，支持 Android/iOS 对等跟手画布返回、平板/折叠屏/桌面端自适应双栏布局；无广告、无统计或遥测，只申请功能必需的系统权限（见[常见问题](#常见问题)）。

## 截图

<!-- The no-break spaces under the last row keep every column as wide as a screenshot: on a phone the table scrolls sideways instead of shrinking them. -->
<table align="center">
<tr>
<td align="center" valign="top"><img src=".github/readme/home.webp" width="200" alt="推荐"><br><b>推荐</b><br><sub>插画、漫画、小说与<br>本地个性化推荐</sub></td>
<td align="center" valign="top"><img src=".github/readme/detail.webp" width="200" alt="作品详情"><br><b>作品详情</b><br><sub>浏览作品信息、<br>评论与相关推荐</sub></td>
<td align="center" valign="top"><img src=".github/readme/search.webp" width="200" alt="搜索"><br><b>搜索</b><br><sub>特辑、热门标签，<br>以图搜图</sub></td>
<td align="center" valign="top"><img src=".github/readme/profile.webp" width="200" alt="画师主页"><br><b>画师主页</b><br><sub>作品、收藏、标签筛选<br>与关注列表</sub></td>
</tr>
<tr>
<td align="center" valign="top"><img src=".github/readme/ranking.webp" width="200" alt="排行"><br><b>排行</b><br><sub>33 个细分分类，<br>支持按日期回看</sub><br>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</td>
<td align="center" valign="top"><img src=".github/readme/novel.webp" width="200" alt="小说阅读"><br><b>小说阅读</b><br><sub>字号配色、离线书架<br>与一键翻译</sub><br>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</td>
<td align="center" valign="top"><img src=".github/readme/viewer.webp" width="200" alt="看图"><br><b>看图</b><br><sub>多页作品拖动跳页，<br>保存与分享</sub><br>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</td>
<td align="center" valign="top"><img src=".github/readme/downloads.webp" width="200" alt="下载任务"><br><b>下载任务</b><br><sub>多页分组、状态筛选，<br>支持暂停与续传</sub><br>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</td>
</tr>
</table>

## 更多功能

- **搜索与筛选**：支持多关键词分别补全、排除标签（`-标签`）、插入 `OR` 与历史置顶；免费账号也可按收藏数下限、时间与是否 AI 作品过滤；画师主页支持按标签筛选作品；以图搜图支持 SauceNAO、IQDB、ascii2d 和 TinEye。
- **收藏、历史与追更**：支持快速收藏自动附带作品标签、未分类筛选、稍后再看，以及可搜索、按类型筛选的浏览历史；支持漫画和小说系列追更并记住阅读进度；离线操作队列支持查看、手动重试或清空。
- **本地个性化与内容屏蔽**：插画与漫画推荐可在「我的 → 推荐偏好画像」切换「官方推荐 / 本地个性化」，随时查看、移除、重建或清空本机偏好权重与「不感兴趣」记录；标签、画师与单篇作品屏蔽全本地持久化（支持离线与无上限），也可在本地隐藏 R-18 和 AI 生成作品。
- **评论与翻译**：支持在作品页发表带表情和贴图的评论；评论和小说支持 Google、百度、Index Translate（2B / 9B / 35B-A3B）或自定义 OpenAI 兼容接口翻译。
- **主题工作室与个性化外观**：主题设置内置实时交互预览，提供 6 组精选配色、4 种色彩风格（鲜明 / 浸润 / 柔和 / 纯灰）、支持实时 WCAG 对比度校验的自定义主题色、跟随系统壁纸动态取色与 OLED 纯黑深色模式；提供可选的 GPU 原生液态玻璃胶囊材质、底栏标签切换动效，以及底栏项目、启动页和网格密度自定义；界面支持简体中文、English、日本語和 Русский。
- **多账号与备份**：支持多账号独立切换；设置、屏蔽列表、推荐偏好画像与浏览历史可导出备份，方便在新设备上导入恢复。

## 下载与安装

请前往 [Releases](https://github.com/Lopution/Parfait/releases/latest) 下载 APK（要求 **Android 10** 及以上）：

| 文件 | 适用设备 |
|---|---|
| `parfait-v版本号-github-arm64-v8a.apk` | 绝大多数手机，不确定选它即可 |
| `parfait-v版本号-github-armeabi-v7a.apk` | 较旧的 32 位设备 |

本项目仅在 GitHub Releases 发布，网盘、群文件等渠道均为第三方转载，可按[常见问题](#常见问题)中的方法核对签名。后续更新可在应用内「我的 → 关于 → 检查更新」完成（默认优先直连 GitHub，不可达时自动切换内置加速源，也可配置自定义 HTTPS 加速前缀并一键测速；所有清单与安装包均经离线签名与哈希校验），也可使用 [Obtainium](https://github.com/ImranR98/Obtainium) 订阅本仓库。

Windows 版本正在适配中，后续将以预览版形式发布。

## 登录

pixiv 只支持通过官方网页登录。登录页和人机验证都在系统 WebView 里打开，走的是系统网络，不经过 Parfait 的直连层，因此**首次登录或注册仍需先开启代理**；登录完成后，日常浏览和下载就不需要代理了。

如果另一台设备上已经登录过 Parfait，可在旧设备的「我的 → 账号管理」中导出账号凭据或复制 `refresh_token`，再在新设备的登录页用剪贴板数据或令牌完成登录，无需开代理。登录页加载卡住时，也可以改用系统浏览器完成登录后再粘贴链接返回。

## 常见问题

<details>
<summary>打不开页面，或者图片加载很慢？</summary>

1. 在「我的 → 设置 → 网络」中运行「分层连通性探测」，根据探测结论切换网络模式。
2. 若页面能打开但图片加载慢，可在「我的 → 设置 → 网络 → 图片源」中选择「自动」、切换其他镜像，或填写自定义反代。

</details>

<details>
<summary>下载的文件保存在哪里？</summary>

默认保存在系统相册的「Parfait」相册中。可在「我的 → 设置 → 下载设置 → 保存位置」中改为其他相册，或通过系统目录选择器指定任意文件夹；文件命名模板与独立的小说 TXT 导出目录也在「下载设置」中修改。

</details>

<details>
<summary>如何确认安装包是官方发布的？</summary>

所有 APK 均使用同一张证书签名。手机端可使用 [AppVerifier](https://github.com/soupslurpr/AppVerifier) 核对包名与 SHA-256 指纹：

```text
io.github.lopution.parfait
D0:B4:1A:FC:87:B7:D2:07:51:1A:52:BD:8C:CC:A6:56:3C:67:3C:2D:F1:0A:67:71:D1:C3:38:4A:B6:5C:B1:12
```

电脑端可使用 Android SDK 的 `apksigner` 验证：

```bash
apksigner verify --print-certs parfait-v版本号-github-arm64-v8a.apk
# 输出应包含：
# Signer #1 certificate SHA-256 digest: d0b41afc87b7d207511a52bd8ccca6563c673c2df10a6771d1c3384ab65cb112
```

通过「检查更新」安装新版本时（无论直连 GitHub 还是经由加速源），应用都会先离线校验版本清单的 ECDSA 签名，以及新 APK 的文件大小、SHA-256 哈希、包名和签名证书，确认无误后再交由系统安装。

</details>

<details>
<summary>应用申请哪些权限，数据会发送到哪里？</summary>

权限仅包括网络、振动（触感反馈）和安装应用（仅用于应用内更新）。自 Android 17 起，仅当图片源、DoH、翻译接口或系统代理设为局域网地址时，才会额外申请「附近设备」权限。

账号凭据保存在系统安全存储中，本地个性化推荐偏好、屏蔽列表、浏览历史与运行日志均只保存在本机。只有在你主动翻译或以图搜图时，相应的文字或图片才会发送给所选服务。

- **图片源为「自动」（默认）时**：应用会向官方源及 pixiv.re、pixiv.nl、pixiv.cat 三个公共镜像各请求一张测试图片，再选用最快的一个加载图片。测速时三个镜像都会收到请求；选中镜像后，其运营方能看到你的 IP 地址和所请求的图片地址。不希望经过第三方镜像时，可在「我的 → 设置 → 网络 → 图片源」中选择「官方源」。
- **更新源为「自动」（默认）时**：检查更新优先直连 GitHub，仅在直连不可达时回退到内置加速源；所有更新元数据与 APK 仍经内置公钥离线验签，加速源无法篡改安装包。不希望经过加速源时，可在「我的 → 关于 → 更新源」中选择「仅直连 GitHub」。

</details>

## 交流与反馈

- 问题反馈与功能建议：[GitHub Issues](https://github.com/Lopution/Parfait/issues)。建议附上「我的 → 关于 → 导出日志」导出的日志，上传前请检查其中是否有不希望公开的信息。
- 安全漏洞请勿提交公开 Issue，请按 [SECURITY.md](SECURITY.md) 中的说明私下联系。
- QQ 交流群：**167853962**
- 邮箱：[fuyian533@gmail.com](mailto:fuyian533@gmail.com)

<img src=".github/readme/qq-group.webp" width="260" alt="Parfait 交流群二维码，群号 167853962">

## 参与开发与致谢

欢迎提交 Issue 和 Pull Request，构建流程与代码规范请参考 [CONTRIBUTING.md](CONTRIBUTING.md)。

<details>
<summary>技术实现</summary>

界面与交互采用 Flutter 编写（Riverpod + go_router + 自研 Parfait UI 组件底座），核心网络、本地存储、推荐评分与媒体编解码统一收敛至跨端 Rust 核心库（通过 `flutter_rust_bridge` 编为单一原生动态库 `parfait_native`）：

- **原生网络层（`parfait-net`：`hyper` + `rustls` + `tokio`）**：统一承担 Pixiv OAuth、App API、图片多线路调度与下载续传。依次尝试 ECH（经 Cloudflare）、DoH 解析后连接和免 SNI 握手（仅用于图片服务器），并记住可用方式；「网络模式」设为「仅直连」时只使用系统网络。该网络层仅处理 pixiv 相关域名，不接管其他应用流量；无论走哪条线路，证书链与域名均由 `rustls` 使用内置可信根证书库完整校验，不可关闭。
- **图片线路与连通性探测**：按运营商或 Wi-Fi 分别记录各线路的速度与卡顿，自动选用最快线路并在预加载时少量探索备选线路（记录仅存本机）；分层连通性探测依次检查系统 DNS、DoH、TCP 连通性与各方式 TLS 握手，定位故障环节并给出设置建议。
- **原生存储与媒体核心（`parfait-storage` + `parfait-core`）**：全部 6 个本地 SQLite 数据库（内嵌 SQLite）、端侧个性化推荐评分，以及动图 ZIP 安全校验 / GIF 导出和以图搜图 JPEG 编码均在 Rust 原生层执行，降低主线程阻塞并保持紧凑体积。

</details>

- **Pixiv Func**：原作者 git-xiaocao（小草）。原仓库已无法访问，本项目参考的源码存档见 [svenfuss/pixiv_func_mobile](https://github.com/svenfuss/pixiv_func_mobile)，版权归属与修改说明见 [NOTICE](NOTICE)。
- **[PixEz](https://github.com/Notsfsssf/pixez-flutter)** 与 **[Pixiv-Shaft](https://github.com/CeuiLiSA/Pixiv-Shaft)**：设计与实现上的参考。
- **[LinuxDo 社区](https://linux.do/)**：感谢社区朋友们的支持与测试反馈。

<a href="https://linux.do/" aria-label="LinuxDo 社区">
  <img src="https://img.shields.io/badge/%E7%A4%BE%E5%8C%BA-LINUXDO-008ACB?style=for-the-badge&labelColor=555555" alt="LinuxDo 社区">
</a>

## 许可证

[AGPL-3.0-only](LICENSE)
