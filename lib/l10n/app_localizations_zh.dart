// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get networkDohEndpointsInvalid => 'DoH 地址列表无效';

  @override
  String get welcome1 => '感谢使用 Parfait';

  @override
  String get welcome2 => '先做几项初始设置';

  @override
  String get start => '开始';

  @override
  String get selectLanguage => '选择你的语言';

  @override
  String get next => '下一步';

  @override
  String get dark => '深色';

  @override
  String get light => '浅色';

  @override
  String get system => '跟随系统';

  @override
  String get loginTitle => '注册或登录';

  @override
  String get loginProxyNoticeTitle => '提示';

  @override
  String get loginProxyNoticeBody =>
      '由于网络环境限制，登录和注册需要先在系统或其他应用中开启代理。Parfait 不内置代理。';

  @override
  String get loginProxyNoticeCancel => '取消';

  @override
  String get loginProxyNoticeContinue => '我已开启代理';

  @override
  String get register => '注册';

  @override
  String get login => '登录';

  @override
  String get loginPageClosed => '页面已关闭，请重新打开';

  @override
  String get loginCallbackInvalid => '登录链接或授权码无效，请重试';

  @override
  String loginNetworkError(String status) {
    return '网络错误（HTTP $status）';
  }

  @override
  String get loginPageLoadFailed => '页面加载失败';

  @override
  String get loginWebView2Missing =>
      '登录需要 WebView2 Runtime，但当前系统未检测到它。请安装后重新打开本页。';

  @override
  String get loginInstallWebView2 => '安装 WebView2 Runtime';

  @override
  String get loginReload => '重新加载';

  @override
  String get loginRestart => '重新登录';

  @override
  String get loginFailed => '登录失败';

  @override
  String get loginExternalTitle => '在浏览器中完成登录';

  @override
  String get loginExternalDescription =>
      '在系统浏览器完成 Pixiv 登录后，把跳转后的 pixiv:// 链接或授权码粘贴到下方即可。';

  @override
  String get loginCallbackHint => 'pixiv://account/login?code=… 或授权码';

  @override
  String get loginPasteCallback => '粘贴登录链接或授权码';

  @override
  String get loginCompleteButton => '完成登录';

  @override
  String get loginBrowserLaunchFailed => '无法打开系统浏览器';

  @override
  String get networkCompatibility => 'Pixiv 官方网络兼容';

  @override
  String get networkCompatibilityHint =>
      '开启时，访问 Pixiv 官方域名会在加密 DNS、ECH、无 SNI 等兼容连接与直连之间选择能用的一种，并记住成功的方式。所有连接都会校验证书；关闭此开关即只走直连。不会代理其他流量。';

  @override
  String get useLoginWithClipboard => '使用剪贴板数据登录';

  @override
  String get accountTransferExportTitle => '导出账号凭据';

  @override
  String get accountTransferWarning =>
      '剪贴板里的凭据是明文，可能被其他应用读取；此格式不提供加密或发送者认证。粘贴后请自行清空剪贴板。';

  @override
  String get accountTransferSensitiveWarning =>
      '此设备不支持敏感剪贴板标记（Android 13+ 才支持），凭据不会被标记为敏感内容。请尽快粘贴。';

  @override
  String get accountTransferCopied =>
      '账号迁移数据已复制，请尽快在目标设备粘贴。5 分钟后你回到 Parfait 时，它会被清除。';

  @override
  String get accountTransferImported => '账号迁移成功';

  @override
  String get accountTransferClipboardReplaced => '账号已导入；剪贴板已被其他内容替换，未执行清除。';

  @override
  String get accountTransferCorrupt => '剪贴板账号数据损坏或格式不受支持';

  @override
  String get accountTransferCredentialInvalid => '账号凭据无效，请重新登录或重新复制';

  @override
  String get accountTransferVerificationUnavailable => '暂时无法向 Pixiv 验证账号凭据';

  @override
  String get accountTransferNoAccount => '当前没有可复制的已登录账号';

  @override
  String get accountTransferCredentialUnavailable => '当前账号凭据不可用，请重新登录';

  @override
  String get accountTransferClipboardUnavailable => '剪贴板当前不可用';

  @override
  String get accountTransferStorageFailure => '账号迁移记录无法安全保存';

  @override
  String get loginAgree => '登录即表示你同意';

  @override
  String get userAgreement => '《Parfait 用户使用协议》';

  @override
  String get agreementTitle => 'Parfait 用户使用协议';

  @override
  String get agreementIntro =>
      '感谢使用 Parfait。使用本应用即表示你已阅读并同意以下条款；如不同意，请停止使用本应用。';

  @override
  String get agreementServiceTitle => '服务说明';

  @override
  String get agreementServiceBody =>
      'Parfait 是开源的非官方 Pixiv 第三方客户端，与 Pixiv Inc. 没有隶属关系，源代码以 AGPL-3.0 许可证公开。\n\n本应用不提供内容，所有作品与资料都来自 Pixiv。';

  @override
  String get agreementAccountTitle => '账号与登录';

  @override
  String get agreementAccountBody =>
      '注册和登录在应用内打开的 Pixiv 官方网页中完成；本应用不读取、也不保存你的密码。登录后得到的凭据保存在系统安全存储中。\n\n「导出账号凭据」会把凭据以明文放进系统剪贴板：Android 13 及以上会标记为敏感内容。5 分钟后你回到 Parfait 时会清除它，但无法保证一定清除，粘贴后请自行清空剪贴板。请只在自己的设备之间使用。\n\n使用第三方客户端是否符合 Pixiv 的规则由你自行判断，账号因此受到的限制由你自行承担。';

  @override
  String get agreementUsageTitle => '使用规范';

  @override
  String get agreementUsageBody =>
      '请遵守所在地法律和 Pixiv 的使用条款。不得把本应用用于批量抓取、自动刷量、骚扰他人，或其他会损害 Pixiv 与创作者权益的用途。\n\n限制级内容按你的 Pixiv 账号设置显示；未成年人不得浏览限制级内容。';

  @override
  String get agreementContentTitle => '内容与版权';

  @override
  String get agreementContentBody =>
      '作品、评论、用户资料等内容的版权归相应权利人所有。下载仅供个人保存；转载或再分发须取得权利人许可。';

  @override
  String get agreementNetworkTitle => '网络访问';

  @override
  String get agreementNetworkBody =>
      '在默认的「自动」网络模式下，访问 Pixiv 官方域名（API、登录、网页、图片）时，本应用会在以下连接方式中选择能用的一种，并记住成功的方式，之后优先使用：\n• 经 Cloudflare 的 ECH 加密握手连接；\n• 通过加密 DNS（默认 Cloudflare、Google）解析地址后连接，获取 ECH 配置时查询阿里云 DNS；\n• 仅限图片：不带 SNI 连接内置、经加密 DNS 查到并验证可用，或上次可用的 Pixiv 图片服务器地址；\n• 系统直连。\n以上方式都会校验证书。图片不沿用记住的方式，而是按网络分别记录每种方式加载图片的快慢与失败，使用最快的一种，并在预加载时偶尔试用其他方式。在新网络上，以及 Cloudflare 的常用地址加载图片较慢时，还会各取一张小图试几个其他 Cloudflare 地址，保留更快或位于其他机房的地址。区分网络依据的是移动运营商代码，或由 Wi-Fi 路由器地址算出的摘要；这些记录只保存在本机。\n\n如果只想使用系统直连，请在「设置 → 网络 → 网络模式」选择「仅直连」，这会关闭以上所有兼容连接。\n\n图片源默认为「自动」：在官方图片服务器与第三方镜像（i.pixiv.re、i.pixiv.nl、i.pixiv.cat）之间测速，使用最快的一个。经由镜像时，镜像运营方能看到你请求的图片地址和你的 IP 地址。可在「设置 → 网络 → 图片源」固定为官方源。\n\n本应用不代理其他流量；网络可用性、接口变更与服务中断不由本应用保证。';

  @override
  String get agreementThirdPartyTitle => '第三方服务';

  @override
  String get agreementThirdPartyBody =>
      '以下服务只在你使用相应功能时访问：\n• 评论与小说翻译（默认关闭）：把原文发送给你选择的 Google 翻译、百度翻译、Bilibili Index Translate（公共接口）或你填写的 OpenAI 兼容接口；\n• 以图搜图：把你选择的图片上传到你选择的 SauceNAO、iqdb、ascii2d 或 TinEye。\n\n登录网页由 Pixiv 提供，可能加载 Pixiv 使用的第三方资源（例如人机验证）。\n\n检查更新：本应用每 24 小时最多自动访问一次 GitHub 上的版本清单；F-Droid 版本不检查更新。';

  @override
  String get agreementPrivacyTitle => '隐私与本地数据';

  @override
  String get agreementPrivacyBody =>
      '设置、缓存、浏览历史、稍后再看与下载文件都保存在本机。本应用没有统计、广告或崩溃上报，不会把你的数据发送到开发者的服务器。\n\n崩溃日志只保存在本机，由你决定是否通过「我的 → 关于 → 导出日志」分享。\n\n卸载应用或清除数据会删除这些内容（保存到公共目录的下载文件除外）。';

  @override
  String get agreementDisclaimerTitle => '免责声明';

  @override
  String get agreementDisclaimerBody =>
      '本应用按现状提供，不保证没有错误或持续可用。因网络、账号、第三方服务或不可抗力造成的内容丢失、访问失败或其他损失，作者在法律允许范围内不承担责任。';

  @override
  String get agreementUpdatesTitle => '协议更新';

  @override
  String get agreementUpdates => '协议可能随功能或法律变化而更新；更新后继续使用即表示接受更新后的协议。';

  @override
  String get settingsTitle => '设置';

  @override
  String get settingsSearchHint => '搜索设置';

  @override
  String get settingsSearchEmpty => '没有匹配的设置';

  @override
  String get settingsGroupAppearance => '外观';

  @override
  String get settingsGroupNetwork => '网络与下载';

  @override
  String get settingsGroupBrowse => '浏览';

  @override
  String get settingsGroupLibrary => '我的内容';

  @override
  String get settingsGroupDeveloper => '开发者';

  @override
  String get developerOptionsUnlocked => '开发者选项已开启';

  @override
  String developerOptionsCountdown(int count) {
    return '再点 $count 次开启开发者选项';
  }

  @override
  String get settingsGroupData => '数据';

  @override
  String get accountSettings => '账号';

  @override
  String get networkSettings => '网络';

  @override
  String get networkMode => 'Pixiv 官方网络兼容';

  @override
  String get networkModeListTitle => '网络模式';

  @override
  String get networkModeAutomatic => '自动';

  @override
  String get networkModeAutomaticHint => '自动选择能用的连接方式。';

  @override
  String get networkModeDirectOnly => '仅直连';

  @override
  String get networkModeDirectOnlyHint => '只走系统直连；适合直连可用的网络。';

  @override
  String get networkModeCompatPrefer => '兼容优先';

  @override
  String get networkModeCompatPreferHint => '优先尝试兼容通道，不行再直连；适合直连已被阻断的网络。';

  @override
  String get networkEffectiveRoutes => '当前生效路由';

  @override
  String get networkEffectiveRoutesEmpty => '暂无路由记录';

  @override
  String get networkRouteForImages => '图片加载';

  @override
  String get networkRouteKindDirect => '直连';

  @override
  String get networkRouteKindCompat => '兼容通道';

  @override
  String get networkImageRouteOrigin => 'Pixiv 源站';

  @override
  String networkImageRouteCloudflare(int number) {
    return 'Cloudflare $number';
  }

  @override
  String networkImageRouteCloudflareColo(int number, String colo) {
    return 'Cloudflare $number · $colo';
  }

  @override
  String networkImageRouteScore(String seconds, int percent) {
    return '图片加载 · 每 100 KB 约 $seconds 秒 · 失败 $percent%';
  }

  @override
  String get networkImageRouteInUse => '使用中';

  @override
  String get networkThirdParty => '第三方服务可达性';

  @override
  String get networkReachable => '可达';

  @override
  String get networkUnreachable => '不可达';

  @override
  String get networkChecking => '检测中…';

  @override
  String get networkAdvanced => '高级设置';

  @override
  String get networkAdvancedReset => '恢复默认';

  @override
  String get networkAdvancedResetConfirm => '将 DoH 端点与 ECH 前置主机恢复为默认值。';

  @override
  String get networkDoh => '严格回退使用 DoH 解析';

  @override
  String get networkDohHint =>
      '启用后，回退阶梯使用 DoH 解析（默认 Cloudflare DoH：域名端点 + 静态 Anycast IP，免系统 DNS 投毒；自定义端点解析域名）；关闭则仅用系统 DNS。';

  @override
  String get networkDohEndpoints => 'DoH 端点';

  @override
  String get networkDohEndpointsHint => '逗号分隔的 https URL';

  @override
  String get networkEchFrontHost => 'ECH 前置主机';

  @override
  String get networkEchFrontHostHint =>
      '查询 HTTPS RR 获取 ECH config 的域名（默认 cloudflare-ech.com）';

  @override
  String get networkEchHostInvalid => '前置主机名无效';

  @override
  String get networkProbe => '分层连通性探测';

  @override
  String get networkProbeTitle => '分层连通性探测';

  @override
  String get frameProbeTitle => '帧探针';

  @override
  String get frameProbeHint =>
      '滚动时记录帧耗时。可离开本页去目标页面滚动，回来停止并复制报告。仅 debug/profile 构建可见。';

  @override
  String get heroAnomalyTitle => 'Hero 异常';

  @override
  String get heroAnomalyHint => '图片飞行的起点或落点不在卡片上时自动记下，保留最近 20 条，可复制给开发者。';

  @override
  String get heroAnomalyEmpty => '暂无记录';

  @override
  String get heroAnomalyRecorded => '已记录一次 Hero 异常';

  @override
  String get heroAnomalyClear => '清空记录';

  @override
  String get frameProbeStart => '开始记录';

  @override
  String get frameProbeRecording => '录制中';

  @override
  String get frameProbeCapHint => '已达帧数上限，正在丢弃最旧帧。';

  @override
  String get frameProbeStop => '停止';

  @override
  String get networkProbeRun => '开始探测';

  @override
  String get networkProbeRunning => '探测中…';

  @override
  String get networkProbeNotRun => '尚未运行';

  @override
  String get networkProbeHostFailed => '主机探测失败';

  @override
  String get networkProbeCopied => '报告已复制';

  @override
  String get networkProbeDnsDiff => '附加信息：系统 DNS 与 DoH 的公共地址没有交集。';

  @override
  String get networkProbeStepSystemDns => '系统 DNS';

  @override
  String get networkProbeStepDoh => 'DoH';

  @override
  String get networkProbeStepTcp => 'TCP';

  @override
  String get networkProbeStepTls => 'TLS';

  @override
  String get networkProbeStepHttp => '最小请求';

  @override
  String get networkProbeStepEch => 'ECH';

  @override
  String get networkProbeStepNoSni => '空 SNI';

  @override
  String get networkProbeStepOk => '成功';

  @override
  String get networkProbeStepFailed => '失败';

  @override
  String get networkProbeStepSkipped => '跳过';

  @override
  String get networkProbeConclusionAllReachable => '可访问';

  @override
  String get networkProbeConclusionDnsPolluted => 'DNS 污染';

  @override
  String get networkProbeConclusionSniBlocked => 'SNI 被封';

  @override
  String get networkProbeConclusionEchAvailable => '应选 ECH';

  @override
  String get networkProbeConclusionNoSniAvailable => '应选空 SNI';

  @override
  String get networkProbeConclusionIpBlackholed => 'IP 黑洞';

  @override
  String get networkProbeConclusionAppLayer => '应用层';

  @override
  String get networkProbeConclusionInconclusive => '不确定';

  @override
  String get networkProbeOverview => '探测总览';

  @override
  String get networkProbeWorst => '最劣';

  @override
  String get networkProbeDetails => '明细';

  @override
  String get networkProbeAdviceAllReachable => '全部可达，无需调整。';

  @override
  String get networkProbeAdviceEchAvailable => 'ECH 可用——「自动」或「兼容优先」模式都会用它。';

  @override
  String get networkProbeAdviceNoSniAvailable => '空 SNI 通道可用——「兼容优先」模式会用它。';

  @override
  String get networkProbeAdviceSniBlocked => '真实 SNI 被封——建议把网络模式设为「兼容优先」。';

  @override
  String get networkProbeAdviceDnsPolluted => '系统 DNS 被污染——保持 DoH 开启即可绕过。';

  @override
  String get networkProbeAdviceIpBlackholed => 'IP 被黑洞，客户端无法绕过——请更换网络。';

  @override
  String get networkProbeAdviceAppLayer => '传输层正常，问题在应用层——可复制报告反馈。';

  @override
  String get networkProbeAdviceInconclusive => '无法得出结论——换个网络或稍后重试。';

  @override
  String get networkProbeApplyCompat => '切换到兼容优先';

  @override
  String get networkProbeEnableDoh => '开启 DoH 解析';

  @override
  String get copy => '复制';

  @override
  String get themeSettings => '主题';

  @override
  String get followSystemColors => '跟随系统取色';

  @override
  String get followSystemColorsHint => '用壁纸或系统强调色作为主题色';

  @override
  String get followSystemColorsUnavailable => '当前系统不提供系统取色';

  @override
  String get pureBlackDarkMode => '纯黑模式';

  @override
  String get pureBlackDarkModeHint => '深色模式下使用纯黑 OLED 背景';

  @override
  String get floatingBottomBar => '悬浮胶囊底栏';

  @override
  String get floatingBottomBarHint => '移动端底栏以悬浮胶囊呈现';

  @override
  String get languageSettings => '语言';

  @override
  String get translateSettings => '翻译';

  @override
  String get browseSettings => '浏览设置';

  @override
  String get navigationSettings => '导航与布局';

  @override
  String get settingsBrowseHint => '本地屏蔽、图片画质';

  @override
  String get settingsNavigationHint => '排行分类';

  @override
  String get downloadSettings => '下载设置';

  @override
  String get historySettings => '历史记录';

  @override
  String get historyRecordLocal => '记录本地浏览历史';

  @override
  String get historyRecordPixiv => '记录到 Pixiv 浏览历史';

  @override
  String get historyEmpty => '暂无浏览历史';

  @override
  String historyEmptyRecordingOff(String setting) {
    return '「$setting」已关闭';
  }

  @override
  String get historyTurnOnRecording => '开启记录';

  @override
  String get historyLoadFailed => '历史记录加载失败';

  @override
  String get historyDelete => '删除历史记录';

  @override
  String get historyDeleteAll => '删除全部历史记录';

  @override
  String get historyDeleteHint => '删除后将不可恢复';

  @override
  String get historySearchHint => '搜索标题、画师、标签或 ID';

  @override
  String get historyFilterAll => '全部';

  @override
  String get historyFilterEmpty => '没有匹配的历史记录';

  @override
  String get historyClearFilter => '清除筛选';

  @override
  String get downloaderSettings => '下载任务';

  @override
  String get aboutSettings => '关于';

  @override
  String get signedOut => '未登录';

  @override
  String get currentAccount => '当前账号';

  @override
  String get accountId => '账号 ID';

  @override
  String get reauthRequired => '需要重新登录';

  @override
  String get accountProfile => '个人资料';

  @override
  String get accountReadFailed => '读取账号状态失败';

  @override
  String get dismiss => '知道了';

  @override
  String get profileEditTitle => '编辑个人资料';

  @override
  String get profileEditLoadFailed => '个人资料加载失败';

  @override
  String get profileEditUnavailable => '暂时无法编辑资料，请重新登录后再试';

  @override
  String get profileEditNoChanges => '资料没有改动';

  @override
  String get profileEditSaveFailed => '保存个人资料失败，请稍后重试';

  @override
  String get profileEditConfirmed => '资料已确认并同步。';

  @override
  String get profileEditDisplayName => '昵称';

  @override
  String get profileEditComment => '自我介绍';

  @override
  String get profileEditWebpage => '网页';

  @override
  String get profileEditAvatar => '头像';

  @override
  String get profileEditBackground => '背景图';

  @override
  String get profileEditFieldUnsupported => '暂不支持编辑这一项';

  @override
  String get profileEditImageChoose => '选择一张受支持的图片';

  @override
  String get profileEditImageFailed => '图片处理失败';

  @override
  String get profileEditChooseImage => '选择图片';

  @override
  String get profileChangeAvatar => '更换头像';

  @override
  String get profileChangeBackground => '更换背景图';

  @override
  String get profileEditSave => '保存资料';

  @override
  String get profileEditLeaveTitle => '放弃未保存的修改？';

  @override
  String get profileEditLeaveDetail => '当前修改尚未提交，离开后会丢失。';

  @override
  String get profileEditLeaveConfirm => '放弃修改';

  @override
  String get accountManagement => '账号管理';

  @override
  String get addAccount => '添加账号';

  @override
  String get accountSwitching => '正在切换…';

  @override
  String get removeAccount => '移除账号';

  @override
  String get removeAccountConfirm => '确定移除这个账号？';

  @override
  String get noAccounts => '暂无账号';

  @override
  String get profileReadOnly => '这里显示当前账号的已保存资料。完整资料编辑由个人资料模块提供。';

  @override
  String get serverDisplaySettings => '账号显示设置';

  @override
  String get accountSignedIn => '已登录账号';

  @override
  String get serverShowAi => '显示 AI 生成作品';

  @override
  String get serverRestrictedMode => '受限模式';

  @override
  String get serverDisplayLoadFailed => '服务端设置读取失败';

  @override
  String get serverDisplayWriteFailed => '服务端设置保存失败';

  @override
  String get backupSettings => '备份与导入';

  @override
  String get backupHint => '设置、屏蔽列表、浏览历史';

  @override
  String get backupExport => '导出备份';

  @override
  String backupExported(String name) {
    return '已导出 $name';
  }

  @override
  String get backupExportFailed => '导出失败';

  @override
  String get backupImport => '导入备份';

  @override
  String get backupImportInvalid => '备份文件无效';

  @override
  String get backupImportFailed => '导入失败';

  @override
  String importFileTooLarge(int limitMb) {
    return '文件超过 $limitMb MB';
  }

  @override
  String get backupImportStrategyTitle => '选择导入方式';

  @override
  String backupImportPrompt(
    int tags,
    int users,
    int works,
    int history,
    String account,
  ) {
    return '文件包含 $tags 个屏蔽标签、$users 个屏蔽用户、$works 条作品屏蔽、$history 条历史。\n导出账号：$account';
  }

  @override
  String get backupImportOverwriteNote =>
      '覆盖会先清空当前账号的本地历史，并以备份文件替换全部本地屏蔽列表（标签、用户、作品）与设置。';

  @override
  String get backupMerge => '合并';

  @override
  String get backupOverwrite => '覆盖';

  @override
  String get backupMergeHint => '保留现有数据，添加文件内容';

  @override
  String get backupOverwriteHint => '以文件内容替换本地数据';

  @override
  String backupImportMergeConfirmTitle(
    int tags,
    int users,
    int works,
    int history,
  ) {
    return '将添加 $tags 个屏蔽标签、$users 个屏蔽用户、$works 个屏蔽作品和 $history 条历史记录';
  }

  @override
  String get backupImportOverwriteConfirmTitle => '将清空本地历史，屏蔽列表与设置以文件为准';

  @override
  String backupImportDone(int tags, int users, int works, int history) {
    return '导入完成：$tags 项标签屏蔽变更、$users 项用户屏蔽变更、$works 项作品屏蔽变更、$history 条历史';
  }

  @override
  String get imageSource => '图片源';

  @override
  String get imageSourceNormal => '官方源';

  @override
  String get imageSourcePixivCat => 'pixiv.cat 镜像';

  @override
  String get imageSourcePixivRe => 'pixiv.re 镜像';

  @override
  String get imageSourcePixivNl => 'pixiv.nl 镜像';

  @override
  String get imageSourceCustom => '自定义反代';

  @override
  String get imageSourceCustomHint =>
      'https://host[/path]，例如 https://i.pixiv.cat';

  @override
  String get imageSourceCustomUnset => '未配置';

  @override
  String get imageSourceCustomInvalid => '无效自定义源：需 https、域名且仅支持 443 端口';

  @override
  String get imageSourceApplyAndTest => '应用并测试';

  @override
  String imageSourceTestOk(String code) {
    return '镜像可达（HTTP $code）';
  }

  @override
  String get imageSourceTestFailed => '镜像连通性测试失败';

  @override
  String get imageSourceUnreachableMainland => '大陆网络通常不可达';

  @override
  String get imageSourceAuto => '自动（默认，按当前网络测速选源）';

  @override
  String imageSourceAutoWinner(String host) {
    return '当前：$host';
  }

  @override
  String get imageSourceAutoPending => '尚未测速，暂按直连';

  @override
  String get previewQuality => '预览质量';

  @override
  String get viewQuality => '查看质量';

  @override
  String get detailQuality => '详情质量';

  @override
  String get novelImageQuality => '小说插图质量';

  @override
  String get feedDensity => '网格密度';

  @override
  String get feedDensityCompact => '紧凑';

  @override
  String get feedDensityStandard => '标准';

  @override
  String get feedDensityComfortable => '宽松';

  @override
  String get desktopDetailMode => '桌面端详情样式';

  @override
  String get desktopDetailModeModal => '大图弹窗';

  @override
  String get desktopDetailModeInspector => '侧栏预览';

  @override
  String get qualityMedium => '中图';

  @override
  String get qualityLarge => '大图';

  @override
  String get qualityOriginal => '原图';

  @override
  String get scaleQuality => '查看质量（原图）';

  @override
  String get blockR18 => '本地屏蔽 R-18 作品';

  @override
  String get blockAI => '本地屏蔽 AI 作品';

  @override
  String get hideMuted => '直接隐藏被屏蔽的作品';

  @override
  String get hideMutedHint => '关闭后，被屏蔽的作品以模糊卡片显示，点按可临时查看';

  @override
  String get mutedContent => '已屏蔽';

  @override
  String get mutedItemsSettings => '屏蔽管理';

  @override
  String get mutedTagsSection => '屏蔽标签';

  @override
  String get mutedUsersSection => '屏蔽用户';

  @override
  String get mutedWorksSection => '屏蔽作品';

  @override
  String get mutedEmpty => '暂无屏蔽条目';

  @override
  String get muteTagInputHint => '输入要屏蔽的标签';

  @override
  String get muteWork => '屏蔽此作品';

  @override
  String get unmuteWork => '解除屏蔽此作品';

  @override
  String get muteAuthor => '屏蔽作者';

  @override
  String get unmuteAuthor => '解除屏蔽作者';

  @override
  String get unmuteTag => '解除屏蔽';

  @override
  String get muteFailed => '屏蔽操作失败';

  @override
  String get reduceMotion => '减少动态效果';

  @override
  String get reduceMotionHint => '关闭页面转场、列表进场与按压反馈等装饰性动画';

  @override
  String get pressFeedback => '按压反馈';

  @override
  String get pressFeedbackHint => '按下卡片时轻微缩小';

  @override
  String get animationSpeed => '动画速度';

  @override
  String get animationSpeedFast => '快';

  @override
  String get animationSpeedNormal => '标准';

  @override
  String get animationSpeedSlow => '慢';

  @override
  String get motionSettings => '动效与触感';

  @override
  String get motionAnimation => '动画';

  @override
  String get motionHaptics => '触感';

  @override
  String get maxDownloadCount => '最大并行下载数';

  @override
  String get namingRule => '文件命名规则';

  @override
  String get namingRuleHint => '留空使用默认命名';

  @override
  String get saveFolder => '保存目录';

  @override
  String get saveLocation => '保存位置';

  @override
  String get saveLocationAlbum => '相册';

  @override
  String get saveLocationPixivAlbum => 'Parfait 相册（默认）';

  @override
  String get saveLocationCustomAlbum => '自定义相册名称';

  @override
  String get saveLocationCustomAlbumHint => '仅字母、数字、中文与下划线';

  @override
  String get saveLocationAlbumInvalid => '相册名称无效';

  @override
  String get saveLocationSafFolder => '文件夹（系统目录选择）';

  @override
  String get safStorageInternal => '内部存储';

  @override
  String safStorageSdCard(String volume) {
    return 'SD 卡（$volume）';
  }

  @override
  String get saveLocationUriCopied => '已复制目录地址';

  @override
  String get saveLocationDesktopFolder => '默认文件夹';

  @override
  String get saveLocationDesktopDefaultFolder => 'Parfait 文件夹（默认）';

  @override
  String get saveLocationDesktopCustomSubfolder => '自定义子文件夹名称';

  @override
  String get saveLocationDesktopCustomFolder => '自定义文件夹';

  @override
  String get saveLocationMacosBookmarkLabel => '已授权文件夹';

  @override
  String get saveLocationPathCopied => '已复制目录路径';

  @override
  String get namingPreset => '文件命名预设';

  @override
  String get downloadGroupTasks => '任务';

  @override
  String get downloadGroupImages => '图片与相册';

  @override
  String get downloadGroupNovels => '小说';

  @override
  String get namingPresetId => '作品 ID（默认）';

  @override
  String get namingPresetArtistTitleId => '作者 - 标题 - ID';

  @override
  String get namingPresetTitleId => '标题 - ID';

  @override
  String get namingPresetCustom => '自定义模板';

  @override
  String get namingTemplate => '命名模板';

  @override
  String namingTemplateHint(
    String artist,
    String title,
    String id,
    String page,
    String ext,
  ) {
    return '${artist}_${title}_${id}_p$page.$ext';
  }

  @override
  String get namingTemplateInvalid => '模板包含不支持的变量或非法字符';

  @override
  String get namingPreview => '预览';

  @override
  String get namingVarArtist => '作者名';

  @override
  String get namingVarTitle => '标题';

  @override
  String get namingVarId => '作品 ID';

  @override
  String get namingVarAuthorId => '作者 ID';

  @override
  String get namingVarPage => '页码（从 0 开始）';

  @override
  String get namingVarPage1 => '页码（从 1 开始）';

  @override
  String get namingVarPages => '总页数';

  @override
  String get namingVarExt => '扩展名';

  @override
  String get namingVarW => '宽度';

  @override
  String get namingVarH => '高度';

  @override
  String get namingVarDate => '日期';

  @override
  String get namingVarCreated => '日期和时间';

  @override
  String get namingVarSeries => '系列名';

  @override
  String get namingVarSeriesOrder => '系列内序号';

  @override
  String get namingVarChapters => '系列总话数';

  @override
  String get namingSampleArtist => '作者名';

  @override
  String get namingSampleTitle => '作品标题';

  @override
  String get namingSampleSeries => '系列名';

  @override
  String get notConfigured => '未配置';

  @override
  String get translateProvider => '翻译服务';

  @override
  String get translateGoogle => 'Google Translate';

  @override
  String get translateDisabled => '关闭';

  @override
  String get translateBaidu => '百度翻译';

  @override
  String get translateLlm => '自定义 LLM（OpenAI 兼容）';

  @override
  String get translateIndex => 'Index Translate';

  @override
  String get translateIndexModel => 'Index Translate 模型';

  @override
  String get translateIndexModel2B => '2B';

  @override
  String get translateIndexModel9B => '9B';

  @override
  String get translateIndexModel35B => '35B-A3B';

  @override
  String get translateIndexThinking => '启用思考模式';

  @override
  String get translateIndexThinkingHint => '允许模型先思考再输出译文，耗时可能更长';

  @override
  String get translateBaiduCredential => '百度 AppID / 密钥';

  @override
  String get translateLlmCredential => 'LLM 接口与密钥';

  @override
  String get translateBaiduAppId => 'AppID';

  @override
  String get translateBaiduSecret => '密钥';

  @override
  String get translateLlmBaseUrl => '接口地址（HTTPS）';

  @override
  String get translateLlmApiKey => 'API Key';

  @override
  String get translateLlmModel => '模型名';

  @override
  String get translateLlmModelOptional => '可选';

  @override
  String get translateCredentialsSave => '保存到安全存储';

  @override
  String get translateCredentialsClear => '清除凭据';

  @override
  String get translateCredentialsClearConfirm => '将删除安全存储中的凭据；翻译前需要重新输入。';

  @override
  String get translateCredentialsSaved => '已保存到安全存储';

  @override
  String get translateCredentialsCleared => '凭据已清除';

  @override
  String get translateCredentialsStoreError => '安全存储操作失败';

  @override
  String get translateCredentialsInvalid => '输入不完整或接口地址不是 HTTPS';

  @override
  String get downloadTasksEmpty => '暂无下载任务';

  @override
  String get downloadQueued => '排队中';

  @override
  String get downloadRunning => '下载中';

  @override
  String get downloadCanceling => '取消中';

  @override
  String get downloadSucceeded => '已完成';

  @override
  String get downloadFailed => '失败';

  @override
  String get downloadCanceled => '已取消';

  @override
  String get retryDownload => '重试';

  @override
  String get cancelDownload => '取消';

  @override
  String get downloadPaused => '已暂停';

  @override
  String get pauseDownload => '暂停';

  @override
  String get downloadProcessing => '处理中';

  @override
  String get downloadViewResult => '查看';

  @override
  String get downloadRemoveRecord => '移除';

  @override
  String get downloadOpenWork => '打开作品';

  @override
  String get downloadClearCompleted => '清除已完成';

  @override
  String get downloadFilterAll => '全部';

  @override
  String get downloadFilterActive => '进行中';

  @override
  String get downloadFilterFailed => '失败';

  @override
  String get downloadFilterCompleted => '已完成';

  @override
  String get downloadRetryAllFailed => '重试全部失败任务';

  @override
  String get downloadFilterEmpty => '当前筛选下暂无任务';

  @override
  String downloadFailedCount(int count) {
    return '$count 项失败';
  }

  @override
  String downloadTasksRemoved(int count) {
    return '已移除 $count 条记录';
  }

  @override
  String downloadBatchCancelConfirm(int count) {
    return '取消选中的 $count 项下载？未完成的进度会被丢弃。';
  }

  @override
  String get resumeDownload => '继续';

  @override
  String downloadGroupTitle(int count) {
    return '批量下载 · $count 项';
  }

  @override
  String downloadGroupProgress(int done, int count) {
    return '已完成 $done/$count';
  }

  @override
  String downloadGroupAuthorTitle(String name) {
    return '$name 的作品';
  }

  @override
  String downloadTaskPageLabel(int page, int total) {
    return '第 $page/$total 页';
  }

  @override
  String get downloadAuthorWorks => '下载全部作品';

  @override
  String get downloadAuthorWorksTitle => '下载作者全部作品';

  @override
  String downloadAuthorEnumerating(int count) {
    return '正在获取作品…已找到 $count 个';
  }

  @override
  String downloadAuthorConfirmBody(int works, int pages) {
    return '将下载该作者的 $works 个作品，共 $pages 页。';
  }

  @override
  String downloadAuthorTruncated(int max) {
    return '作品过多，仅下载前 $max 个。';
  }

  @override
  String get downloadAuthorEmpty => '该作者没有可下载的作品。';

  @override
  String get downloadAuthorFailed => '获取作者作品失败';

  @override
  String get downloadCaption => '同时导出作品简介';

  @override
  String get downloadCaptionHint => '下载插画/漫画时，把标题、作者与简介保存为同名 .txt';

  @override
  String get downloadCaptionAlbumUnsupported => '相册不能存放文本文件；下载位置选「文件夹」时可用';

  @override
  String get aboutVersion => '版本';

  @override
  String get aboutCheckUpdate => '检查更新';

  @override
  String get aboutCheckingUpdate => '正在检查更新…';

  @override
  String get aboutUpdateAvailable => '发现新版本';

  @override
  String get aboutUpdateOpen => '查看';

  @override
  String get aboutExportLogs => '导出日志';

  @override
  String get aboutNoLogs => '暂无日志';

  @override
  String get aboutUpdateNoUpdate => '已是最新版本';

  @override
  String get aboutUpdatePrerelease => '发现预发布版本，当前稳定通道不会安装';

  @override
  String get aboutUpdateDownload => '下载并安装';

  @override
  String get aboutUpdateDownloading => '正在下载并验证…';

  @override
  String get aboutUpdateConfirmTitle => '确认更新';

  @override
  String get aboutUpdateConfirmDetail => '只会安装通过签名、大小、哈希、包名和签名证书校验的 APK。是否继续？';

  @override
  String get aboutUpdatePermission => '需要允许此来源安装应用，然后再次确认安装。';

  @override
  String get aboutUpdateStarted => '已打开系统安装器';

  @override
  String get aboutUpdateStore => '此构建由 F-Droid 管理更新。';

  @override
  String get aboutUpdateUnavailable => '更新检查当前不可用';

  @override
  String get aboutUpdateFailed => '更新检查或安装失败，请稍后重试';

  @override
  String get aboutUpdateOffline => '无法连接更新服务，请检查网络后重试';

  @override
  String get aboutUpdateRateLimited => 'GitHub 限流，请稍后重试';

  @override
  String get aboutUpdateInvalid => '更新清单无效，请向开发者反馈';

  @override
  String get aboutUpdateBusy => '已有更新任务进行中';

  @override
  String get aboutUpdateCanceled => '已取消更新安装';

  @override
  String get aboutUpdateSource => '更新源';

  @override
  String get aboutUpdateSourceAuto => '自动';

  @override
  String get aboutUpdateSourceAutoHint => '优先直连 GitHub，不可达时自动切换内置加速源';

  @override
  String aboutUpdateSourceAutoActive(String source) {
    return '自动（$source）';
  }

  @override
  String get aboutUpdateSourceDirect => '直连 GitHub';

  @override
  String get aboutUpdateSourceCustom => '自定义加速地址';

  @override
  String get aboutUpdateSourceCustomUnset => '未设置';

  @override
  String get aboutUpdateSourceCustomHint =>
      '输入 HTTPS 加速前缀（如 gh-proxy.org 或自建地址）';

  @override
  String get aboutUpdateSourceCustomInvalid => '请输入有效的公开 HTTPS 地址（不含路径参数或本机地址）';

  @override
  String get aboutUpdateSourceNotice => '所有更新清单与安装包均经离线签名和哈希校验，加速源无法篡改安装包。';

  @override
  String get aboutUpdateSourceTest => '测速';

  @override
  String get aboutUpdateSourceTesting => '测速中…';

  @override
  String aboutUpdateSourceReachable(int ms) {
    return '$ms ms';
  }

  @override
  String get aboutUpdateSourceUnreachable => '不可达';

  @override
  String get aboutLicense => '许可证';

  @override
  String get aboutSource => '项目源码';

  @override
  String get aboutLicenseText => '本项目基于 Pixiv Func 公开源码，遵循 GNU AGPL v3.0。';

  @override
  String get aboutAttributionText => '版权所有及维护：Lopution。';

  @override
  String get settingsReadFailed => '读取设置失败';

  @override
  String get settingsWriteFailed => '设置保存失败';

  @override
  String settingsMutedSummary(int count) {
    return '$count 个屏蔽项';
  }

  @override
  String settingsDownloadTasksSummary(int count) {
    return '$count 个活动任务';
  }

  @override
  String get settingsCredentialConfigured => '已配置';

  @override
  String get settingsCredentialNotConfigured => '未配置';

  @override
  String get add => '添加';

  @override
  String get viewerNoImages => '没有可显示的图片';

  @override
  String get detailDownloaded => '已下载';

  @override
  String get downloadAll => '下载全部';

  @override
  String get downloadQueuedMessage => '已加入下载队列';

  @override
  String get downloadAlreadyQueued => '已在下载队列中';

  @override
  String get downloadSubmissionFailed => '下载失败';

  @override
  String get downloadFailurePermission => '缺少存储权限';

  @override
  String get downloadFailureResource => '设备资源不足或文件过大';

  @override
  String get downloadFailureNoSpace => '存储空间不足';

  @override
  String get downloadFailureDestination => '所选文件夹已不可用，请到「保存位置」重新选择';

  @override
  String get downloadFailureOwnership => '任务已失效，需重新下载';

  @override
  String get downloadFailureInterrupted => '应用重启时下载中断，点重试继续';

  @override
  String get ugoiraSaveGif => '保存 GIF';

  @override
  String get ugoiraLoadCanceled => '加载已取消';

  @override
  String get ugoiraLoginRequired => '请先登录后保存 GIF';

  @override
  String get ugoiraSaved => 'GIF 已保存';

  @override
  String get ugoiraSaveCanceled => 'GIF 保存已取消';

  @override
  String get ugoiraSaveFailed => 'GIF 保存失败';

  @override
  String get ugoiraArchiveInvalid => '动图压缩包无效';

  @override
  String get ugoiraFrameCorrupt => '动图帧损坏';

  @override
  String get ugoiraLoadFailed => '动图加载失败';

  @override
  String get homeRecommended => '推荐';

  @override
  String get homeRanking => '排行';

  @override
  String get homeMe => '我的';

  @override
  String get homeExitHint => '再按一次退出';

  @override
  String get bookmarkIllust => '收藏插画';

  @override
  String get bookmarkNovel => '收藏小说';

  @override
  String get bookmarkOperationFailed => '收藏操作失败';

  @override
  String get save => '保存';

  @override
  String get saved => '已保存';

  @override
  String get retry => '重试';

  @override
  String get refresh => '刷新';

  @override
  String get relatedWorks => '相关作品';

  @override
  String get cancel => '取消';

  @override
  String get confirm => '确定';

  @override
  String get continueAction => '继续';

  @override
  String get errorNetwork => '网络连接失败';

  @override
  String get errorTimeout => '连接超时';

  @override
  String get errorLocalNetwork => '连接局域网地址需要「附近设备」权限，请在系统设置中允许';

  @override
  String get errorRateLimited => '请求过于频繁，请稍后重试';

  @override
  String get errorUnauthorized => '需要重新登录';

  @override
  String get errorServer => '服务器错误';

  @override
  String get errorNotFound => '内容不存在或已被删除';

  @override
  String get errorParse => '响应无法解析';

  @override
  String get errorStorage => '存储错误';

  @override
  String get errorUnknown => '未知错误';

  @override
  String get copyDiagnostics => '复制诊断信息';

  @override
  String get diagnosticsCopied => '已复制诊断信息';

  @override
  String errorWithReason(String action, String reason) {
    return '$action：$reason';
  }

  @override
  String labelValue(String label, String value) {
    return '$label：$value';
  }

  @override
  String get rankingDay => '每日';

  @override
  String get rankingDayR18 => '每日 R-18';

  @override
  String get rankingDayMale => '男性';

  @override
  String get rankingDayMaleR18 => '男性 R-18';

  @override
  String get rankingDayFemale => '女性';

  @override
  String get rankingDayFemaleR18 => '女性 R-18';

  @override
  String get rankingWeek => '每周';

  @override
  String get rankingWeekR18 => '每周 R-18';

  @override
  String get rankingWeekOriginal => '原创';

  @override
  String get rankingWeekRookie => '新人';

  @override
  String get rankingAi => 'AI';

  @override
  String get rankingAiR18 => 'AI R-18';

  @override
  String get rankingWeekR18G => 'R-18G';

  @override
  String get rankingMonth => '每月';

  @override
  String get rankingDayManga => '每日漫画';

  @override
  String get rankingWeekManga => '每周漫画';

  @override
  String get rankingMonthManga => '每月漫画';

  @override
  String get rankingWeekRookieManga => '新人漫画';

  @override
  String get rankingDayR18Manga => '每日漫画 R-18';

  @override
  String get rankingWeekR18Manga => '每周漫画 R-18';

  @override
  String get rankingWeekR18GManga => '漫画 R-18G';

  @override
  String get rankingEmpty => '暂无榜单内容';

  @override
  String get rankingPickDate => '选择日期';

  @override
  String rankingDateLabel(String date) {
    return '$date 的排行';
  }

  @override
  String get rankingBackToLatest => '回到最新';

  @override
  String rankingLoadFailed(String mode) {
    return '$mode加载失败';
  }

  @override
  String get rankingLoadMoreFailed => '加载更多失败';

  @override
  String get rankingAllCategories => '全部分类';

  @override
  String get rankingIllust => '插画排行';

  @override
  String get rankingLatest => '最新';

  @override
  String get rankingMyCategories => '我的分类';

  @override
  String get rankingEdit => '编辑';

  @override
  String get rankingEditDone => '完成';

  @override
  String get rankingDragHint => '拖动左侧手柄排序，点击 × 隐藏分类';

  @override
  String get arrangementHidden => '未显示';

  @override
  String get rankingHiddenEmpty => '所有分类都已显示';

  @override
  String get restoreDefault => '恢复默认';

  @override
  String get rankingBlocked => '已在浏览设置中屏蔽';

  @override
  String get rankingMoveToFront => '移到最前';

  @override
  String get rankingMoveEarlier => '前移';

  @override
  String get rankingMoveLater => '后移';

  @override
  String get rankingHideCategory => '隐藏此分类';

  @override
  String get rankingShowCategory => '显示此分类';

  @override
  String get rankingEditCategories => '编辑分类…';

  @override
  String get rankingR18gHint => '需在 pixiv 网页设置中开启 R-18G 显示';

  @override
  String get rankingR18gOpenSettings => '打开 pixiv 设置';

  @override
  String get illustRankingCategories => '插画排行分类';

  @override
  String get novelRankingCategories => '小说排行分类';

  @override
  String get bottomBarItems => '导航栏项目';

  @override
  String get navigationBottomBar => '导航栏';

  @override
  String get navigationRanking => '排行分类';

  @override
  String get bottomBarMeLocked => '设置在这里，始终显示';

  @override
  String get homeStartPage => '启动页';

  @override
  String get interfaceForm => '界面形态';

  @override
  String get interfaceFormAuto => '自动';

  @override
  String get interfaceFormTouch => '触控大屏';

  @override
  String get interfaceFormPc => 'PC';

  @override
  String get railExpand => '展开侧栏';

  @override
  String get railCollapse => '收起侧栏';

  @override
  String get railBookmarks => '收藏';

  @override
  String get railDownloads => '下载';

  @override
  String get homeStartFirstVisible => '导航栏第一项';

  @override
  String get homeStartLastUsed => '上次停留的页';

  @override
  String shownOfTotal(int shown, int total) {
    return '显示 $shown 个，共 $total 个';
  }

  @override
  String get profileBookmarked => '收藏';

  @override
  String get profileFollowing => '关注';

  @override
  String get profileFans => '粉丝';

  @override
  String get profileMyPixiv => '好P友';

  @override
  String profileWorksTotal(String count) {
    return '共 $count 件';
  }

  @override
  String get profileTagFilterAll => '标签：全部';

  @override
  String profileTagFilter(String tag) {
    return '标签：$tag';
  }

  @override
  String get profileTagAny => '全部';

  @override
  String get profileTagMore => '更多标签…';

  @override
  String get profileAbout => '关于';

  @override
  String get profileIllust => '插画';

  @override
  String get profileManga => '漫画';

  @override
  String get profileNovel => '小说';

  @override
  String get searchTitle => '搜索';

  @override
  String get searchHint => '搜索作品、用户或标签';

  @override
  String get searchBarHint => '搜索';

  @override
  String get searchReverseImage => '反向搜图';

  @override
  String get searchTrending => '热门标签';

  @override
  String get searchNoTrending => '暂无热门标签';

  @override
  String get searchTrendingFailed => '热门标签加载失败';

  @override
  String get searchIllustManga => '插画 & 漫画';

  @override
  String get searchNovel => '小说';

  @override
  String get searchUser => '用户';

  @override
  String get searchCancel => '取消';

  @override
  String get searchClear => '清除';

  @override
  String get searchUserFiltersUnavailable => '用户搜索没有筛选';

  @override
  String get contentLoading => '正在加载';

  @override
  String get searchLoading => '正在搜索';

  @override
  String get searchNoResults => '暂无搜索结果';

  @override
  String get searchLoadFailed => '搜索失败';

  @override
  String get searchLoadMoreFailed => '加载更多搜索结果失败';

  @override
  String get searchRetry => '重试';

  @override
  String get searchRefreshFailed => '刷新失败';

  @override
  String get searchInputEmpty => '请输入搜索内容';

  @override
  String get searchReversePick => '选择图片';

  @override
  String get searchReversePreparing => '正在准备图片…';

  @override
  String get searchReverseSearching => '正在搜索…';

  @override
  String get searchReverseCancel => '取消';

  @override
  String get searchReverseUse => '开始反向搜图';

  @override
  String get searchReverseRetry => '重新选择';

  @override
  String get searchReverseReady => '图片已准备好';

  @override
  String get searchReverseNoResults => '没有找到匹配结果';

  @override
  String get searchReverseIntentFailed => '分享的图片无法使用';

  @override
  String get searchReverseOpenFailed => '无法打开来源链接';

  @override
  String get searchReverseRateLimited => '搜索过于频繁，请稍后再试';

  @override
  String searchReverseRateLimitedWait(int seconds) {
    return '约 $seconds 秒后可重试';
  }

  @override
  String get searchReverseDailyLimit => '今日匿名搜索额度已用完，明天再试';

  @override
  String searchReverseChallenge(String engine) {
    return '$engine 要求人机验证；可以在网页中完成验证后搜索';
  }

  @override
  String get searchReversePageLoadFailed => '结果页加载失败';

  @override
  String get searchReverseUploadTapHint => '点按页面中的上传按钮开始搜索，已选图片会自动填入。';

  @override
  String get searchReverseUploadPickHint => '请在页面的文件选择框中重新选择同一张图片。';

  @override
  String get searchReverseRetrySameEngine => '重试当前引擎';

  @override
  String get searchReverseEngineUnsupported => '当前图片不满足该引擎的输入限制';

  @override
  String get searchReverseIntro => '选择图片后将上传到所选引擎进行反向检索；结果页在应用内打开。';

  @override
  String get searchReverseFailed => '搜索失败';

  @override
  String get searchReverseDone => '已完成';

  @override
  String get searchReverseEngineSwitch => '切换引擎';

  @override
  String searchReverseEngineUnavailable(String engine) {
    return '$engine 暂时无法使用';
  }

  @override
  String get searchReverseNetwork => '网络连接失败，请检查网络后重试';

  @override
  String searchReverseBadResponse(String engine) {
    return '$engine 返回了无法识别的页面';
  }

  @override
  String get searchReverseStopped => '搜索已停止';

  @override
  String get searchReverseImageFormat => '不支持这种图片格式，请选择 PNG、JPEG、GIF 或 WebP';

  @override
  String get searchReverseImageTooLarge => '图片太大，无法处理';

  @override
  String get searchReverseImagePermission => '没有读取这张图片的权限，请重新选择';

  @override
  String get searchReverseImageUnreadable => '无法读取这张图片，请重新选择';

  @override
  String get searchReverseCleanupFailed => '临时图片清理失败';

  @override
  String get searchReversePickerUnavailable => '此设备无法选择图片';

  @override
  String get searchReverseOpenInBrowser => '在网页中搜索';

  @override
  String searchReverseTryEngine(String engine) {
    return '换用 $engine 搜索';
  }

  @override
  String get searchReverseAllEnginesTried => '所有引擎都没有找到匹配结果';

  @override
  String get searchFilters => '筛选';

  @override
  String searchFiltersActive(int count) {
    return '筛选（已启用 $count 项）';
  }

  @override
  String get searchReset => '重置';

  @override
  String get searchApply => '应用';

  @override
  String get searchTarget => '搜索范围';

  @override
  String get searchPartialTags => '标签部分匹配';

  @override
  String get searchExactTags => '标签完全匹配';

  @override
  String get searchTitleCaption => '标题和简介';

  @override
  String get searchTargetText => '正文';

  @override
  String get searchTargetKeyword => '关键词';

  @override
  String get searchSort => '排序';

  @override
  String get searchDateDesc => '最新发布';

  @override
  String get searchDateAsc => '最早发布';

  @override
  String get searchPopularDesc => '热门排序';

  @override
  String get searchPopularMaleDesc => '男性向人气';

  @override
  String get searchPopularFemaleDesc => '女性向人气';

  @override
  String get searchAiSection => 'AI 作品';

  @override
  String get searchAiAll => '全部';

  @override
  String get searchAiExclude => '排除 AI';

  @override
  String get searchAiOnly => '仅 AI';

  @override
  String get searchBookmarkSection => '收藏数';

  @override
  String get searchMin => '最小';

  @override
  String get searchMax => '最大';

  @override
  String get searchRatioSection => '纵横比';

  @override
  String get searchRatioAny => '不限';

  @override
  String get searchRatioLandscape => '横向';

  @override
  String get searchRatioPortrait => '纵向';

  @override
  String get searchRatioSquare => '方形';

  @override
  String get searchContentSection => '作品类别';

  @override
  String get searchContentAll => '插画·漫画·动图';

  @override
  String get searchContentIllustUgoira => '插画·动图';

  @override
  String get searchContentIllust => '仅插画';

  @override
  String get searchContentUgoira => '仅动图';

  @override
  String get searchContentManga => '仅漫画';

  @override
  String get searchResolutionSection => '分辨率';

  @override
  String get searchWidth => '宽';

  @override
  String get searchHeight => '高';

  @override
  String get searchTextLength => '正文长度';

  @override
  String get searchChars => '字数';

  @override
  String get searchOriginalOnly => '仅原创';

  @override
  String get searchSetDefault => '设为默认';

  @override
  String searchRangeAtLeast(String label, String value) {
    return '$label $value 以上';
  }

  @override
  String searchRangeAtMost(String label, String value) {
    return '$label $value 以下';
  }

  @override
  String searchRangeBetween(String label, String min, String max) {
    return '$label $min–$max';
  }

  @override
  String searchDateFrom(String date) {
    return '$date 起';
  }

  @override
  String searchDateUntil(String date) {
    return '截至 $date';
  }

  @override
  String searchDateBetween(String start, String end) {
    return '$start – $end';
  }

  @override
  String get searchDuration => '发布时间';

  @override
  String get searchAllTime => '不限时间';

  @override
  String get searchWithinDay => '一天内';

  @override
  String get searchWithinWeek => '一周内';

  @override
  String get searchWithinMonth => '一个月内';

  @override
  String get searchStartDate => '开始日期';

  @override
  String get searchEndDate => '结束日期';

  @override
  String get searchInvalidDateRange => '开始日期不能晚于结束日期';

  @override
  String get searchInvalidBoundRange => '最小值不能大于最大值';

  @override
  String get searchPopularPreviewHint => '未开通会员，热门排序将使用人气预览结果';

  @override
  String get searchNoSuggestions => '没有匹配建议';

  @override
  String get searchSuggestionFill => '填入搜索框';

  @override
  String get searchSuggestionSearch => '立即搜索';

  @override
  String get searchHistoryTitle => '搜索历史';

  @override
  String get searchHistoryClear => '清除全部';

  @override
  String get searchHistoryClearConfirm => '清除全部搜索历史？';

  @override
  String get searchHistoryRemoved => '已从搜索历史中删除';

  @override
  String get searchHistoryRemove => '从搜索历史中删除';

  @override
  String searchOpenIllust(int id) {
    return '打开插画/漫画 ID $id';
  }

  @override
  String searchOpenNovel(int id) {
    return '打开小说 ID $id';
  }

  @override
  String searchOpenUser(int id) {
    return '打开用户 ID $id';
  }

  @override
  String get searchModifyQuery => '修改搜索';

  @override
  String get searchResetFilters => '重置筛选';

  @override
  String get illustDetailTitle => '作品详情';

  @override
  String detailMetaCountsSemantics(String views, String bookmarks) {
    return '$views 次浏览，$bookmarks 次收藏';
  }

  @override
  String seriesEpisodeOf(int order, int total) {
    return '第 $order 话 / 共 $total 话';
  }

  @override
  String detailStatsSemantics(String views, String bookmarks, String date) {
    return '$views 次浏览，$bookmarks 次收藏，发布于 $date';
  }

  @override
  String get detailTools => '创作工具';

  @override
  String get detailCollapsePages => '收起';

  @override
  String get detailStatViews => '浏览';

  @override
  String get detailStatBookmarks => '收藏';

  @override
  String get detailSectionCaption => '简介';

  @override
  String detailPageCount(int count) {
    return '$count 页';
  }

  @override
  String get copyArtworkId => '复制作品 ID';

  @override
  String get artworkIdCopied => '已复制作品 ID';

  @override
  String get detailSectionTags => '标签';

  @override
  String get detailViewAll => '查看全部';

  @override
  String get detailSectionAuthorWorks => '作者的其他作品';

  @override
  String get detailAuthorNoOtherWorks => '暂无其他作品';

  @override
  String get detailAuthorWorksLoadFailed => '作者作品加载失败';

  @override
  String get feedContinueLoading => '继续加载';

  @override
  String get feedAllHidden => '已加载的作品都被屏蔽或筛选掉了';

  @override
  String get commentAuthorBadge => '作者';

  @override
  String get commentShowReplies => '查看回复';

  @override
  String novelEntryBookmarks(String count) {
    return '$count 次收藏';
  }

  @override
  String detailExpandPages(int count) {
    return '展开全部 $count 张';
  }

  @override
  String get illustDetailOpenLinkFailed => '无法打开链接';

  @override
  String illustDetailRestricted(int id) {
    return '该作品已被删除或受限（ID: $id）';
  }

  @override
  String get illustDetailNotFound => '作品不存在或已被删除';

  @override
  String get illustDetailLoadFailed => '作品加载失败';

  @override
  String get commentTitle => '评论';

  @override
  String get commentsClosed => '作者已关闭评论';

  @override
  String commentTitleCount(String count) {
    return '评论（$count）';
  }

  @override
  String get commentInput => '添加评论';

  @override
  String get commentReply => '回复';

  @override
  String get commentReplyTo => '回复给';

  @override
  String get commentCancelReply => '取消回复';

  @override
  String get commentSend => '发送';

  @override
  String get commentDelete => '删除评论';

  @override
  String get commentDeleteConfirm => '确定删除这条评论吗？';

  @override
  String get commentDeleteFailed => '删除评论失败';

  @override
  String get commentSendFailed => '发送评论失败';

  @override
  String get commentLoadFailed => '评论加载失败';

  @override
  String get relatedLoadFailed => '相关作品加载失败';

  @override
  String get commentLoadMoreFailed => '加载更多评论失败';

  @override
  String get commentNoResults => '暂无评论';

  @override
  String get commentFirst => '留下第一条评论';

  @override
  String get commentDeletedUser => '已注销用户';

  @override
  String get commentReplies => '回复';

  @override
  String commentViewReplies(int count) {
    return '查看 $count 条回复';
  }

  @override
  String get commentMoreActions => '更多操作';

  @override
  String get translateAction => '翻译';

  @override
  String get translationResult => '翻译结果';

  @override
  String get translationUnavailable => '翻译未开启';

  @override
  String get translationFailed => '翻译失败';

  @override
  String get translationInvalidCredentials => '翻译凭据无效或登录已失效';

  @override
  String get translationRateLimited => '翻译过于频繁或额度已用完';

  @override
  String get translationRejected => '翻译服务拒绝了这段内容';

  @override
  String get translationNotConfigured => '翻译服务还没配置好（缺少凭据或未登录）';

  @override
  String get translationOpenSettings => '去设置';

  @override
  String get translationHide => '收起翻译';

  @override
  String get translationCopied => '已复制译文';

  @override
  String get commentEmoji => '表情';

  @override
  String get commentSending => '发送中';

  @override
  String commentStampLabel(int id) {
    return '贴图 $id';
  }

  @override
  String get commentStamps => '贴图';

  @override
  String get commentPermissionDenied => '只能删除自己的评论';

  @override
  String get newTitle => '新作';

  @override
  String get newFollowing => '关注';

  @override
  String get newEveryone => '大家';

  @override
  String get newMyPixiv => '好P友';

  @override
  String get newNovels => '小说新作';

  @override
  String get recommendedIllust => '插画';

  @override
  String get recommendedManga => '漫画';

  @override
  String get recommendedNovel => '小说';

  @override
  String get recommendedUser => '用户';

  @override
  String get recommendedEmpty => '暂无推荐内容';

  @override
  String get recommendedLoadFailed => '推荐加载失败';

  @override
  String get recommendedLoadMoreFailed => '加载更多失败';

  @override
  String get recommendedEnd => '没有更多了';

  @override
  String get newLoading => '正在加载新作';

  @override
  String get newEmpty => '暂无内容';

  @override
  String get newLoadFailed => '新作加载失败';

  @override
  String get newLoadMoreFailed => '加载更多新作失败';

  @override
  String get newRetry => '重试';

  @override
  String get newRefreshFailed => '刷新失败';

  @override
  String get recommendedRefreshFailed => '刷新失败';

  @override
  String get profileId => '用户 ID';

  @override
  String get profileAccount => '账号';

  @override
  String get profileIntroduction => '简介';

  @override
  String get profileBirthday => '生日';

  @override
  String get profileGender => '性别';

  @override
  String get profileRegion => '地区';

  @override
  String get profileJob => '职业';

  @override
  String get profileWebsite => '主页';

  @override
  String get profileWorkspace => '工作环境';

  @override
  String get profileStats => '统计';

  @override
  String get profileLoading => '正在加载用户资料';

  @override
  String get profileNotFound => '用户不存在或已被删除';

  @override
  String get profileBlocked => '该用户资料不可见';

  @override
  String get profileLoadFailed => '用户资料加载失败';

  @override
  String get profileItemsEmpty => '暂无内容';

  @override
  String get profileLoadMoreFailed => '加载更多失败';

  @override
  String get profileRetry => '重试';

  @override
  String get profileNovelPending => '小说列表将在 Novel Reader 模块接入';

  @override
  String get profileShare => '分享用户';

  @override
  String get profileShareClose => '关闭';

  @override
  String get profileSettings => '设置';

  @override
  String get restrictSelector => '选择公开范围';

  @override
  String get restrictPublic => '公开';

  @override
  String get restrictPrivate => '私密';

  @override
  String get follow => '关注';

  @override
  String get followed => '已关注';

  @override
  String get followPrivately => '私密关注';

  @override
  String get unfollow => '取消关注';

  @override
  String get followPublicAction => '公开关注';

  @override
  String get followSwitchToPrivate => '改为私密关注';

  @override
  String get followSwitchToPublic => '改为公开关注';

  @override
  String get followSwitchVisibility => '切换公开/私密关注';

  @override
  String get followFailed => '关注操作失败';

  @override
  String get userPreviewFollow => '关注';

  @override
  String get novelLoading => '正在加载小说';

  @override
  String get novelNotFound => '小说不存在或已被删除';

  @override
  String get novelRestricted => '该小说受限，无法阅读';

  @override
  String get novelContentUnavailable => '暂时无法获取小说正文';

  @override
  String get novelLoadFailed => '小说加载失败';

  @override
  String get novelLayoutFailed => '小说排版失败';

  @override
  String get novelRetry => '重试';

  @override
  String get novelNoContent => '暂无正文';

  @override
  String get novelWords => '字';

  @override
  String get novelSeries => '系列';

  @override
  String get novelRanking => '小说排行';

  @override
  String get novelSeriesUnavailable => '系列信息暂不可用';

  @override
  String get novelSeriesConcluded => '已完结';

  @override
  String get novelSeriesOriginal => '原创';

  @override
  String get novelSeriesReadLatest => '阅读最新话';

  @override
  String novelSeriesReadLatestEpisode(int n) {
    return '阅读最新第 $n 话';
  }

  @override
  String get novelInfoTitle => '作品信息';

  @override
  String get novelPrevious => '上一篇';

  @override
  String get novelNext => '下一篇';

  @override
  String get novelDecreaseFont => '减小字号';

  @override
  String get novelIncreaseFont => '增大字号';

  @override
  String get novelReadingProgress => '阅读进度';

  @override
  String get novelReaderSettings => '阅读设置';

  @override
  String get novelTranslatePage => '翻译本页';

  @override
  String get novelTranslating => '翻译中';

  @override
  String get novelSettingsSaveFailed => '阅读设置未能保存，仅本次生效';

  @override
  String get novelFontSize => '字号';

  @override
  String get novelLineHeight => '行距';

  @override
  String get novelThemeSystem => '跟随系统';

  @override
  String get novelThemePaper => '纸张';

  @override
  String get novelThemeSepia => '护眼';

  @override
  String get novelThemeNight => '夜间';

  @override
  String get novelPageTurnScroll => '上下滚动';

  @override
  String get novelPageTurnPages => '左右翻页';

  @override
  String novelJumpToPage(int page) {
    return '→ 第 $page 页';
  }

  @override
  String get aboutDisplayRefreshRate => '显示刷新率';

  @override
  String get cardActionDownload => '下载';

  @override
  String get cardActionWatchLater => '稍后再看';

  @override
  String get cardActionRemoveWatchLater => '从稍后再看移除';

  @override
  String get cardActionShare => '分享';

  @override
  String get share => '分享';

  @override
  String get openInBrowser => '在浏览器打开';

  @override
  String get linkCopied => '链接已复制';

  @override
  String get copyLink => '复制链接';

  @override
  String get openLink => '打开链接';

  @override
  String get watchLaterAdded => '已加入稍后再看';

  @override
  String get watchLaterTitle => '稍后再看';

  @override
  String get watchLaterEmpty => '暂无稍后再看的作品';

  @override
  String get watchLaterLoadFailed => '稍后再看加载失败';

  @override
  String get watchLaterSaveFailed => '稍后再看保存失败';

  @override
  String get bookmarkEditTitle => '编辑收藏';

  @override
  String get bookmarkTags => '收藏标签';

  @override
  String get bookmarkTagNewHint => '输入新标签，回车添加';

  @override
  String get bookmarkTagFilterEmpty => '已加载内容中无匹配';

  @override
  String get bookmarkTagFilterHint => '筛选已加载作品';

  @override
  String get bookmarkTagSuggestions => '常用标签';

  @override
  String get bookmarkTagsEmpty => '暂无收藏标签';

  @override
  String get bookmarkTagsLoadFailed => '收藏标签加载失败';

  @override
  String get bookmarkTagsEnd => '已显示全部标签';

  @override
  String get seriesTitle => '系列';

  @override
  String get seriesLoadFailed => '系列加载失败';

  @override
  String get seriesLoadMoreFailed => '加载更多失败';

  @override
  String get seriesEmpty => '该系列暂无作品';

  @override
  String seriesWorksCount(int count) {
    return '共 $count 个作品';
  }

  @override
  String seriesEpisode(int order) {
    return '第 $order 话';
  }

  @override
  String get seriesStartReading => '开始阅读';

  @override
  String seriesContinueEpisode(int n) {
    return '继续第 $n 话';
  }

  @override
  String get seriesContinue => '继续阅读';

  @override
  String get seriesStartFromFirst => '从第 1 话开始';

  @override
  String get seriesPrevious => '上一话';

  @override
  String get seriesNext => '下一话';

  @override
  String get watchlistTitle => '追更';

  @override
  String get watchlistManga => '漫画';

  @override
  String get watchlistNovel => '小说';

  @override
  String get watchlistEmpty => '暂无追更的系列';

  @override
  String get watchlistLoadFailed => '追更列表加载失败';

  @override
  String get watchlistLoadMoreFailed => '加载更多失败';

  @override
  String get watchlistAdd => '追更';

  @override
  String get watchlistRemove => '取消追更';

  @override
  String get watchlistFailed => '追更操作失败';

  @override
  String get watchlistNewContent => '更新';

  @override
  String get localNovelsTitle => '本地小说';

  @override
  String get localNovelsEmpty => '暂无导入的本地小说';

  @override
  String get localNovelsLoadFailed => '本地小说加载失败';

  @override
  String get localNovelsImport => '导入 TXT';

  @override
  String get localNovelsImportFailed => '导入失败';

  @override
  String localNovelsImported(String title) {
    return '已导入「$title」';
  }

  @override
  String get localNovelsImportedLossy => '已导入，但编码无法完全识别，可能包含乱码';

  @override
  String get localNovelsDelete => '删除';

  @override
  String get localNovelsDeleteFailed => '删除本地小说失败';

  @override
  String localNovelsTooManyChars(int limit) {
    return '超过阅读器上限（$limit 字）';
  }

  @override
  String localNovelsTooManyParagraphs(int limit) {
    return '超过阅读器上限（$limit 段）';
  }

  @override
  String localNovelsDeleteConfirm(String title) {
    return '删除「$title」？本地文件会一并删除。';
  }

  @override
  String get novelChapters => '目录';

  @override
  String get novelMarker => '书签';

  @override
  String get novelMarkerAdd => '在此页加书签';

  @override
  String get novelMarkerMove => '移到此页';

  @override
  String get novelMarkerDelete => '删除书签';

  @override
  String get novelMarkerFailed => '书签操作失败';

  @override
  String get novelMarkers => '小说书签';

  @override
  String novelMarkerAtPage(int page) {
    return '书签 · 第 $page 页';
  }

  @override
  String get novelMarkerRestore => '加回书签';

  @override
  String get novelMarkersEmpty => '暂无小说书签';

  @override
  String get novelMarkersLoadFailed => '小说书签加载失败';

  @override
  String get novelIllustration => '插图';

  @override
  String get novelIllustrationUnavailable => '插图已删除或不可见';

  @override
  String get localNovelFileInfo => '文件信息';

  @override
  String localNovelFileEncoding(String encoding) {
    return '编码：$encoding';
  }

  @override
  String localNovelFileImportedAt(String date) {
    return '导入时间 $date';
  }

  @override
  String localNovelsChars(int count) {
    return '$count 字';
  }

  @override
  String localNovelContinue(int percent) {
    return '继续阅读 · $percent%';
  }

  @override
  String get profileSeries => '系列';

  @override
  String get spotlightTitle => '特辑';

  @override
  String get spotlightArticleLoadFailed => '文章加载失败';

  @override
  String get spotlightChallengeVerifying => '正在通过 pixivision 验证…';

  @override
  String get spotlightChallengeManual => 'pixivision 需要人工验证，请完成下方验证';

  @override
  String get spotlightChallengeFailed => 'pixivision 当前需要验证或代理';

  @override
  String get spotlightExternalBrowserHint => '当前设备不支持应用内打开此页面，请在浏览器中查看。';

  @override
  String get spotlightCategoryAll => '全部';

  @override
  String get spotlightCategoryIllust => '插画';

  @override
  String get spotlightCategoryManga => '漫画';

  @override
  String get spotlightLoadFailed => '特辑加载失败';

  @override
  String get spotlightLoadMoreFailed => '特辑加载更多失败';

  @override
  String get spotlightEmpty => '暂无特辑';

  @override
  String get hapticStrength => '触感强度';

  @override
  String get hapticStrengthOff => '关';

  @override
  String get hapticStrengthLight => '轻';

  @override
  String get hapticStrengthStandard => '标准';

  @override
  String get hapticStrengthStrong => '强';

  @override
  String get hapticTierComposition => '本机支持精细振动，强度逐级可调';

  @override
  String get hapticTierPredefined => '本机使用系统预设振动，强度按档位换用不同效果';

  @override
  String get hapticTierSystem => '本机仅支持系统触感，强度不可调';

  @override
  String get hapticTierNone => '本机没有振动器';

  @override
  String get hapticTierUnknown => '无法读取本机的振动能力';

  @override
  String get hapticSystemOff => '系统已关闭触摸振动，应用内触感不会生效';

  @override
  String get downloadSelectPages => '选择要下载的页';

  @override
  String get downloadSelectedPages => '下载选中的页';

  @override
  String get selectAll => '全选';

  @override
  String viewerPageLabel(int page, int total) {
    return '第 $page 页，共 $total 页';
  }

  @override
  String get tagActionSearch => '搜索该标签';

  @override
  String get tagActionCopy => '复制标签名';

  @override
  String get tagActionTranslate => '翻译标签名';

  @override
  String get tagActionCopyTranslation => '复制译文';

  @override
  String get tagActionMute => '屏蔽该标签';

  @override
  String get tagActionUnmute => '解除屏蔽该标签';

  @override
  String get tagActionMuteMode => '批量屏蔽标签';

  @override
  String get tagCopied => '已复制标签';

  @override
  String ugoiraExporting(int percent) {
    return '正在导出 GIF… $percent%';
  }

  @override
  String get viewerFitScreen => '适应屏幕';

  @override
  String get viewerSavePage => '保存当前页';

  @override
  String get viewerJumpToPage => '跳转到页码';

  @override
  String get viewerInfo => '作品信息';

  @override
  String get viewerOpenDetail => '打开详情页';

  @override
  String illustPagesTotal(int count) {
    return '共 $count 页';
  }

  @override
  String get badgeUgoira => '动图';

  @override
  String get badgeAi => 'AI 生成';

  @override
  String rankLabel(int rank) {
    return '第 $rank 名';
  }

  @override
  String get openAuthorProfile => '打开作者主页';

  @override
  String get expandText => '展开';

  @override
  String get collapseText => '收起';

  @override
  String get illustInfoJump => '跳到作品信息区';

  @override
  String get manage => '管理';

  @override
  String selectedCount(int n) {
    return '已选 $n 项';
  }

  @override
  String get undo => '撤销';

  @override
  String get watchLaterRemoved => '已从稍后再看移除';

  @override
  String get followRemoved => '已取消关注';

  @override
  String get muteRemoved => '已解除屏蔽';

  @override
  String get muteAdded => '已屏蔽';

  @override
  String get watchlistOpenContents => '打开目录';

  @override
  String get imageRetry => '重新加载图片';

  @override
  String get imageLoading => '图片加载中';

  @override
  String get timeJustNow => '刚刚';

  @override
  String timeMinutesAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 分钟前',
    );
    return '$_temp0';
  }

  @override
  String timeHoursAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 小时前',
    );
    return '$_temp0';
  }

  @override
  String timeDaysAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 天前',
    );
    return '$_temp0';
  }

  @override
  String get meOpenProfile => '打开个人主页';

  @override
  String get premiumBadge => 'Premium';

  @override
  String get windowMinimize => '最小化';

  @override
  String get windowMaximize => '最大化';

  @override
  String get windowRestore => '还原';

  @override
  String get windowClose => '关闭窗口';

  @override
  String get trayShowWindow => '显示主窗口';

  @override
  String get trayDownloads => '下载任务';

  @override
  String get trayQuit => '退出应用';

  @override
  String get closeToTray => '关闭窗口时最小化到托盘';

  @override
  String get closeToTrayHint => '隐藏主窗口并在系统托盘中保持运行';

  @override
  String get novelSpreadMode => '双页排版';

  @override
  String get novelSpreadOff => '单页';

  @override
  String get novelSpreadAuto => '自动';

  @override
  String get novelSpreadLandscape => '横屏双页';

  @override
  String get novelSpreadAlways => '始终双页';

  @override
  String get novelShowToolbar => '显示工具栏';

  @override
  String get navBack => '后退';

  @override
  String get navForward => '前进';

  @override
  String get commandContentFilter => '内容筛选';

  @override
  String get commandSwitchAccount => '切换账号';

  @override
  String get menuFile => '文件';

  @override
  String get menuView => '视图';

  @override
  String get menuNavigate => '导航';

  @override
  String get menuWindow => '窗口';

  @override
  String get menuPreferences => '偏好设置…';

  @override
  String get menuEnterFullScreen => '进入全屏';

  @override
  String get menuExitFullScreen => '退出全屏';

  @override
  String get viewerPreviousPage => '上一页';

  @override
  String get viewerNextPage => '下一页';

  @override
  String get copyOriginalImage => '复制原图';

  @override
  String get imageCopiedToClipboard => '原图已复制到剪贴板';

  @override
  String get imageCopyFailed => '无法复制原图';

  @override
  String get batchDownloadOriginal => '下载原图';

  @override
  String get batchBookmarkPublic => '公开收藏';

  @override
  String get batchBookmarkPrivate => '私密收藏';

  @override
  String get batchClearSelection => '取消选择';

  @override
  String batchBookmarkEnqueued(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已加入收藏队列（$count 项）',
    );
    return '$_temp0';
  }

  @override
  String get previousArtworkTooltip => '上一作品';

  @override
  String get nextArtworkTooltip => '下一作品';

  @override
  String get batchSelectWork => '选择此作品';

  @override
  String get batchDeselectWork => '取消选择此作品';

  @override
  String get cardActionSelect => '多选';

  @override
  String get viewerZoomIn => '放大（2.5×）';

  @override
  String get ugoiraPreparingExport => '正在准备动图…';

  @override
  String get tagMuteModeDone => '完成';

  @override
  String get downloadOpenFile => '打开文件';

  @override
  String get downloadShowInFolder => '在文件夹中显示';

  @override
  String get downloadFileMissing => '文件已不存在';

  @override
  String get downloadOpenFailed => '无法打开文件';

  @override
  String get reverseImagePasteImage => '粘贴图片';

  @override
  String get reverseImagePasteEmpty => '剪贴板中没有图片';

  @override
  String get reverseImageDropHint => '松开以搜索这张图片';

  @override
  String get localNovelsDropHint => '松开以导入 TXT 小说';

  @override
  String get localNovelsDropUnsupported => '仅支持导入 .txt 文件';

  @override
  String get ugoiraPlay => '播放动图';

  @override
  String get ugoiraPause => '暂停动图';

  @override
  String get ugoiraPlaybackSpeed => '播放倍速';

  @override
  String get loginWebViewStalled => '登录页加载超时，可改用浏览器打开，或粘贴登录链接 / 令牌';

  @override
  String get accountTransferExportToken => '复制 refresh_token';

  @override
  String get accountTransferTokenCopied =>
      '已复制 refresh_token，请尽快粘贴；5 分钟后回到 Parfait 时会自动清除。';

  @override
  String get offlineQueueTitle => '待同步离线操作';

  @override
  String offlineQueuePendingCount(int count) {
    return '$count 项等待同步';
  }

  @override
  String get offlineQueueClear => '清空队列';

  @override
  String get offlineQueueCleared => '已清空待同步操作';

  @override
  String get offlineQueueRetrying => '正在重试离线操作…';

  @override
  String get bookmarkDefaultRestrict => '默认收藏可见性';

  @override
  String get bookmarkAttachWorkTags => '快速收藏自动附带作品标签';

  @override
  String get bookmarkAttachWorkTagsHint => '单击收藏或新建收藏时，自动附带最多 10 个作品标签。';

  @override
  String get bookmarkWorkTags => '作品标签';

  @override
  String get bookmarkTagLimitReached => '最多可添加 10 个标签';

  @override
  String get bookmarkTagUncategorized => '未分类';

  @override
  String get bookmarkRemove => '取消收藏';

  @override
  String get menuHelp => '帮助';

  @override
  String get keyboardShortcutsTitle => '快捷键';

  @override
  String get shortcutsGroupNavigation => '导航';

  @override
  String get shortcutsGroupArtwork => '详情与看图';

  @override
  String get shortcutsGroupNovel => '小说阅读';

  @override
  String get shortcutNavBackForward => '返回 / 前进';

  @override
  String get shortcutNavTabs => '切换首页标签';

  @override
  String get shortcutNavSearch => '搜索';

  @override
  String get shortcutNavRefresh => '刷新';

  @override
  String get shortcutNavSettings => '设置';

  @override
  String get shortcutNavRailOrBookmarks => '切换侧边栏 / 收藏';

  @override
  String get shortcutNavSelectAll => '全选列表';

  @override
  String get shortcutNavShortcuts => '显示快捷键';

  @override
  String get shortcutArtworkBookmark => '收藏 / 编辑标签';

  @override
  String get shortcutArtworkSave => '保存图片';

  @override
  String get shortcutArtworkCopy => '复制原图';

  @override
  String get shortcutArtworkChrome => '显示 / 隐藏工具栏';

  @override
  String get shortcutArtworkInfo => '作品信息';

  @override
  String get shortcutArtworkSwitchWork => '上一篇 / 下一篇作品';

  @override
  String get shortcutArtworkSwitchPage => '上一页 / 下一页';

  @override
  String get shortcutArtworkZoom => '放大 / 缩小 / 适应窗口';

  @override
  String get shortcutNovelToc => '目录与进度';

  @override
  String get shortcutNovelNavigate => '翻页 / 滚动';

  @override
  String get searchBookmarkLocalFilterHint => '按标题或简介搜索时，收藏数仅在已加载的结果中筛选';

  @override
  String get searchExcludeTag => '排除标签';

  @override
  String get searchInsertOr => '插入 OR';

  @override
  String get searchHistoryPin => '置顶';

  @override
  String get searchHistoryUnpin => '取消置顶';

  @override
  String get profileWorkTagPickerTitle => '按标签筛选作品';

  @override
  String get profileWorkTagSearchHint => '搜索标签或输入关键词';

  @override
  String get profileWorkTagClear => '清除筛选';

  @override
  String get profileWorkTagLoadMore => '加载更多';

  @override
  String get downloadSubfolderMode => '子文件夹归类';

  @override
  String get downloadSubfolderNone => '不创建子文件夹';

  @override
  String get downloadSubfolderByArtist => '按作者归类';

  @override
  String get downloadSubfolderByArtistAndSeries => '按作者与系列归类';

  @override
  String get downloadMultiPageSubfolder => '多图作品单独建文件夹';

  @override
  String get downloadMultiPageSubfolderHint => '多页作品单独放进以作品 ID 命名的子文件夹';

  @override
  String get downloadPadPageNumbers => '页码补零对齐';

  @override
  String get downloadPadPageNumbersHint => '按总页数位数补零（如 _p00、_p01），方便按顺序浏览';

  @override
  String get downloadAuthorSubfolderToggle => '放入作者子文件夹';

  @override
  String downloadAuthorConfirmBodyWithUgoira(int works, int pages, int ugoira) {
    return '将加入 $works 篇插画/漫画（共 $pages 页）和 $ugoira 篇动图到下载队列。';
  }

  @override
  String downloadAuthorIncludeUgoira(int count) {
    return '同时下载动图（$count 篇，导出为 GIF）';
  }

  @override
  String downloadAuthorUgoiraOnlyHint(int count) {
    return '这位画师目前只有 $count 篇动图，打开下方开关即可导出为 GIF。';
  }

  @override
  String get novelSaveOffline => '保存到离线书架';

  @override
  String get novelSavedOffline => '已保存到离线书架';

  @override
  String get novelSaveOfflineFailed => '离线保存失败';

  @override
  String get novelExportTxt => '导出 TXT';

  @override
  String get novelExportTxtQueued => '已加入 TXT 下载队列';

  @override
  String get novelExportTxtShared => '已分享 TXT 文件';

  @override
  String get novelExportTxtFailed => '导出 TXT 失败';

  @override
  String get novelExportAndroidFolderRequired => '导出 TXT 需要先选择保存文件夹';

  @override
  String get novelExportPickFolder => '选择文件夹';

  @override
  String get novelExportLocation => '小说保存文件夹';

  @override
  String get novelExportFollowDownload => '未单独指定（默认）';

  @override
  String get novelExportNotSet => '未设置（导出 TXT 时选择）';

  @override
  String novelExportFollowSummary(String location) {
    return '与图片共用（$location）';
  }

  @override
  String get novelExportCustomFolder => '指定文件夹';

  @override
  String get novelSeriesSaveOffline => '离线保存全系列';

  @override
  String get novelSeriesExportTxt => '导出系列 TXT';

  @override
  String get novelSeriesExportMerged => '合并为单个 TXT';

  @override
  String get novelSeriesExportSplit => '按章节分文件导出';

  @override
  String novelSeriesSavedWithSkipped(int saved, int skipped) {
    return '已保存 $saved 话，跳过 $skipped 话无法查看的内容';
  }

  @override
  String novelSeriesExportQueuedWithSkipped(int queued, int skipped) {
    return '已加入 $queued 话导出，跳过 $skipped 话无法查看的内容';
  }

  @override
  String get novelSeriesNoViewableChapters => '这个系列暂时没有可保存的内容';

  @override
  String get openInNewTab => '在新标签页打开';

  @override
  String get workspaceRootTab => '主工作区';

  @override
  String get windowCloseTab => '关闭标签页';

  @override
  String get closeTabTooltip => '关闭标签页';

  @override
  String get shortcutCloseTab => '关闭弹窗或当前标签页';

  @override
  String get shortcutNextTab => '切换工作区标签页';

  @override
  String get themeAccentPalette => '主题色';

  @override
  String get themeColorStyle => '色彩风格';

  @override
  String get themePaletteSakura => '樱粉';

  @override
  String get themePaletteAzure => '蔚蓝';

  @override
  String get themePaletteAmber => '琥珀';

  @override
  String get themePaletteEmerald => '翡翠';

  @override
  String get themePaletteIris => '鸢尾';

  @override
  String get themePaletteMonochrome => '石墨';

  @override
  String get themePaletteCustom => '自定义';

  @override
  String get themeColorStyleVivid => '鲜明';

  @override
  String get themeColorStyleTinted => '浸润';

  @override
  String get themeColorStyleSoft => '柔和';

  @override
  String get themeColorStyleMonochrome => '纯灰';

  @override
  String get backButtonTooltip => '返回';

  @override
  String get closeButtonTooltip => '关闭';

  @override
  String get showMenuTooltip => '显示菜单';

  @override
  String get modalBarrierDismissLabel => '关闭';

  @override
  String get previousMonthTooltip => '上个月';

  @override
  String get nextMonthTooltip => '下个月';

  @override
  String get expandedIconTapHint => '收起';

  @override
  String get collapsedIconTapHint => '展开';

  @override
  String get licensesPageTitle => '开源许可';

  @override
  String licensesPackageDetailText(int count) {
    return '$count 项许可';
  }

  @override
  String tabLabel(int tabIndex, int tabCount) {
    return '第 $tabIndex 个标签页，共 $tabCount 个';
  }

  @override
  String get pageSearchHint => '搜索本页…';

  @override
  String get clearSearchTooltip => '清除搜索';

  @override
  String get themeGlassMaterial => '液态玻璃';

  @override
  String get themeGlassMaterialHint => '仅用于底部悬浮胶囊与浮起操作栏，默认关闭以保持画作高对比度';

  @override
  String get themeGlassNone => '关闭';

  @override
  String get themeGlassStandard => '标准';

  @override
  String get themeGlassUltra => '折射';

  @override
  String get themeTabTransition => '标签切换动效';

  @override
  String get themeTabTransitionSlide => '滑动';

  @override
  String get themeTabTransitionFade => '淡入';

  @override
  String get themeTabTransitionNone => '无';

  @override
  String get themeCustomColorTitle => '自定义主题色';

  @override
  String get themeCustomColorGrid => '色板';

  @override
  String get themeCustomColorSpectrum => '光谱';

  @override
  String get themeCustomColorSliders => '滑块';

  @override
  String get themeCustomColorHexLabel => 'HEX 颜色';

  @override
  String get themeCustomColorReset => '恢复默认';

  @override
  String get themeStudioPreviewLabel => '实时交互预览';

  @override
  String get themeStudioTabGallery => '画廊';

  @override
  String get themeStudioTabSettings => '设置';

  @override
  String get recommendationMode => '推荐排序';

  @override
  String get recommendationModeOfficial => '官方推荐';

  @override
  String get recommendationModePersonalized => '本地个性化';

  @override
  String get recommendationModeOfficialActive => '推荐排序：官方推荐';

  @override
  String get recommendationModePersonalizedActive => '推荐排序：本地个性化';

  @override
  String get recommendationExploration => '探索偏好';

  @override
  String get recommendationExplorationFocused => '更贴近偏好';

  @override
  String get recommendationExplorationBalanced => '均衡';

  @override
  String get recommendationExplorationExplore => '更多探索';

  @override
  String get recommendationProfileSettings => '推荐偏好画像';

  @override
  String get recommendationManagePreferences => '管理推荐偏好';

  @override
  String get cardActionNotInterested => '不感兴趣';

  @override
  String get cardActionUndoNotInterested => '取消不感兴趣';

  @override
  String get notInterestedApplied => '已减少同类推荐';

  @override
  String get notInterestedRemoved => '已恢复推荐';

  @override
  String get notInterestedFailed => '更新推荐偏好失败';

  @override
  String get recommendationProfileTagsSection => '偏好标签';

  @override
  String get recommendationProfileAuthorsSection => '偏好画师';

  @override
  String get recommendationProfileDislikesSection => '不感兴趣';

  @override
  String get recommendationProfileMaintenanceSection => '偏好数据';

  @override
  String get recommendationEmptyTags => '暂无偏好标签，浏览或收藏插画后会自动学习';

  @override
  String get recommendationEmptyAuthors => '暂无偏好画师';

  @override
  String get recommendationEmptyDislikes => '暂无不感兴趣记录';

  @override
  String get recommendationSignedOutHint => '登录账号后即可查看和管理本地推荐偏好';

  @override
  String get recommendationRemove => '移除';

  @override
  String get recommendationRestore => '恢复';

  @override
  String get recommendationTagRemoved => '已移除偏好标签';

  @override
  String get recommendationAuthorRemoved => '已移除偏好画师';

  @override
  String get recommendationDislikeRestored => '已恢复推荐';

  @override
  String get recommendationRebuildProfile => '从本地记录重建画像';

  @override
  String get recommendationRebuildHint => '根据浏览历史和稍后再看重新计算偏好';

  @override
  String get recommendationRebuildDone => '推荐画像已重建';

  @override
  String get recommendationRebuildFailed => '重建推荐画像失败';

  @override
  String get recommendationClearData => '清空推荐数据';

  @override
  String get recommendationClearConfirmTitle => '清空本地推荐数据？';

  @override
  String get recommendationClearConfirmBody =>
      '将删除当前账号的偏好权重、不感兴趣记录与本地缓存，不会影响收藏与浏览历史。';

  @override
  String get recommendationClearDone => '已清空本地推荐数据';

  @override
  String get recommendationClearFailed => '清空推荐数据失败';

  @override
  String get recommendationProfileLoadFailed => '加载推荐画像失败';
}
