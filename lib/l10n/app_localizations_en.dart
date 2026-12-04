// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get networkDohEndpointsInvalid => 'Invalid DoH endpoint list';

  @override
  String get welcome1 => 'Thank you for using Parfait';

  @override
  String get welcome2 => 'Let’s set a few things up';

  @override
  String get start => 'Start';

  @override
  String get selectLanguage => 'Select your language';

  @override
  String get next => 'Next';

  @override
  String get dark => 'Dark';

  @override
  String get light => 'Light';

  @override
  String get system => 'System default';

  @override
  String get loginTitle => 'Register or log in';

  @override
  String get loginProxyNoticeTitle => 'Notice';

  @override
  String get loginProxyNoticeBody =>
      'Due to network restrictions, enable a system or external proxy before signing in or registering. Parfait does not include a built-in proxy.';

  @override
  String get loginProxyNoticeCancel => 'Cancel';

  @override
  String get loginProxyNoticeContinue => 'I have enabled it';

  @override
  String get register => 'Register';

  @override
  String get login => 'Log in';

  @override
  String get loginPageClosed => 'The page was closed. Reopen it to try again.';

  @override
  String get loginCallbackInvalid =>
      'Invalid sign-in link or code. Please try again.';

  @override
  String loginNetworkError(String status) {
    return 'Network error (HTTP $status)';
  }

  @override
  String get loginPageLoadFailed => 'Page failed to load';

  @override
  String get loginWebView2Missing =>
      'Signing in requires the WebView2 Runtime, which was not detected on this system. Install it and reopen this page.';

  @override
  String get loginInstallWebView2 => 'Install WebView2 Runtime';

  @override
  String get loginReload => 'Reload';

  @override
  String get loginRestart => 'Log in again';

  @override
  String get loginFailed => 'Login failed';

  @override
  String get loginExternalTitle => 'Complete sign-in in browser';

  @override
  String get loginExternalDescription =>
      'After signing in to Pixiv in your browser, paste the redirected pixiv:// link or authorization code below.';

  @override
  String get loginCallbackHint =>
      'pixiv://account/login?code=… or authorization code';

  @override
  String get loginPasteCallback => 'Paste sign-in link or code';

  @override
  String get loginCompleteButton => 'Complete sign-in';

  @override
  String get loginBrowserLaunchFailed => 'Could not open the system browser';

  @override
  String get networkCompatibility => 'Pixiv official network compatibility';

  @override
  String get networkCompatibilityHint =>
      'When on, official Pixiv domains are reached through whichever works of direct connections and compatibility connections (encrypted DNS, ECH, no SNI), and the method that succeeded is remembered. Every connection verifies certificates; turn this off to use direct connections only. Other traffic is never proxied.';

  @override
  String get useLoginWithClipboard => 'Log in with clipboard data';

  @override
  String get accountTransferExportTitle => 'Export account credential';

  @override
  String get accountTransferWarning =>
      'The credential sits in the clipboard in plaintext and may be read by other apps; this format provides neither encryption nor sender authentication. Clear the clipboard yourself after pasting.';

  @override
  String get accountTransferSensitiveWarning =>
      'This device cannot mark clipboard entries as sensitive (Android 13+ only), so the credential is not marked as sensitive. Paste it as soon as possible.';

  @override
  String get accountTransferCopied =>
      'Account-transfer data copied. Paste it on the target device soon; it is cleared when you return to Parfait after 5 minutes.';

  @override
  String get accountTransferImported => 'Account transfer succeeded';

  @override
  String get accountTransferClipboardReplaced =>
      'Account imported; the clipboard was replaced, so it was not cleared.';

  @override
  String get accountTransferCorrupt =>
      'Clipboard account data is corrupt or unsupported';

  @override
  String get accountTransferCredentialInvalid =>
      'The account credential is invalid; log in or copy again';

  @override
  String get accountTransferVerificationUnavailable =>
      'Pixiv credential verification is temporarily unavailable';

  @override
  String get accountTransferNoAccount =>
      'There is no signed-in account to copy';

  @override
  String get accountTransferCredentialUnavailable =>
      'The current credential is unavailable; log in again';

  @override
  String get accountTransferClipboardUnavailable =>
      'The clipboard is unavailable';

  @override
  String get accountTransferStorageFailure =>
      'The account-transfer record could not be stored safely';

  @override
  String get loginAgree => 'By logging in, you agree to the';

  @override
  String get userAgreement => 'Parfait User Agreement';

  @override
  String get agreementTitle => 'Parfait User Agreement';

  @override
  String get agreementIntro =>
      'Thank you for using Parfait. By using this app, you confirm that you have read and agree to these terms. Stop using the app if you do not agree.';

  @override
  String get agreementServiceTitle => 'About the service';

  @override
  String get agreementServiceBody =>
      'Parfait is an open-source, unofficial third-party Pixiv client. It is not affiliated with Pixiv Inc. Its source code is published under the AGPL-3.0 license.\n\nThe app provides no content of its own; all works and profiles come from Pixiv.';

  @override
  String get agreementAccountTitle => 'Account and sign-in';

  @override
  String get agreementAccountBody =>
      'You register and sign in on Pixiv\'s official web pages, opened inside the app; the app never reads or stores your password. The credential you receive after signing in is kept in the system\'s secure storage.\n\n\"Export account credential\" puts the credential into the system clipboard in plaintext: on Android 13 and later it is marked as sensitive. Parfait clears it when you return to the app after 5 minutes, which is not guaranteed to happen, so clear the clipboard yourself after pasting. Only use it between your own devices.\n\nWhether using a third-party client complies with Pixiv\'s rules is your own judgement, and any restriction placed on your account as a result is your own responsibility.';

  @override
  String get agreementUsageTitle => 'Acceptable use';

  @override
  String get agreementUsageBody =>
      'Follow the laws where you live and Pixiv\'s Terms of Use. Do not use the app for bulk scraping, automated inflation of views or bookmarks, harassment, or anything else that harms Pixiv or creators.\n\nRestricted content is shown according to your Pixiv account settings; minors must not view restricted content.';

  @override
  String get agreementContentTitle => 'Content and copyright';

  @override
  String get agreementContentBody =>
      'Works, comments, profiles and other content belong to their respective rights holders. Downloads are for personal keeping only; reposting or redistributing requires the rights holder\'s permission.';

  @override
  String get agreementNetworkTitle => 'Network access';

  @override
  String get agreementNetworkBody =>
      'In the default \"Automatic\" network mode, when reaching official Pixiv domains (API, sign-in, web pages, images) the app picks whichever of these connection methods works, remembers the one that succeeded, and prefers it afterwards:\n• an ECH-encrypted handshake through Cloudflare;\n• connecting to addresses resolved over encrypted DNS (Cloudflare and Google by default), with Alibaba DNS queried for the ECH configuration;\n• for images only, connecting without SNI to Pixiv image server addresses that are built in, found over encrypted DNS and checked, or worked before;\n• a plain system connection.\nAll of these verify certificates. Images do not follow the remembered method: for each network the app keeps how fast and how reliably each method loaded them, uses the fastest, and now and then tries another while preloading. On a new network, and whenever Cloudflare\'s usual addresses load images slowly, it also tries a few other Cloudflare addresses with one small image each and keeps those that are faster or reach another Cloudflare data centre. Networks are told apart by the mobile carrier\'s code or by a digest of the Wi-Fi router\'s addresses, kept only on the device.\n\nTo use plain system connections only, choose \"Direct only\" in Settings → Network → Network mode, which turns off every compatibility connection above.\n\nThe image source defaults to \"Auto\": it measures the official image servers against third-party mirrors (i.pixiv.re, i.pixiv.nl, i.pixiv.cat) and uses the fastest. Through a mirror, its operator can see which image addresses you request and your IP address. You can pin the official source in Settings → Network → Image source.\n\nThe app proxies no other traffic, and does not guarantee network availability, API changes or service continuity.';

  @override
  String get agreementThirdPartyTitle => 'Third-party services';

  @override
  String get agreementThirdPartyBody =>
      'These services are contacted only when you use the matching feature:\n• Comment and novel translation (off by default): sends the original text to Google Translate, Baidu Translate, Bilibili Index Translate (public API) or the OpenAI-compatible endpoint you chose;\n• Reverse image search: uploads the image you picked to SauceNAO, iqdb, ascii2d or TinEye, whichever you chose.\n\nThe sign-in pages are served by Pixiv and may load third-party resources Pixiv uses (for example, CAPTCHA checks).\n\nUpdate checks: the app fetches the version manifest on GitHub automatically at most once every 24 hours; the F-Droid build does not check for updates.';

  @override
  String get agreementPrivacyTitle => 'Privacy and local data';

  @override
  String get agreementPrivacyBody =>
      'Settings, caches, browsing history, Watch later and downloaded files are stored on this device. The app has no analytics, ads or crash reporting, and sends none of your data to the developer\'s servers.\n\nCrash logs stay on this device; you decide whether to share them through Me → About → Export logs.\n\nUninstalling the app or clearing its data deletes this content (downloads saved to public folders excepted).';

  @override
  String get agreementDisclaimerTitle => 'Disclaimer';

  @override
  String get agreementDisclaimerBody =>
      'The app is provided as is, without any guarantee that it is error-free or will stay available. To the extent permitted by law, the author is not liable for lost content, failed access or other losses caused by the network, accounts, third-party services or force majeure.';

  @override
  String get agreementUpdatesTitle => 'Changes to this agreement';

  @override
  String get agreementUpdates =>
      'This agreement may change as features or laws change; continuing to use the app after a change means you accept the updated agreement.';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsSearchHint => 'Search settings';

  @override
  String get settingsSearchEmpty => 'No matching settings';

  @override
  String get settingsGroupAppearance => 'Appearance';

  @override
  String get settingsGroupNetwork => 'Network & downloads';

  @override
  String get settingsGroupBrowse => 'Browsing';

  @override
  String get settingsGroupLibrary => 'My content';

  @override
  String get settingsGroupDeveloper => 'Developer';

  @override
  String get developerOptionsUnlocked => 'Developer options unlocked';

  @override
  String developerOptionsCountdown(int count) {
    return '$count more taps to unlock developer options';
  }

  @override
  String get settingsGroupData => 'Data';

  @override
  String get accountSettings => 'Account';

  @override
  String get networkSettings => 'Network';

  @override
  String get networkMode => 'Pixiv official network compatibility';

  @override
  String get networkModeListTitle => 'Network mode';

  @override
  String get networkModeAutomatic => 'Automatic';

  @override
  String get networkModeAutomaticHint =>
      'Picks a working connection automatically.';

  @override
  String get networkModeDirectOnly => 'Direct only';

  @override
  String get networkModeDirectOnlyHint =>
      'System connection only; for networks where direct access works.';

  @override
  String get networkModeCompatPrefer => 'Compatibility-first';

  @override
  String get networkModeCompatPreferHint =>
      'Tries compatibility routes first, direct as fallback; for networks where direct access is blocked.';

  @override
  String get networkEffectiveRoutes => 'Effective routes';

  @override
  String get networkEffectiveRoutesEmpty => 'No route learned yet';

  @override
  String get networkRouteForImages => 'Image loading';

  @override
  String get networkRouteKindDirect => 'Direct';

  @override
  String get networkRouteKindCompat => 'Compat route';

  @override
  String get networkImageRouteOrigin => 'Pixiv origin';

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
    return 'Image loading · about $seconds s per 100 KB · $percent% failed';
  }

  @override
  String get networkImageRouteInUse => 'In use';

  @override
  String get networkThirdParty => 'Third-party reachability';

  @override
  String get networkReachable => 'Reachable';

  @override
  String get networkUnreachable => 'Unreachable';

  @override
  String get networkChecking => 'Checking…';

  @override
  String get networkAdvanced => 'Advanced';

  @override
  String get networkAdvancedReset => 'Restore defaults';

  @override
  String get networkAdvancedResetConfirm =>
      'Resets the DoH endpoints and the ECH front host to their defaults.';

  @override
  String get networkDoh => 'Use DoH for strict fallback';

  @override
  String get networkDohHint =>
      'When enabled, the fallback tier resolves via DoH (default Cloudflare DoH: domain endpoints pinned to static anycast IPs — no poisoned system round trip; custom endpoints resolve their own hostnames); otherwise the system DNS is used.';

  @override
  String get networkDohEndpoints => 'DoH endpoints';

  @override
  String get networkDohEndpointsHint => 'Comma-separated https URLs';

  @override
  String get networkEchFrontHost => 'ECH front host';

  @override
  String get networkEchFrontHostHint =>
      'Domain queried for the HTTPS RR carrying the ECH config (default cloudflare-ech.com)';

  @override
  String get networkEchHostInvalid => 'Invalid front host name';

  @override
  String get networkProbe => 'Layered connectivity probe';

  @override
  String get networkProbeTitle => 'Network probe';

  @override
  String get frameProbeTitle => 'Frame probe';

  @override
  String get frameProbeHint =>
      'Records frame timings while you scroll. You can leave this page, scroll the target screen, then come back to stop and copy the report. Dev/profile builds only.';

  @override
  String get heroAnomalyTitle => 'Hero anomalies';

  @override
  String get heroAnomalyHint =>
      'Image flights that start or land away from their card are logged here, the last 20. Copy them for the developer.';

  @override
  String get heroAnomalyEmpty => 'Nothing logged';

  @override
  String get heroAnomalyRecorded => 'Logged a Hero anomaly';

  @override
  String get heroAnomalyClear => 'Clear log';

  @override
  String get frameProbeStart => 'Start recording';

  @override
  String get frameProbeRecording => 'Recording';

  @override
  String get frameProbeCapHint =>
      'Frame cap reached — the oldest frames are being dropped.';

  @override
  String get frameProbeStop => 'Stop';

  @override
  String get networkProbeRun => 'Run probe';

  @override
  String get networkProbeRunning => 'Probing…';

  @override
  String get networkProbeNotRun => 'Not run yet';

  @override
  String get networkProbeHostFailed => 'Host probe failed';

  @override
  String get networkProbeCopied => 'Report copied';

  @override
  String get networkProbeDnsDiff =>
      'Additional evidence: system DNS and DoH share no public address.';

  @override
  String get networkProbeStepSystemDns => 'System DNS';

  @override
  String get networkProbeStepDoh => 'DoH';

  @override
  String get networkProbeStepTcp => 'TCP';

  @override
  String get networkProbeStepTls => 'TLS';

  @override
  String get networkProbeStepHttp => 'Minimal request';

  @override
  String get networkProbeStepEch => 'ECH';

  @override
  String get networkProbeStepNoSni => 'Empty SNI';

  @override
  String get networkProbeStepOk => 'OK';

  @override
  String get networkProbeStepFailed => 'Failed';

  @override
  String get networkProbeStepSkipped => 'Skipped';

  @override
  String get networkProbeConclusionAllReachable => 'Reachable';

  @override
  String get networkProbeConclusionDnsPolluted => 'DNS polluted';

  @override
  String get networkProbeConclusionSniBlocked => 'SNI blocked';

  @override
  String get networkProbeConclusionEchAvailable => 'Use ECH';

  @override
  String get networkProbeConclusionNoSniAvailable => 'Use empty SNI';

  @override
  String get networkProbeConclusionIpBlackholed => 'IP blackholed';

  @override
  String get networkProbeConclusionAppLayer => 'Application layer';

  @override
  String get networkProbeConclusionInconclusive => 'Inconclusive';

  @override
  String get networkProbeOverview => 'Overview';

  @override
  String get networkProbeWorst => 'Worst';

  @override
  String get networkProbeDetails => 'Details';

  @override
  String get networkProbeAdviceAllReachable =>
      'All hosts reachable — nothing to change.';

  @override
  String get networkProbeAdviceEchAvailable =>
      'ECH works here — Automatic or Compatibility-first mode will use it.';

  @override
  String get networkProbeAdviceNoSniAvailable =>
      'Empty-SNI works here — Compatibility-first mode will use it.';

  @override
  String get networkProbeAdviceSniBlocked =>
      'Real SNI is blocked — try Compatibility-first mode.';

  @override
  String get networkProbeAdviceDnsPolluted =>
      'System DNS is poisoned — keeping DoH on bypasses it.';

  @override
  String get networkProbeAdviceIpBlackholed =>
      'IPs are blackholed — the app cannot bypass this; switch networks.';

  @override
  String get networkProbeAdviceAppLayer =>
      'Transport is fine — the failure is at the app layer; copy the report for feedback.';

  @override
  String get networkProbeAdviceInconclusive =>
      'Inconclusive — try another network or retry later.';

  @override
  String get networkProbeApplyCompat => 'Switch to Compatibility-first';

  @override
  String get networkProbeEnableDoh => 'Turn on DoH';

  @override
  String get copy => 'Copy';

  @override
  String get themeSettings => 'Theme';

  @override
  String get followSystemColors => 'Use system colors';

  @override
  String get followSystemColorsHint =>
      'Take the theme color from your wallpaper or system accent';

  @override
  String get followSystemColorsUnavailable => 'Not available on this system';

  @override
  String get pureBlackDarkMode => 'Pure black dark mode';

  @override
  String get pureBlackDarkModeHint =>
      'Use a pure black background in dark mode for OLED displays';

  @override
  String get floatingBottomBar => 'Floating bottom bar';

  @override
  String get floatingBottomBarHint =>
      'Float the mobile navigation bar as a pill';

  @override
  String get languageSettings => 'Language';

  @override
  String get translateSettings => 'Translate';

  @override
  String get browseSettings => 'Browse settings';

  @override
  String get navigationSettings => 'Navigation & layout';

  @override
  String get settingsBrowseHint => 'Local blocking, image quality';

  @override
  String get settingsNavigationHint => 'Ranking categories';

  @override
  String get downloadSettings => 'Download settings';

  @override
  String get historySettings => 'History';

  @override
  String get historyRecordLocal => 'Record local history';

  @override
  String get historyRecordPixiv => 'Record to Pixiv history';

  @override
  String get historyEmpty => 'No browsing history';

  @override
  String historyEmptyRecordingOff(String setting) {
    return '\"$setting\" is off';
  }

  @override
  String get historyTurnOnRecording => 'Turn on';

  @override
  String get historyLoadFailed => 'Failed to load history';

  @override
  String get historyDelete => 'Delete history';

  @override
  String get historyDeleteAll => 'Delete all history';

  @override
  String get historyDeleteHint => 'Deleted history cannot be recovered.';

  @override
  String get historySearchHint => 'Title, artist, tag, or ID';

  @override
  String get historyFilterAll => 'All';

  @override
  String get historyFilterEmpty => 'No matching history';

  @override
  String get historyClearFilter => 'Clear filters';

  @override
  String get downloaderSettings => 'Download tasks';

  @override
  String get aboutSettings => 'About';

  @override
  String get signedOut => 'Not signed in';

  @override
  String get currentAccount => 'Current account';

  @override
  String get accountId => 'Account ID';

  @override
  String get reauthRequired => 'Re-authentication required';

  @override
  String get accountProfile => 'Profile';

  @override
  String get accountReadFailed => 'Failed to read account state';

  @override
  String get dismiss => 'Dismiss';

  @override
  String get profileEditTitle => 'Edit profile';

  @override
  String get profileEditLoadFailed => 'Failed to load profile';

  @override
  String get profileEditUnavailable =>
      'Profile editing is unavailable right now. Please sign in again and try later.';

  @override
  String get profileEditNoChanges => 'No profile changes to save';

  @override
  String get profileEditSaveFailed =>
      'Couldn\'t save your profile. Please try again.';

  @override
  String get profileEditConfirmed => 'Profile confirmed and synchronized.';

  @override
  String get profileEditDisplayName => 'Display name';

  @override
  String get profileEditComment => 'Bio';

  @override
  String get profileEditWebpage => 'Web page';

  @override
  String get profileEditAvatar => 'Avatar';

  @override
  String get profileEditBackground => 'Background image';

  @override
  String get profileEditFieldUnsupported =>
      'This field cannot be edited right now';

  @override
  String get profileEditImageChoose => 'Choose a supported image';

  @override
  String get profileEditImageFailed => 'Image processing failed';

  @override
  String get profileEditChooseImage => 'Choose image';

  @override
  String get profileChangeAvatar => 'Change avatar';

  @override
  String get profileChangeBackground => 'Change background';

  @override
  String get profileEditSave => 'Save profile';

  @override
  String get profileEditLeaveTitle => 'Discard unsaved changes?';

  @override
  String get profileEditLeaveDetail =>
      'Your changes have not been submitted and will be lost.';

  @override
  String get profileEditLeaveConfirm => 'Discard changes';

  @override
  String get accountManagement => 'Accounts';

  @override
  String get addAccount => 'Add account';

  @override
  String get accountSwitching => 'Switching…';

  @override
  String get removeAccount => 'Remove account';

  @override
  String get removeAccountConfirm => 'Remove this account?';

  @override
  String get noAccounts => 'No accounts';

  @override
  String get profileReadOnly =>
      'This screen shows saved account metadata. Full profile editing belongs to the profile module.';

  @override
  String get serverDisplaySettings => 'Account display settings';

  @override
  String get accountSignedIn => 'Signed-in accounts';

  @override
  String get serverShowAi => 'Show AI-generated works';

  @override
  String get serverRestrictedMode => 'Restricted mode';

  @override
  String get serverDisplayLoadFailed => 'Failed to load server settings';

  @override
  String get serverDisplayWriteFailed => 'Failed to save server setting';

  @override
  String get backupSettings => 'Backup & restore';

  @override
  String get backupHint => 'Settings, mute list, browsing history';

  @override
  String get backupExport => 'Export backup';

  @override
  String backupExported(String name) {
    return 'Exported $name';
  }

  @override
  String get backupExportFailed => 'Export failed';

  @override
  String get backupImport => 'Import backup';

  @override
  String get backupImportInvalid => 'Invalid backup file';

  @override
  String get backupImportFailed => 'Import failed';

  @override
  String importFileTooLarge(int limitMb) {
    return 'The file is larger than $limitMb MB';
  }

  @override
  String get backupImportStrategyTitle => 'Choose how to import';

  @override
  String backupImportPrompt(
    int tags,
    int users,
    int works,
    int history,
    String account,
  ) {
    return 'The file contains $tags muted tags, $users muted users, $works muted works and $history history rows.\nExported by account: $account';
  }

  @override
  String get backupImportOverwriteNote =>
      'Overwrite clears local history for the current account and replaces all local mutes (tags, users, works) and settings with the file.';

  @override
  String get backupMerge => 'Merge';

  @override
  String get backupOverwrite => 'Overwrite';

  @override
  String get backupMergeHint =>
      'Keep existing data and add the file\'s contents';

  @override
  String get backupOverwriteHint =>
      'Replace local data with the file\'s contents';

  @override
  String backupImportMergeConfirmTitle(
    int tags,
    int users,
    int works,
    int history,
  ) {
    return 'Merge will add $tags muted tags, $users muted users, $works muted works and $history history rows';
  }

  @override
  String get backupImportOverwriteConfirmTitle =>
      'Local history will be cleared; mute list and settings will follow the file';

  @override
  String backupImportDone(int tags, int users, int works, int history) {
    return 'Imported: $tags tag-mute changes, $users user-mute changes, $works work-mute changes, $history history rows';
  }

  @override
  String get imageSource => 'Image source';

  @override
  String get imageSourceNormal => 'Official';

  @override
  String get imageSourcePixivCat => 'pixiv.cat mirror';

  @override
  String get imageSourcePixivRe => 'pixiv.re mirror';

  @override
  String get imageSourcePixivNl => 'pixiv.nl mirror';

  @override
  String get imageSourceCustom => 'Custom reverse proxy';

  @override
  String get imageSourceCustomHint =>
      'https://host[/path], e.g. https://i.pixiv.cat';

  @override
  String get imageSourceCustomUnset => 'Not configured';

  @override
  String get imageSourceCustomInvalid =>
      'Invalid source: needs https, a DNS host name and port 443';

  @override
  String get imageSourceApplyAndTest => 'Apply and test';

  @override
  String imageSourceTestOk(String code) {
    return 'Mirror reachable (HTTP $code)';
  }

  @override
  String get imageSourceTestFailed => 'Mirror connectivity test failed';

  @override
  String get imageSourceUnreachableMainland =>
      'Usually unreachable from mainland networks';

  @override
  String get imageSourceAuto => 'Auto (default, measured on this network)';

  @override
  String imageSourceAutoWinner(String host) {
    return 'Current: $host';
  }

  @override
  String get imageSourceAutoPending =>
      'Not measured yet — falls back to direct';

  @override
  String get previewQuality => 'Preview quality';

  @override
  String get viewQuality => 'Viewer quality';

  @override
  String get detailQuality => 'Detail quality';

  @override
  String get novelImageQuality => 'Novel image quality';

  @override
  String get feedDensity => 'Grid density';

  @override
  String get feedDensityCompact => 'Compact';

  @override
  String get feedDensityStandard => 'Standard';

  @override
  String get feedDensityComfortable => 'Comfortable';

  @override
  String get desktopDetailMode => 'Desktop detail view';

  @override
  String get desktopDetailModeModal => 'Stage modal';

  @override
  String get desktopDetailModeInspector => 'Side inspector';

  @override
  String get qualityMedium => 'Medium';

  @override
  String get qualityLarge => 'Large';

  @override
  String get qualityOriginal => 'Original';

  @override
  String get scaleQuality => 'Viewer quality (original)';

  @override
  String get blockR18 => 'Locally block R-18 works';

  @override
  String get blockAI => 'Locally block AI works';

  @override
  String get hideMuted => 'Hide muted works';

  @override
  String get hideMutedHint =>
      'When off, muted works appear as blurred cards; tap once to peek';

  @override
  String get mutedContent => 'Muted';

  @override
  String get mutedItemsSettings => 'Muted items';

  @override
  String get mutedTagsSection => 'Muted tags';

  @override
  String get mutedUsersSection => 'Muted users';

  @override
  String get mutedWorksSection => 'Muted works';

  @override
  String get mutedEmpty => 'Nothing muted yet';

  @override
  String get muteTagInputHint => 'Tag to mute';

  @override
  String get muteWork => 'Mute this work';

  @override
  String get unmuteWork => 'Unmute this work';

  @override
  String get muteAuthor => 'Mute author';

  @override
  String get unmuteAuthor => 'Unmute author';

  @override
  String get unmuteTag => 'Unmute';

  @override
  String get muteFailed => 'Mute operation failed';

  @override
  String get reduceMotion => 'Reduce motion';

  @override
  String get reduceMotionHint =>
      'Turn off decorative animation: page transitions, list entrances and press feedback';

  @override
  String get pressFeedback => 'Press feedback';

  @override
  String get pressFeedbackHint => 'Cards shrink slightly while pressed';

  @override
  String get animationSpeed => 'Animation speed';

  @override
  String get animationSpeedFast => 'Fast';

  @override
  String get animationSpeedNormal => 'Standard';

  @override
  String get animationSpeedSlow => 'Slow';

  @override
  String get motionSettings => 'Motion & haptics';

  @override
  String get motionAnimation => 'Animation';

  @override
  String get motionHaptics => 'Haptics';

  @override
  String get maxDownloadCount => 'Maximum concurrent downloads';

  @override
  String get namingRule => 'File naming rule';

  @override
  String get namingRuleHint => 'Leave empty to use the default name';

  @override
  String get saveFolder => 'Save folder';

  @override
  String get saveLocation => 'Save location';

  @override
  String get saveLocationAlbum => 'Album';

  @override
  String get saveLocationPixivAlbum => 'Parfait album (default)';

  @override
  String get saveLocationCustomAlbum => 'Custom album name';

  @override
  String get saveLocationCustomAlbumHint =>
      'Letters, digits, CJK and underscore only';

  @override
  String get saveLocationAlbumInvalid => 'Invalid album name';

  @override
  String get saveLocationSafFolder => 'Folder (system directory picker)';

  @override
  String get safStorageInternal => 'Internal storage';

  @override
  String safStorageSdCard(String volume) {
    return 'SD card ($volume)';
  }

  @override
  String get saveLocationUriCopied => 'Folder link copied';

  @override
  String get saveLocationDesktopFolder => 'Default folder';

  @override
  String get saveLocationDesktopDefaultFolder => 'Parfait folder (default)';

  @override
  String get saveLocationDesktopCustomSubfolder => 'Custom subfolder name';

  @override
  String get saveLocationDesktopCustomFolder => 'Custom folder';

  @override
  String get saveLocationMacosBookmarkLabel => 'Authorized folder';

  @override
  String get saveLocationPathCopied => 'Folder path copied';

  @override
  String get namingPreset => 'File naming preset';

  @override
  String get downloadGroupTasks => 'Tasks';

  @override
  String get downloadGroupImages => 'Images & album';

  @override
  String get downloadGroupNovels => 'Novels';

  @override
  String get namingPresetId => 'Work ID (default)';

  @override
  String get namingPresetArtistTitleId => 'Artist - title - ID';

  @override
  String get namingPresetTitleId => 'Title - ID';

  @override
  String get namingPresetCustom => 'Custom template';

  @override
  String get namingTemplate => 'Naming template';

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
  String get namingTemplateInvalid =>
      'Template has unsupported variables or illegal characters';

  @override
  String get namingPreview => 'Preview';

  @override
  String get namingVarArtist => 'Artist name';

  @override
  String get namingVarTitle => 'Title';

  @override
  String get namingVarId => 'Work ID';

  @override
  String get namingVarAuthorId => 'Artist ID';

  @override
  String get namingVarPage => 'Page (from 0)';

  @override
  String get namingVarPage1 => 'Page (from 1)';

  @override
  String get namingVarPages => 'Page count';

  @override
  String get namingVarExt => 'Extension';

  @override
  String get namingVarW => 'Width';

  @override
  String get namingVarH => 'Height';

  @override
  String get namingVarDate => 'Date';

  @override
  String get namingVarCreated => 'Date and time';

  @override
  String get namingVarSeries => 'Series name';

  @override
  String get namingVarSeriesOrder => 'Number in series';

  @override
  String get namingVarChapters => 'Episodes in series';

  @override
  String get namingSampleArtist => 'Artist';

  @override
  String get namingSampleTitle => 'Title';

  @override
  String get namingSampleSeries => 'Series';

  @override
  String get notConfigured => 'Not configured';

  @override
  String get translateProvider => 'Translation service';

  @override
  String get translateGoogle => 'Google Translate';

  @override
  String get translateDisabled => 'Disabled';

  @override
  String get translateBaidu => 'Baidu Translate';

  @override
  String get translateLlm => 'Custom LLM (OpenAI-compatible)';

  @override
  String get translateIndex => 'Index Translate';

  @override
  String get translateIndexModel => 'Index Translate model';

  @override
  String get translateIndexModel2B => '2B';

  @override
  String get translateIndexModel9B => '9B';

  @override
  String get translateIndexModel35B => '35B-A3B';

  @override
  String get translateIndexThinking => 'Enable thinking';

  @override
  String get translateIndexThinkingHint =>
      'Lets the model reason before translating; may take longer';

  @override
  String get translateBaiduCredential => 'Baidu AppID / secret';

  @override
  String get translateLlmCredential => 'LLM endpoint & key';

  @override
  String get translateBaiduAppId => 'AppID';

  @override
  String get translateBaiduSecret => 'Secret';

  @override
  String get translateLlmBaseUrl => 'Base URL (HTTPS)';

  @override
  String get translateLlmApiKey => 'API key';

  @override
  String get translateLlmModel => 'Model';

  @override
  String get translateLlmModelOptional => 'Optional';

  @override
  String get translateCredentialsSave => 'Save to secure storage';

  @override
  String get translateCredentialsClear => 'Clear credentials';

  @override
  String get translateCredentialsClearConfirm =>
      'Deletes the stored credentials; they must be entered again before translation works.';

  @override
  String get translateCredentialsSaved => 'Saved to secure storage';

  @override
  String get translateCredentialsCleared => 'Credentials cleared';

  @override
  String get translateCredentialsStoreError =>
      'Secure storage operation failed';

  @override
  String get translateCredentialsInvalid =>
      'Incomplete input or endpoint is not HTTPS';

  @override
  String get downloadTasksEmpty => 'No download tasks';

  @override
  String get downloadQueued => 'Queued';

  @override
  String get downloadRunning => 'Downloading';

  @override
  String get downloadCanceling => 'Canceling';

  @override
  String get downloadSucceeded => 'Completed';

  @override
  String get downloadFailed => 'Failed';

  @override
  String get downloadCanceled => 'Canceled';

  @override
  String get retryDownload => 'Retry';

  @override
  String get cancelDownload => 'Cancel';

  @override
  String get downloadPaused => 'Paused';

  @override
  String get pauseDownload => 'Pause';

  @override
  String get downloadProcessing => 'Processing';

  @override
  String get downloadViewResult => 'View';

  @override
  String get downloadRemoveRecord => 'Remove';

  @override
  String get downloadOpenWork => 'Open the work';

  @override
  String get downloadClearCompleted => 'Clear completed';

  @override
  String get downloadFilterAll => 'All';

  @override
  String get downloadFilterActive => 'In progress';

  @override
  String get downloadFilterFailed => 'Failed';

  @override
  String get downloadFilterCompleted => 'Completed';

  @override
  String get downloadRetryAllFailed => 'Retry all failed';

  @override
  String get downloadFilterEmpty => 'No tasks match this filter';

  @override
  String downloadFailedCount(int count) {
    return '$count failed';
  }

  @override
  String downloadTasksRemoved(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Removed $count tasks',
      one: 'Removed 1 task',
    );
    return '$_temp0';
  }

  @override
  String downloadBatchCancelConfirm(int count) {
    return 'Cancel the $count selected download(s)? Unfinished progress will be discarded.';
  }

  @override
  String get resumeDownload => 'Resume';

  @override
  String downloadGroupTitle(int count) {
    return 'Batch download · $count items';
  }

  @override
  String downloadGroupProgress(int done, int count) {
    return '$done/$count completed';
  }

  @override
  String downloadGroupAuthorTitle(String name) {
    return 'Works by $name';
  }

  @override
  String downloadTaskPageLabel(int page, int total) {
    return 'Page $page/$total';
  }

  @override
  String get downloadAuthorWorks => 'Download all works';

  @override
  String get downloadAuthorWorksTitle => 'Download all author works';

  @override
  String downloadAuthorEnumerating(int count) {
    return 'Getting works… $count found';
  }

  @override
  String downloadAuthorConfirmBody(int works, int pages) {
    return 'Download $works works ($pages pages) by this author.';
  }

  @override
  String downloadAuthorTruncated(int max) {
    return 'Too many works — only the first $max will be downloaded.';
  }

  @override
  String get downloadAuthorEmpty => 'This author has no downloadable works.';

  @override
  String get downloadAuthorFailed => 'Failed to get the author\'s works';

  @override
  String get downloadCaption => 'Export work caption';

  @override
  String get downloadCaptionHint =>
      'Save the title, author and caption as a matching .txt next to downloaded illusts and manga';

  @override
  String get downloadCaptionAlbumUnsupported =>
      'Albums can\'t hold text files; available when downloads go to a folder';

  @override
  String get aboutVersion => 'Version';

  @override
  String get aboutCheckUpdate => 'Check for updates';

  @override
  String get aboutCheckingUpdate => 'Checking for updates…';

  @override
  String get aboutUpdateAvailable => 'Update available';

  @override
  String get aboutUpdateOpen => 'View';

  @override
  String get aboutExportLogs => 'Export logs';

  @override
  String get aboutNoLogs => 'No logs yet';

  @override
  String get aboutUpdateNoUpdate => 'You are up to date';

  @override
  String get aboutUpdatePrerelease =>
      'A prerelease is available; the stable channel will not install it';

  @override
  String get aboutUpdateDownload => 'Download and install';

  @override
  String get aboutUpdateDownloading => 'Downloading and verifying…';

  @override
  String get aboutUpdateConfirmTitle => 'Confirm update';

  @override
  String get aboutUpdateConfirmDetail =>
      'Only an APK passing signature, size, hash, package and certificate checks will be installed. Continue?';

  @override
  String get aboutUpdatePermission =>
      'Allow this source to install apps, then confirm the installation again.';

  @override
  String get aboutUpdateStarted => 'The system installer was opened';

  @override
  String get aboutUpdateStore =>
      'Updates for this build are managed by F-Droid.';

  @override
  String get aboutUpdateUnavailable =>
      'Update checks are currently unavailable';

  @override
  String get aboutUpdateFailed =>
      'The update check or installation failed. Try again later.';

  @override
  String get aboutUpdateOffline =>
      'Could not reach the update server — check the network connection and try again';

  @override
  String get aboutUpdateRateLimited =>
      'GitHub rate limit reached — try again later';

  @override
  String get aboutUpdateInvalid =>
      'The update manifest is invalid — please report this';

  @override
  String get aboutUpdateBusy => 'An update task is already in progress';

  @override
  String get aboutUpdateCanceled => 'The update installation was canceled';

  @override
  String get aboutUpdateSource => 'Update source';

  @override
  String get aboutUpdateSourceAuto => 'Automatic';

  @override
  String get aboutUpdateSourceAutoHint =>
      'Tries GitHub directly first, then falls back to built-in mirrors';

  @override
  String aboutUpdateSourceAutoActive(String source) {
    return 'Automatic ($source)';
  }

  @override
  String get aboutUpdateSourceDirect => 'Direct (GitHub)';

  @override
  String get aboutUpdateSourceCustom => 'Custom mirror';

  @override
  String get aboutUpdateSourceCustomUnset => 'Not set';

  @override
  String get aboutUpdateSourceCustomHint =>
      'Enter an HTTPS mirror prefix (e.g. gh-proxy.org or your own worker)';

  @override
  String get aboutUpdateSourceCustomInvalid =>
      'Enter a valid public HTTPS origin (without query, fragment, or loopback host)';

  @override
  String get aboutUpdateSourceNotice =>
      'Every manifest and APK is verified offline by signature and SHA-256; mirrors cannot tamper with packages.';

  @override
  String get aboutUpdateSourceTest => 'Test';

  @override
  String get aboutUpdateSourceTesting => 'Testing…';

  @override
  String aboutUpdateSourceReachable(int ms) {
    return '$ms ms';
  }

  @override
  String get aboutUpdateSourceUnreachable => 'Unreachable';

  @override
  String get aboutLicense => 'License';

  @override
  String get aboutSource => 'Source code';

  @override
  String get aboutLicenseText =>
      'This project is based on the public Pixiv Func source and follows GNU AGPL v3.0.';

  @override
  String get aboutAttributionText => 'Copyright and maintained by Lopution.';

  @override
  String get settingsReadFailed => 'Failed to read settings';

  @override
  String get settingsWriteFailed => 'Failed to save settings';

  @override
  String settingsMutedSummary(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count muted items',
      one: '1 muted item',
    );
    return '$_temp0';
  }

  @override
  String settingsDownloadTasksSummary(int count) {
    return '$count active tasks';
  }

  @override
  String get settingsCredentialConfigured => 'Configured';

  @override
  String get settingsCredentialNotConfigured => 'Not configured';

  @override
  String get add => 'Add';

  @override
  String get viewerNoImages => 'No images to display';

  @override
  String get detailDownloaded => 'Downloaded';

  @override
  String get downloadAll => 'Download All';

  @override
  String get downloadQueuedMessage => 'Added to the download queue';

  @override
  String get downloadAlreadyQueued => 'Already in the download queue';

  @override
  String get downloadSubmissionFailed => 'Download failed';

  @override
  String get downloadFailurePermission => 'Storage permission missing';

  @override
  String get downloadFailureResource =>
      'Device resources exhausted or the file is too large';

  @override
  String get downloadFailureNoSpace => 'Not enough storage space';

  @override
  String get downloadFailureDestination =>
      'The chosen folder is no longer available. Choose it again under Save location.';

  @override
  String get downloadFailureOwnership =>
      'This task is no longer valid. Download it again.';

  @override
  String get downloadFailureInterrupted =>
      'Interrupted when the app restarted. Tap retry to continue.';

  @override
  String get ugoiraSaveGif => 'Save GIF';

  @override
  String get ugoiraLoadCanceled => 'Loading was canceled';

  @override
  String get ugoiraLoginRequired => 'Sign in before saving the GIF';

  @override
  String get ugoiraSaved => 'GIF saved';

  @override
  String get ugoiraSaveCanceled => 'GIF save canceled';

  @override
  String get ugoiraSaveFailed => 'GIF save failed';

  @override
  String get ugoiraArchiveInvalid => 'The animation archive is invalid';

  @override
  String get ugoiraFrameCorrupt => 'An animation frame is corrupt';

  @override
  String get ugoiraLoadFailed => 'Animation failed to load';

  @override
  String get homeRecommended => 'For you';

  @override
  String get homeRanking => 'Ranking';

  @override
  String get homeMe => 'Me';

  @override
  String get homeExitHint => 'Press back again to exit';

  @override
  String get bookmarkIllust => 'Bookmark illustration';

  @override
  String get bookmarkNovel => 'Bookmark novel';

  @override
  String get bookmarkOperationFailed => 'Bookmark operation failed';

  @override
  String get save => 'Save';

  @override
  String get saved => 'Saved';

  @override
  String get retry => 'Retry';

  @override
  String get refresh => 'Refresh';

  @override
  String get relatedWorks => 'Related works';

  @override
  String get cancel => 'Cancel';

  @override
  String get confirm => 'Confirm';

  @override
  String get continueAction => 'Continue';

  @override
  String get errorNetwork => 'Network connection failed';

  @override
  String get errorTimeout => 'Connection timed out';

  @override
  String get errorLocalNetwork =>
      'Reaching a local network address needs the Nearby devices permission — allow it in system settings';

  @override
  String get errorRateLimited => 'Too many requests — try again later';

  @override
  String get errorUnauthorized => 'Sign-in required';

  @override
  String get errorServer => 'Server error';

  @override
  String get errorNotFound => 'Content not found or removed';

  @override
  String get errorParse => 'Response could not be parsed';

  @override
  String get errorStorage => 'Storage error';

  @override
  String get errorUnknown => 'Unknown error';

  @override
  String get copyDiagnostics => 'Copy diagnostics';

  @override
  String get diagnosticsCopied => 'Diagnostics copied';

  @override
  String errorWithReason(String action, String reason) {
    return '$action: $reason';
  }

  @override
  String labelValue(String label, String value) {
    return '$label: $value';
  }

  @override
  String get rankingDay => 'Daily';

  @override
  String get rankingDayR18 => 'Daily R-18';

  @override
  String get rankingDayMale => 'Male';

  @override
  String get rankingDayMaleR18 => 'Male R-18';

  @override
  String get rankingDayFemale => 'Female';

  @override
  String get rankingDayFemaleR18 => 'Female R-18';

  @override
  String get rankingWeek => 'Weekly';

  @override
  String get rankingWeekR18 => 'Weekly R-18';

  @override
  String get rankingWeekOriginal => 'Original';

  @override
  String get rankingWeekRookie => 'Rookie';

  @override
  String get rankingAi => 'AI';

  @override
  String get rankingAiR18 => 'AI R-18';

  @override
  String get rankingWeekR18G => 'R-18G';

  @override
  String get rankingMonth => 'Monthly';

  @override
  String get rankingDayManga => 'Daily manga';

  @override
  String get rankingWeekManga => 'Weekly manga';

  @override
  String get rankingMonthManga => 'Monthly manga';

  @override
  String get rankingWeekRookieManga => 'Rookie manga';

  @override
  String get rankingDayR18Manga => 'Daily manga R-18';

  @override
  String get rankingWeekR18Manga => 'Weekly manga R-18';

  @override
  String get rankingWeekR18GManga => 'Manga R-18G';

  @override
  String get rankingEmpty => 'No ranking content';

  @override
  String get rankingPickDate => 'Pick a date';

  @override
  String rankingDateLabel(String date) {
    return 'Ranking for $date';
  }

  @override
  String get rankingBackToLatest => 'Back to latest';

  @override
  String rankingLoadFailed(String mode) {
    return '$mode failed to load';
  }

  @override
  String get rankingLoadMoreFailed => 'Failed to load more';

  @override
  String get rankingAllCategories => 'All categories';

  @override
  String get rankingIllust => 'Illustration ranking';

  @override
  String get rankingLatest => 'Latest';

  @override
  String get rankingMyCategories => 'My categories';

  @override
  String get rankingEdit => 'Edit';

  @override
  String get rankingEditDone => 'Done';

  @override
  String get rankingDragHint => 'Drag the handle to reorder, or tap × to hide';

  @override
  String get arrangementHidden => 'Hidden';

  @override
  String get rankingHiddenEmpty => 'Every category is shown';

  @override
  String get restoreDefault => 'Restore defaults';

  @override
  String get rankingBlocked => 'Blocked in browse settings';

  @override
  String get rankingMoveToFront => 'Move to front';

  @override
  String get rankingMoveEarlier => 'Move earlier';

  @override
  String get rankingMoveLater => 'Move later';

  @override
  String get rankingHideCategory => 'Hide this category';

  @override
  String get rankingShowCategory => 'Show this category';

  @override
  String get rankingEditCategories => 'Edit categories…';

  @override
  String get rankingR18gHint =>
      'Turn on R-18G in pixiv’s web settings to see this ranking';

  @override
  String get rankingR18gOpenSettings => 'Open pixiv settings';

  @override
  String get illustRankingCategories => 'Illustration ranking categories';

  @override
  String get novelRankingCategories => 'Novel ranking categories';

  @override
  String get bottomBarItems => 'Navigation items';

  @override
  String get navigationBottomBar => 'Navigation bar';

  @override
  String get navigationRanking => 'Ranking categories';

  @override
  String get bottomBarMeLocked => 'Always shown: settings live here';

  @override
  String get homeStartPage => 'Start page';

  @override
  String get interfaceForm => 'Interface';

  @override
  String get interfaceFormAuto => 'Automatic';

  @override
  String get interfaceFormTouch => 'Touch screen';

  @override
  String get interfaceFormPc => 'PC';

  @override
  String get railExpand => 'Expand sidebar';

  @override
  String get railCollapse => 'Collapse sidebar';

  @override
  String get railBookmarks => 'Bookmarks';

  @override
  String get railDownloads => 'Downloads';

  @override
  String get homeStartFirstVisible => 'First navigation item';

  @override
  String get homeStartLastUsed => 'Last used page';

  @override
  String shownOfTotal(int shown, int total) {
    return '$shown of $total shown';
  }

  @override
  String get profileBookmarked => 'Bookmarked';

  @override
  String get profileFollowing => 'Following';

  @override
  String get profileFans => 'Fans';

  @override
  String get profileMyPixiv => 'My Pixiv';

  @override
  String profileWorksTotal(String count) {
    return '$count in total';
  }

  @override
  String get profileTagFilterAll => 'Tag: All';

  @override
  String profileTagFilter(String tag) {
    return 'Tag: $tag';
  }

  @override
  String get profileTagAny => 'All';

  @override
  String get profileTagMore => 'More tags…';

  @override
  String get profileAbout => 'About';

  @override
  String get profileIllust => 'Illustration';

  @override
  String get profileManga => 'Manga';

  @override
  String get profileNovel => 'Novel';

  @override
  String get searchTitle => 'Search';

  @override
  String get searchHint => 'Search works, users or tags';

  @override
  String get searchBarHint => 'Search';

  @override
  String get searchReverseImage => 'Reverse image';

  @override
  String get searchTrending => 'Trending tags';

  @override
  String get searchNoTrending => 'No trending tags';

  @override
  String get searchTrendingFailed => 'Failed to load trending tags';

  @override
  String get searchIllustManga => 'Illust & Manga';

  @override
  String get searchNovel => 'Novel';

  @override
  String get searchUser => 'User';

  @override
  String get searchCancel => 'Cancel';

  @override
  String get searchClear => 'Clear';

  @override
  String get searchUserFiltersUnavailable => 'User search has no filters';

  @override
  String get contentLoading => 'Loading';

  @override
  String get searchLoading => 'Searching';

  @override
  String get searchNoResults => 'No search results';

  @override
  String get searchLoadFailed => 'Search failed';

  @override
  String get searchLoadMoreFailed => 'Failed to load more results';

  @override
  String get searchRetry => 'Retry';

  @override
  String get searchRefreshFailed => 'Refresh failed';

  @override
  String get searchInputEmpty => 'Enter a search term';

  @override
  String get searchReversePick => 'Choose image';

  @override
  String get searchReversePreparing => 'Preparing image…';

  @override
  String get searchReverseSearching => 'Searching…';

  @override
  String get searchReverseCancel => 'Cancel';

  @override
  String get searchReverseUse => 'Start reverse search';

  @override
  String get searchReverseRetry => 'Choose another image';

  @override
  String get searchReverseReady => 'Image is ready';

  @override
  String get searchReverseNoResults => 'No matching results';

  @override
  String get searchReverseIntentFailed => 'The shared image cannot be used';

  @override
  String get searchReverseOpenFailed => 'Could not open the source link';

  @override
  String get searchReverseRateLimited => 'Too many searches, try again later';

  @override
  String searchReverseRateLimitedWait(int seconds) {
    return 'Try again in about $seconds seconds';
  }

  @override
  String get searchReverseDailyLimit =>
      'Daily anonymous search quota reached. Try again tomorrow.';

  @override
  String searchReverseChallenge(String engine) {
    return '$engine wants to check you are human. You can pass the check and search on its web page.';
  }

  @override
  String get searchReversePageLoadFailed => 'The result page failed to load';

  @override
  String get searchReverseUploadTapHint =>
      'Tap the upload button on the page to search; the selected image is filled in automatically.';

  @override
  String get searchReverseUploadPickHint =>
      'Pick the same image again in the page’s file chooser.';

  @override
  String get searchReverseRetrySameEngine => 'Retry this engine';

  @override
  String get searchReverseEngineUnsupported =>
      'The selected image doesn\'t meet this engine\'s input limits';

  @override
  String get searchReverseIntro =>
      'The selected image is uploaded to the chosen engine; the result page opens inside the app.';

  @override
  String get searchReverseFailed => 'Search failed';

  @override
  String get searchReverseDone => 'Done';

  @override
  String get searchReverseEngineSwitch => 'Switch engine';

  @override
  String searchReverseEngineUnavailable(String engine) {
    return '$engine is unavailable right now';
  }

  @override
  String get searchReverseNetwork =>
      'Could not connect. Check your network and try again.';

  @override
  String searchReverseBadResponse(String engine) {
    return '$engine returned a page the app can\'t read';
  }

  @override
  String get searchReverseStopped => 'Search stopped';

  @override
  String get searchReverseImageFormat =>
      'This image format is not supported. Pick a PNG, JPEG, GIF or WebP.';

  @override
  String get searchReverseImageTooLarge => 'This image is too large to handle';

  @override
  String get searchReverseImagePermission =>
      'No permission to read this image. Pick it again.';

  @override
  String get searchReverseImageUnreadable =>
      'This image can\'t be read. Pick another one.';

  @override
  String get searchReverseCleanupFailed =>
      'Could not clean up the temporary image';

  @override
  String get searchReversePickerUnavailable =>
      'Images can\'t be picked on this device';

  @override
  String get searchReverseOpenInBrowser => 'Search on the web page';

  @override
  String searchReverseTryEngine(String engine) {
    return 'Search with $engine';
  }

  @override
  String get searchReverseAllEnginesTried => 'No engine found a match';

  @override
  String get searchFilters => 'Filters';

  @override
  String searchFiltersActive(int count) {
    return 'Filters, $count on';
  }

  @override
  String get searchReset => 'Reset';

  @override
  String get searchApply => 'Apply';

  @override
  String get searchTarget => 'Search target';

  @override
  String get searchPartialTags => 'Partial tag match';

  @override
  String get searchExactTags => 'Exact tag match';

  @override
  String get searchTitleCaption => 'Title and caption';

  @override
  String get searchTargetText => 'Text';

  @override
  String get searchTargetKeyword => 'Keyword';

  @override
  String get searchSort => 'Sort';

  @override
  String get searchDateDesc => 'Newest';

  @override
  String get searchDateAsc => 'Oldest';

  @override
  String get searchPopularDesc => 'Popular';

  @override
  String get searchPopularMaleDesc => 'Popular (male)';

  @override
  String get searchPopularFemaleDesc => 'Popular (female)';

  @override
  String get searchAiSection => 'AI works';

  @override
  String get searchAiAll => 'All';

  @override
  String get searchAiExclude => 'Hide AI';

  @override
  String get searchAiOnly => 'AI only';

  @override
  String get searchBookmarkSection => 'Bookmarks';

  @override
  String get searchMin => 'Min';

  @override
  String get searchMax => 'Max';

  @override
  String get searchRatioSection => 'Aspect ratio';

  @override
  String get searchRatioAny => 'Any';

  @override
  String get searchRatioLandscape => 'Landscape';

  @override
  String get searchRatioPortrait => 'Portrait';

  @override
  String get searchRatioSquare => 'Square';

  @override
  String get searchContentSection => 'Content type';

  @override
  String get searchContentAll => 'Illust·manga·ugoira';

  @override
  String get searchContentIllustUgoira => 'Illust·ugoira';

  @override
  String get searchContentIllust => 'Illust only';

  @override
  String get searchContentUgoira => 'Ugoira only';

  @override
  String get searchContentManga => 'Manga only';

  @override
  String get searchResolutionSection => 'Resolution';

  @override
  String get searchWidth => 'Width';

  @override
  String get searchHeight => 'Height';

  @override
  String get searchTextLength => 'Text length';

  @override
  String get searchChars => 'Chars';

  @override
  String get searchOriginalOnly => 'Original only';

  @override
  String get searchSetDefault => 'Set as default';

  @override
  String searchRangeAtLeast(String label, String value) {
    return '$label: $value or more';
  }

  @override
  String searchRangeAtMost(String label, String value) {
    return '$label: up to $value';
  }

  @override
  String searchRangeBetween(String label, String min, String max) {
    return '$label: $min–$max';
  }

  @override
  String searchDateFrom(String date) {
    return 'From $date';
  }

  @override
  String searchDateUntil(String date) {
    return 'Until $date';
  }

  @override
  String searchDateBetween(String start, String end) {
    return '$start – $end';
  }

  @override
  String get searchDuration => 'Published';

  @override
  String get searchAllTime => 'Any time';

  @override
  String get searchWithinDay => 'Within a day';

  @override
  String get searchWithinWeek => 'Within a week';

  @override
  String get searchWithinMonth => 'Within a month';

  @override
  String get searchStartDate => 'Start date';

  @override
  String get searchEndDate => 'End date';

  @override
  String get searchInvalidDateRange => 'Start date cannot be after end date';

  @override
  String get searchInvalidBoundRange =>
      'Minimum cannot be greater than maximum';

  @override
  String get searchPopularPreviewHint =>
      'Without Pixiv Premium, popular sort uses preview results';

  @override
  String get searchNoSuggestions => 'No suggestions';

  @override
  String get searchSuggestionFill => 'Fill into search box';

  @override
  String get searchSuggestionSearch => 'Search now';

  @override
  String get searchHistoryTitle => 'Recent searches';

  @override
  String get searchHistoryClear => 'Clear all';

  @override
  String get searchHistoryClearConfirm => 'Clear all recent searches?';

  @override
  String get searchHistoryRemoved => 'Removed from recent searches';

  @override
  String get searchHistoryRemove => 'Remove from recent searches';

  @override
  String searchOpenIllust(int id) {
    return 'Open illustration/manga ID $id';
  }

  @override
  String searchOpenNovel(int id) {
    return 'Open novel ID $id';
  }

  @override
  String searchOpenUser(int id) {
    return 'Open user ID $id';
  }

  @override
  String get searchModifyQuery => 'Edit search';

  @override
  String get searchResetFilters => 'Reset filters';

  @override
  String get illustDetailTitle => 'Artwork';

  @override
  String detailMetaCountsSemantics(String views, String bookmarks) {
    return '$views views, $bookmarks bookmarks';
  }

  @override
  String seriesEpisodeOf(int order, int total) {
    return 'Part $order of $total';
  }

  @override
  String detailStatsSemantics(String views, String bookmarks, String date) {
    return '$views views, $bookmarks bookmarks, posted $date';
  }

  @override
  String get detailTools => 'Made with';

  @override
  String get detailCollapsePages => 'Collapse';

  @override
  String get detailStatViews => 'Views';

  @override
  String get detailStatBookmarks => 'Bookmarks';

  @override
  String get detailSectionCaption => 'Description';

  @override
  String detailPageCount(int count) {
    return '$count pages';
  }

  @override
  String get copyArtworkId => 'Copy artwork ID';

  @override
  String get artworkIdCopied => 'Artwork ID copied';

  @override
  String get detailSectionTags => 'Tags';

  @override
  String get detailViewAll => 'See all';

  @override
  String get detailSectionAuthorWorks => 'More by this artist';

  @override
  String get detailAuthorNoOtherWorks => 'No other works yet';

  @override
  String get detailAuthorWorksLoadFailed =>
      'Couldn\'t load the artist\'s works';

  @override
  String get feedContinueLoading => 'Continue loading';

  @override
  String get feedAllHidden =>
      'Every work loaded so far is blocked, muted or filtered out';

  @override
  String get commentAuthorBadge => 'Author';

  @override
  String get commentShowReplies => 'View replies';

  @override
  String novelEntryBookmarks(String count) {
    return '$count bookmarks';
  }

  @override
  String detailExpandPages(int count) {
    return 'Show all $count images';
  }

  @override
  String get illustDetailOpenLinkFailed => 'Could not open the link';

  @override
  String illustDetailRestricted(int id) {
    return 'This artwork has been deleted or restricted (ID: $id)';
  }

  @override
  String get illustDetailNotFound =>
      'This artwork does not exist or was deleted';

  @override
  String get illustDetailLoadFailed => 'Failed to load the artwork';

  @override
  String get commentTitle => 'Comments';

  @override
  String get commentsClosed => 'The author turned comments off';

  @override
  String commentTitleCount(String count) {
    return 'Comments ($count)';
  }

  @override
  String get commentInput => 'Add a comment';

  @override
  String get commentReply => 'Reply';

  @override
  String get commentReplyTo => 'Reply to';

  @override
  String get commentCancelReply => 'Cancel reply';

  @override
  String get commentSend => 'Send';

  @override
  String get commentDelete => 'Delete comment';

  @override
  String get commentDeleteConfirm => 'Delete this comment?';

  @override
  String get commentDeleteFailed => 'Failed to delete comment';

  @override
  String get commentSendFailed => 'Failed to send comment';

  @override
  String get commentLoadFailed => 'Failed to load comments';

  @override
  String get relatedLoadFailed => 'Failed to load related works';

  @override
  String get commentLoadMoreFailed => 'Failed to load more comments';

  @override
  String get commentNoResults => 'No comments';

  @override
  String get commentFirst => 'Be the first to comment';

  @override
  String get commentDeletedUser => 'Deleted user';

  @override
  String get commentReplies => 'Replies';

  @override
  String commentViewReplies(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'View $count replies',
      one: 'View $count reply',
    );
    return '$_temp0';
  }

  @override
  String get commentMoreActions => 'More actions';

  @override
  String get translateAction => 'Translate';

  @override
  String get translationResult => 'Translation';

  @override
  String get translationUnavailable => 'Translation is off';

  @override
  String get translationFailed => 'Translation failed';

  @override
  String get translationInvalidCredentials =>
      'Translation credentials are invalid or the sign-in has expired';

  @override
  String get translationRateLimited =>
      'Too many translations or quota exhausted';

  @override
  String get translationRejected =>
      'The translation service declined this content';

  @override
  String get translationNotConfigured =>
      'Translation isn\'t set up yet (missing credentials or not signed in)';

  @override
  String get translationOpenSettings => 'Settings';

  @override
  String get translationHide => 'Hide translation';

  @override
  String get translationCopied => 'Translation copied';

  @override
  String get commentEmoji => 'Emoji';

  @override
  String get commentSending => 'Sending';

  @override
  String commentStampLabel(int id) {
    return 'Stamp $id';
  }

  @override
  String get commentStamps => 'Stamps';

  @override
  String get commentPermissionDenied => 'You can only delete your own comments';

  @override
  String get newTitle => 'New';

  @override
  String get newFollowing => 'Following';

  @override
  String get newEveryone => 'Everyone';

  @override
  String get newMyPixiv => 'My Pixiv';

  @override
  String get newNovels => 'New Novels';

  @override
  String get recommendedIllust => 'Illust';

  @override
  String get recommendedManga => 'Manga';

  @override
  String get recommendedNovel => 'Novel';

  @override
  String get recommendedUser => 'Users';

  @override
  String get recommendedEmpty => 'No recommendations';

  @override
  String get recommendedLoadFailed => 'Failed to load recommendations';

  @override
  String get recommendedLoadMoreFailed => 'Failed to load more';

  @override
  String get recommendedEnd => 'No more';

  @override
  String get newLoading => 'Loading new works';

  @override
  String get newEmpty => 'No content';

  @override
  String get newLoadFailed => 'Failed to load new works';

  @override
  String get newLoadMoreFailed => 'Failed to load more';

  @override
  String get newRetry => 'Retry';

  @override
  String get newRefreshFailed => 'Refresh failed';

  @override
  String get recommendedRefreshFailed => 'Refresh failed';

  @override
  String get profileId => 'User ID';

  @override
  String get profileAccount => 'Account';

  @override
  String get profileIntroduction => 'Introduction';

  @override
  String get profileBirthday => 'Birthday';

  @override
  String get profileGender => 'Gender';

  @override
  String get profileRegion => 'Region';

  @override
  String get profileJob => 'Job';

  @override
  String get profileWebsite => 'Website';

  @override
  String get profileWorkspace => 'Workspace';

  @override
  String get profileStats => 'Statistics';

  @override
  String get profileLoading => 'Loading user profile';

  @override
  String get profileNotFound => 'User does not exist or was removed';

  @override
  String get profileBlocked => 'This user profile is unavailable';

  @override
  String get profileLoadFailed => 'Failed to load user profile';

  @override
  String get profileItemsEmpty => 'No content';

  @override
  String get profileLoadMoreFailed => 'Failed to load more';

  @override
  String get profileRetry => 'Retry';

  @override
  String get profileNovelPending =>
      'Novel lists will be connected by the Novel Reader module';

  @override
  String get profileShare => 'Share user';

  @override
  String get profileShareClose => 'Close';

  @override
  String get profileSettings => 'Settings';

  @override
  String get restrictSelector => 'Choose visibility';

  @override
  String get restrictPublic => 'Public';

  @override
  String get restrictPrivate => 'Private';

  @override
  String get follow => 'Follow';

  @override
  String get followed => 'Following';

  @override
  String get followPrivately => 'Follow privately';

  @override
  String get unfollow => 'Unfollow';

  @override
  String get followPublicAction => 'Follow';

  @override
  String get followSwitchToPrivate => 'Make private';

  @override
  String get followSwitchToPublic => 'Make public';

  @override
  String get followSwitchVisibility => 'Switch public/private follow';

  @override
  String get followFailed => 'Follow action failed';

  @override
  String get userPreviewFollow => 'Follow';

  @override
  String get novelLoading => 'Loading novel';

  @override
  String get novelNotFound => 'Novel does not exist or was removed';

  @override
  String get novelRestricted => 'This novel is restricted';

  @override
  String get novelContentUnavailable => 'Novel text is currently unavailable';

  @override
  String get novelLoadFailed => 'Failed to load novel';

  @override
  String get novelLayoutFailed => 'Failed to lay out the novel';

  @override
  String get novelRetry => 'Retry';

  @override
  String get novelNoContent => 'No body text';

  @override
  String get novelWords => 'words';

  @override
  String get novelSeries => 'Series';

  @override
  String get novelRanking => 'Novel Ranking';

  @override
  String get novelSeriesUnavailable => 'Series information unavailable';

  @override
  String get novelSeriesConcluded => 'Completed';

  @override
  String get novelSeriesOriginal => 'Original';

  @override
  String get novelSeriesReadLatest => 'Read latest';

  @override
  String novelSeriesReadLatestEpisode(int n) {
    return 'Read latest (episode $n)';
  }

  @override
  String get novelInfoTitle => 'Work info';

  @override
  String get novelPrevious => 'Previous novel';

  @override
  String get novelNext => 'Next novel';

  @override
  String get novelDecreaseFont => 'Decrease font size';

  @override
  String get novelIncreaseFont => 'Increase font size';

  @override
  String get novelReadingProgress => 'Reading progress';

  @override
  String get novelReaderSettings => 'Reading settings';

  @override
  String get novelTranslatePage => 'Translate this page';

  @override
  String get novelTranslating => 'Translating';

  @override
  String get novelSettingsSaveFailed =>
      'Couldn\'t save reading settings — applied for this session only';

  @override
  String get novelFontSize => 'Font size';

  @override
  String get novelLineHeight => 'Line height';

  @override
  String get novelThemeSystem => 'System';

  @override
  String get novelThemePaper => 'Paper';

  @override
  String get novelThemeSepia => 'Eye care';

  @override
  String get novelThemeNight => 'Night';

  @override
  String get novelPageTurnScroll => 'Scroll';

  @override
  String get novelPageTurnPages => 'Turn pages';

  @override
  String novelJumpToPage(int page) {
    return '→ Page $page';
  }

  @override
  String get aboutDisplayRefreshRate => 'Display refresh rate';

  @override
  String get cardActionDownload => 'Download';

  @override
  String get cardActionWatchLater => 'Watch later';

  @override
  String get cardActionRemoveWatchLater => 'Remove from Watch later';

  @override
  String get cardActionShare => 'Share';

  @override
  String get share => 'Share';

  @override
  String get openInBrowser => 'Open in browser';

  @override
  String get linkCopied => 'Link copied';

  @override
  String get copyLink => 'Copy link';

  @override
  String get openLink => 'Open link';

  @override
  String get watchLaterAdded => 'Added to Watch later';

  @override
  String get watchLaterTitle => 'Watch later';

  @override
  String get watchLaterEmpty => 'Nothing in Watch later yet';

  @override
  String get watchLaterLoadFailed => 'Watch later failed to load';

  @override
  String get watchLaterSaveFailed => 'Watch later failed to save';

  @override
  String get bookmarkEditTitle => 'Edit bookmark';

  @override
  String get bookmarkTags => 'Bookmark tags';

  @override
  String get bookmarkTagNewHint => 'Type a tag and press enter';

  @override
  String get bookmarkTagFilterEmpty => 'No loaded works match';

  @override
  String get bookmarkTagFilterHint => 'Filter loaded works';

  @override
  String get bookmarkTagSuggestions => 'Frequent tags';

  @override
  String get bookmarkTagsEmpty => 'No bookmark tags yet';

  @override
  String get bookmarkTagsLoadFailed => 'Failed to load bookmark tags';

  @override
  String get bookmarkTagsEnd => 'All tags loaded';

  @override
  String get seriesTitle => 'Series';

  @override
  String get seriesLoadFailed => 'Failed to load series';

  @override
  String get seriesLoadMoreFailed => 'Failed to load more';

  @override
  String get seriesEmpty => 'No works in this series yet';

  @override
  String seriesWorksCount(int count) {
    return '$count works';
  }

  @override
  String seriesEpisode(int order) {
    return 'Part $order';
  }

  @override
  String get seriesStartReading => 'Start reading';

  @override
  String seriesContinueEpisode(int n) {
    return 'Continue episode $n';
  }

  @override
  String get seriesContinue => 'Continue reading';

  @override
  String get seriesStartFromFirst => 'Start from episode 1';

  @override
  String get seriesPrevious => 'Previous';

  @override
  String get seriesNext => 'Next';

  @override
  String get watchlistTitle => 'Watchlist';

  @override
  String get watchlistManga => 'Manga';

  @override
  String get watchlistNovel => 'Novel';

  @override
  String get watchlistEmpty => 'No series in your watchlist yet';

  @override
  String get watchlistLoadFailed => 'Failed to load watchlist';

  @override
  String get watchlistLoadMoreFailed => 'Failed to load more';

  @override
  String get watchlistAdd => 'Follow series';

  @override
  String get watchlistRemove => 'Unfollow series';

  @override
  String get watchlistFailed => 'Series follow action failed';

  @override
  String get watchlistNewContent => 'New';

  @override
  String get localNovelsTitle => 'Local novels';

  @override
  String get localNovelsEmpty => 'No imported local novels yet';

  @override
  String get localNovelsLoadFailed => 'Failed to load local novels';

  @override
  String get localNovelsImport => 'Import TXT';

  @override
  String get localNovelsImportFailed => 'Import failed';

  @override
  String localNovelsImported(String title) {
    return 'Imported \"$title\"';
  }

  @override
  String get localNovelsImportedLossy =>
      'Imported, but the encoding was not fully recognized — the text may contain mojibake';

  @override
  String get localNovelsDelete => 'Delete';

  @override
  String get localNovelsDeleteFailed => 'Failed to delete local novel';

  @override
  String localNovelsTooManyChars(int limit) {
    return 'Exceeds the $limit-character reader limit';
  }

  @override
  String localNovelsTooManyParagraphs(int limit) {
    return 'Exceeds the $limit-paragraph reader limit';
  }

  @override
  String localNovelsDeleteConfirm(String title) {
    return 'Delete \"$title\"? The local file will be removed too.';
  }

  @override
  String get novelChapters => 'Chapters';

  @override
  String get novelMarker => 'Marker';

  @override
  String get novelMarkerAdd => 'Mark this page';

  @override
  String get novelMarkerMove => 'Move here';

  @override
  String get novelMarkerDelete => 'Remove marker';

  @override
  String get novelMarkerFailed => 'Marker operation failed';

  @override
  String get novelMarkers => 'Novel markers';

  @override
  String novelMarkerAtPage(int page) {
    return 'Marker · page $page';
  }

  @override
  String get novelMarkerRestore => 'Put the marker back';

  @override
  String get novelMarkersEmpty => 'No novel markers yet';

  @override
  String get novelMarkersLoadFailed => 'Failed to load novel markers';

  @override
  String get novelIllustration => 'Illustration';

  @override
  String get novelIllustrationUnavailable =>
      'This image was removed or is not visible';

  @override
  String get localNovelFileInfo => 'File info';

  @override
  String localNovelFileEncoding(String encoding) {
    return 'Encoding: $encoding';
  }

  @override
  String localNovelFileImportedAt(String date) {
    return 'Imported $date';
  }

  @override
  String localNovelsChars(int count) {
    return '$count chars';
  }

  @override
  String localNovelContinue(int percent) {
    return 'Continue reading · $percent%';
  }

  @override
  String get profileSeries => 'Series';

  @override
  String get spotlightTitle => 'Spotlight';

  @override
  String get spotlightArticleLoadFailed => 'Failed to load article';

  @override
  String get spotlightChallengeVerifying => 'Verifying pixivision…';

  @override
  String get spotlightChallengeManual =>
      'pixivision needs a manual verification. Complete it below.';

  @override
  String get spotlightChallengeFailed =>
      'pixivision currently needs verification or a proxy';

  @override
  String get spotlightExternalBrowserHint =>
      'This page cannot be opened in-app here. Open it in your browser instead.';

  @override
  String get spotlightCategoryAll => 'All';

  @override
  String get spotlightCategoryIllust => 'Illustrations';

  @override
  String get spotlightCategoryManga => 'Manga';

  @override
  String get spotlightLoadFailed => 'Failed to load spotlight';

  @override
  String get spotlightLoadMoreFailed =>
      'Failed to load more spotlight articles';

  @override
  String get spotlightEmpty => 'No spotlight articles';

  @override
  String get hapticStrength => 'Haptic strength';

  @override
  String get hapticStrengthOff => 'Off';

  @override
  String get hapticStrengthLight => 'Light';

  @override
  String get hapticStrengthStandard => 'Medium';

  @override
  String get hapticStrengthStrong => 'Strong';

  @override
  String get hapticTierComposition =>
      'This device supports fine-grained vibration; every level is distinct';

  @override
  String get hapticTierPredefined =>
      'This device uses preset vibration effects; each level picks a different effect';

  @override
  String get hapticTierSystem =>
      'This device only supports system haptics; strength cannot be adjusted';

  @override
  String get hapticTierNone => 'This device has no vibrator';

  @override
  String get hapticTierUnknown =>
      'Could not read this device\'s vibration capability';

  @override
  String get hapticSystemOff =>
      'Touch vibration is off in system settings, so app haptics will not play';

  @override
  String get downloadSelectPages => 'Select pages to download';

  @override
  String get downloadSelectedPages => 'Download selected pages';

  @override
  String get selectAll => 'Select all';

  @override
  String viewerPageLabel(int page, int total) {
    return 'Page $page of $total';
  }

  @override
  String get tagActionSearch => 'Search this tag';

  @override
  String get tagActionCopy => 'Copy tag name';

  @override
  String get tagActionTranslate => 'Translate tag';

  @override
  String get tagActionCopyTranslation => 'Copy translation';

  @override
  String get tagActionMute => 'Mute this tag';

  @override
  String get tagActionUnmute => 'Unmute this tag';

  @override
  String get tagActionMuteMode => 'Select tags to mute';

  @override
  String get tagCopied => 'Tag copied';

  @override
  String ugoiraExporting(int percent) {
    return 'Exporting GIF… $percent%';
  }

  @override
  String get viewerFitScreen => 'Fit to screen';

  @override
  String get viewerSavePage => 'Save current page';

  @override
  String get viewerJumpToPage => 'Jump to page';

  @override
  String get viewerInfo => 'Artwork info';

  @override
  String get viewerOpenDetail => 'Open detail page';

  @override
  String illustPagesTotal(int count) {
    return '$count pages';
  }

  @override
  String get badgeUgoira => 'Animated';

  @override
  String get badgeAi => 'AI-generated';

  @override
  String rankLabel(int rank) {
    return 'No. $rank';
  }

  @override
  String get openAuthorProfile => 'Open the author\'s profile';

  @override
  String get expandText => 'Show more';

  @override
  String get collapseText => 'Show less';

  @override
  String get illustInfoJump => 'Jump to artwork info';

  @override
  String get manage => 'Manage';

  @override
  String selectedCount(int n) {
    return '$n selected';
  }

  @override
  String get undo => 'Undo';

  @override
  String get watchLaterRemoved => 'Removed from Watch later';

  @override
  String get followRemoved => 'Unfollowed';

  @override
  String get muteRemoved => 'Unmuted';

  @override
  String get muteAdded => 'Muted';

  @override
  String get watchlistOpenContents => 'Open contents';

  @override
  String get imageRetry => 'Reload image';

  @override
  String get imageLoading => 'Loading image';

  @override
  String get timeJustNow => 'Just now';

  @override
  String timeMinutesAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count minutes ago',
      one: '$count minute ago',
    );
    return '$_temp0';
  }

  @override
  String timeHoursAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hours ago',
      one: '$count hour ago',
    );
    return '$_temp0';
  }

  @override
  String timeDaysAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days ago',
      one: '$count day ago',
    );
    return '$_temp0';
  }

  @override
  String get meOpenProfile => 'Open your profile';

  @override
  String get premiumBadge => 'Premium';

  @override
  String get windowMinimize => 'Minimize';

  @override
  String get windowMaximize => 'Maximize';

  @override
  String get windowRestore => 'Restore';

  @override
  String get windowClose => 'Close';

  @override
  String get trayShowWindow => 'Show Window';

  @override
  String get trayDownloads => 'Downloads';

  @override
  String get trayQuit => 'Quit';

  @override
  String get closeToTray => 'Minimize to tray when closing';

  @override
  String get closeToTrayHint =>
      'Hide to the system tray instead of quitting when closing the window';

  @override
  String get novelSpreadMode => 'Two-page spread';

  @override
  String get novelSpreadOff => 'Single';

  @override
  String get novelSpreadAuto => 'Auto';

  @override
  String get novelSpreadLandscape => 'Landscape';

  @override
  String get novelSpreadAlways => 'Always';

  @override
  String get novelShowToolbar => 'Show toolbar';

  @override
  String get navBack => 'Back';

  @override
  String get navForward => 'Forward';

  @override
  String get commandContentFilter => 'Content filter';

  @override
  String get commandSwitchAccount => 'Switch account';

  @override
  String get menuFile => 'File';

  @override
  String get menuView => 'View';

  @override
  String get menuNavigate => 'Navigate';

  @override
  String get menuWindow => 'Window';

  @override
  String get menuPreferences => 'Preferences…';

  @override
  String get menuEnterFullScreen => 'Enter Full Screen';

  @override
  String get menuExitFullScreen => 'Exit Full Screen';

  @override
  String get viewerPreviousPage => 'Previous page';

  @override
  String get viewerNextPage => 'Next page';

  @override
  String get copyOriginalImage => 'Copy original image';

  @override
  String get imageCopiedToClipboard => 'Original image copied to clipboard';

  @override
  String get imageCopyFailed => 'Failed to copy original image';

  @override
  String get batchDownloadOriginal => 'Download originals';

  @override
  String get batchBookmarkPublic => 'Public bookmark';

  @override
  String get batchBookmarkPrivate => 'Private bookmark';

  @override
  String get batchClearSelection => 'Clear selection';

  @override
  String batchBookmarkEnqueued(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Added $count works to bookmark queue',
      one: 'Added 1 work to bookmark queue',
    );
    return '$_temp0';
  }

  @override
  String get previousArtworkTooltip => 'Previous artwork';

  @override
  String get nextArtworkTooltip => 'Next artwork';

  @override
  String get batchSelectWork => 'Select work';

  @override
  String get batchDeselectWork => 'Deselect work';

  @override
  String get cardActionSelect => 'Select';

  @override
  String get viewerZoomIn => 'Zoom in (2.5×)';

  @override
  String get ugoiraPreparingExport => 'Preparing ugoira…';

  @override
  String get tagMuteModeDone => 'Done';

  @override
  String get downloadOpenFile => 'Open file';

  @override
  String get downloadShowInFolder => 'Show in folder';

  @override
  String get downloadFileMissing => 'Downloaded file no longer exists';

  @override
  String get downloadOpenFailed => 'Could not open downloaded file';

  @override
  String get reverseImagePasteImage => 'Paste image';

  @override
  String get reverseImagePasteEmpty => 'No image in clipboard';

  @override
  String get reverseImageDropHint => 'Drop an image to search';

  @override
  String get localNovelsDropHint => 'Drop TXT files to import';

  @override
  String get localNovelsDropUnsupported => 'Only .txt files can be imported';

  @override
  String get ugoiraPlay => 'Play animation';

  @override
  String get ugoiraPause => 'Pause animation';

  @override
  String get ugoiraPlaybackSpeed => 'Playback speed';

  @override
  String get loginWebViewStalled =>
      'Sign-in page timed out. Open in a browser or paste a sign-in link or token.';

  @override
  String get accountTransferExportToken => 'Copy refresh_token';

  @override
  String get accountTransferTokenCopied =>
      'refresh_token copied. Paste it soon; it clears automatically when you return to Parfait after 5 minutes.';

  @override
  String get offlineQueueTitle => 'Pending offline actions';

  @override
  String offlineQueuePendingCount(int count) {
    return '$count pending';
  }

  @override
  String get offlineQueueClear => 'Clear queue';

  @override
  String get offlineQueueCleared => 'Pending actions cleared';

  @override
  String get offlineQueueRetrying => 'Retrying offline actions…';

  @override
  String get bookmarkDefaultRestrict => 'Default bookmark visibility';

  @override
  String get bookmarkAttachWorkTags => 'Auto-attach work tags';

  @override
  String get bookmarkAttachWorkTagsHint =>
      'Automatically attach up to 10 work tags when quick-bookmarking or opening a new bookmark.';

  @override
  String get bookmarkWorkTags => 'Work tags';

  @override
  String get bookmarkTagLimitReached => 'Up to 10 tags per bookmark';

  @override
  String get bookmarkTagUncategorized => 'Uncategorized';

  @override
  String get bookmarkRemove => 'Remove bookmark';

  @override
  String get menuHelp => 'Help';

  @override
  String get keyboardShortcutsTitle => 'Keyboard shortcuts';

  @override
  String get shortcutsGroupNavigation => 'Navigation';

  @override
  String get shortcutsGroupArtwork => 'Artwork & Viewer';

  @override
  String get shortcutsGroupNovel => 'Novel Reader';

  @override
  String get shortcutNavBackForward => 'Back / Forward';

  @override
  String get shortcutNavTabs => 'Switch home tabs';

  @override
  String get shortcutNavSearch => 'Search';

  @override
  String get shortcutNavRefresh => 'Refresh';

  @override
  String get shortcutNavSettings => 'Settings';

  @override
  String get shortcutNavRailOrBookmarks => 'Toggle rail / Bookmarks';

  @override
  String get shortcutNavSelectAll => 'Select all in feed';

  @override
  String get shortcutNavShortcuts => 'Keyboard shortcuts';

  @override
  String get shortcutArtworkBookmark => 'Bookmark / Edit tags';

  @override
  String get shortcutArtworkSave => 'Save image';

  @override
  String get shortcutArtworkCopy => 'Copy original image';

  @override
  String get shortcutArtworkChrome => 'Toggle controls';

  @override
  String get shortcutArtworkInfo => 'Artwork info';

  @override
  String get shortcutArtworkSwitchWork => 'Previous / Next artwork';

  @override
  String get shortcutArtworkSwitchPage => 'Previous / Next page';

  @override
  String get shortcutArtworkZoom => 'Zoom in / out / fit';

  @override
  String get shortcutNovelToc => 'Contents & progress';

  @override
  String get shortcutNovelNavigate => 'Turn page / Scroll';

  @override
  String get searchBookmarkLocalFilterHint =>
      'Title and caption searches filter bookmarks locally on loaded results';

  @override
  String get searchExcludeTag => 'Exclude tag';

  @override
  String get searchInsertOr => 'Insert OR';

  @override
  String get searchHistoryPin => 'Pin';

  @override
  String get searchHistoryUnpin => 'Unpin';

  @override
  String get profileWorkTagPickerTitle => 'Filter works by tag';

  @override
  String get profileWorkTagSearchHint => 'Search tags or keyword';

  @override
  String get profileWorkTagClear => 'Clear filter';

  @override
  String get profileWorkTagLoadMore => 'Load more';

  @override
  String get downloadSubfolderMode => 'Subfolder grouping';

  @override
  String get downloadSubfolderNone => 'None (flat)';

  @override
  String get downloadSubfolderByArtist => 'By artist';

  @override
  String get downloadSubfolderByArtistAndSeries => 'By artist & series';

  @override
  String get downloadMultiPageSubfolder => 'Subfolder for multi-page works';

  @override
  String get downloadMultiPageSubfolderHint =>
      'Place multi-page artworks into a subfolder named by artwork ID';

  @override
  String get downloadPadPageNumbers => 'Zero-pad page numbers';

  @override
  String get downloadPadPageNumbersHint =>
      'Pad page numbers with leading zeros (e.g. _p00, _p01) so files stay in order';

  @override
  String get downloadAuthorSubfolderToggle => 'Save into artist subfolder';

  @override
  String downloadAuthorConfirmBodyWithUgoira(int works, int pages, int ugoira) {
    return 'Add $works artworks ($pages pages) and $ugoira ugoira to the download queue.';
  }

  @override
  String downloadAuthorIncludeUgoira(int count) {
    return 'Include ugoira ($count, export as GIF)';
  }

  @override
  String downloadAuthorUgoiraOnlyHint(int count) {
    return 'This artist only has $count ugoira works. Turn on the switch below to export them as GIFs.';
  }

  @override
  String get novelSaveOffline => 'Save to offline library';

  @override
  String get novelSavedOffline => 'Saved to offline library';

  @override
  String get novelSaveOfflineFailed => 'Offline save failed';

  @override
  String get novelExportTxt => 'Export TXT';

  @override
  String get novelExportTxtQueued => 'TXT export queued';

  @override
  String get novelExportTxtShared => 'TXT file shared';

  @override
  String get novelExportTxtFailed => 'TXT export failed';

  @override
  String get novelExportAndroidFolderRequired =>
      'Choose a folder to export TXT files';

  @override
  String get novelExportPickFolder => 'Choose folder';

  @override
  String get novelExportLocation => 'Novel save folder';

  @override
  String get novelExportFollowDownload => 'Not set separately (default)';

  @override
  String get novelExportNotSet => 'Not set (chosen when exporting TXT)';

  @override
  String novelExportFollowSummary(String location) {
    return 'Shared with images ($location)';
  }

  @override
  String get novelExportCustomFolder => 'Custom folder';

  @override
  String get novelSeriesSaveOffline => 'Save series offline';

  @override
  String get novelSeriesExportTxt => 'Export series TXT';

  @override
  String get novelSeriesExportMerged => 'Merge into one TXT';

  @override
  String get novelSeriesExportSplit => 'Export one TXT per chapter';

  @override
  String novelSeriesSavedWithSkipped(int saved, int skipped) {
    return 'Saved $saved episodes ($skipped unavailable skipped)';
  }

  @override
  String novelSeriesExportQueuedWithSkipped(int queued, int skipped) {
    return 'Queued $queued episodes ($skipped unavailable skipped)';
  }

  @override
  String get novelSeriesNoViewableChapters =>
      'No viewable episodes in this series';

  @override
  String get openInNewTab => 'Open in new tab';

  @override
  String get workspaceRootTab => 'Workspace';

  @override
  String get windowCloseTab => 'Close Tab';

  @override
  String get closeTabTooltip => 'Close tab';

  @override
  String get shortcutCloseTab => 'Close overlay or active tab';

  @override
  String get shortcutNextTab => 'Switch workspace tab';

  @override
  String get themeAccentPalette => 'Accent Color';

  @override
  String get themeColorStyle => 'Color Style';

  @override
  String get themePaletteSakura => 'Sakura';

  @override
  String get themePaletteAzure => 'Azure';

  @override
  String get themePaletteAmber => 'Amber';

  @override
  String get themePaletteEmerald => 'Emerald';

  @override
  String get themePaletteIris => 'Iris';

  @override
  String get themePaletteMonochrome => 'Graphite';

  @override
  String get themePaletteCustom => 'Custom';

  @override
  String get themeColorStyleVivid => 'Vivid';

  @override
  String get themeColorStyleTinted => 'Tinted';

  @override
  String get themeColorStyleSoft => 'Soft';

  @override
  String get themeColorStyleMonochrome => 'Mono';

  @override
  String get backButtonTooltip => 'Back';

  @override
  String get closeButtonTooltip => 'Close';

  @override
  String get showMenuTooltip => 'Show menu';

  @override
  String get modalBarrierDismissLabel => 'Dismiss';

  @override
  String get previousMonthTooltip => 'Previous month';

  @override
  String get nextMonthTooltip => 'Next month';

  @override
  String get expandedIconTapHint => 'Collapse';

  @override
  String get collapsedIconTapHint => 'Expand';

  @override
  String get licensesPageTitle => 'Licenses';

  @override
  String licensesPackageDetailText(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count licenses',
      one: '1 license',
    );
    return '$_temp0';
  }

  @override
  String tabLabel(int tabIndex, int tabCount) {
    return 'Tab $tabIndex of $tabCount';
  }

  @override
  String get pageSearchHint => 'Search this page…';

  @override
  String get clearSearchTooltip => 'Clear search';

  @override
  String get themeGlassMaterial => 'Liquid Glass';

  @override
  String get themeGlassMaterialHint =>
      'Applies only to floating chrome capsules; off by default to preserve artwork contrast';

  @override
  String get themeGlassNone => 'Off';

  @override
  String get themeGlassStandard => 'Standard';

  @override
  String get themeGlassUltra => 'Ultra';

  @override
  String get themeTabTransition => 'Tab Transition';

  @override
  String get themeTabTransitionSlide => 'Slide';

  @override
  String get themeTabTransitionFade => 'Fade';

  @override
  String get themeTabTransitionNone => 'None';

  @override
  String get themeCustomColorTitle => 'Custom Accent';

  @override
  String get themeCustomColorGrid => 'Grid';

  @override
  String get themeCustomColorSpectrum => 'Spectrum';

  @override
  String get themeCustomColorSliders => 'Sliders';

  @override
  String get themeCustomColorHexLabel => 'HEX Color';

  @override
  String get themeCustomColorReset => 'Reset';

  @override
  String get themeStudioPreviewLabel => 'Live Interactive Preview';

  @override
  String get themeStudioTabGallery => 'Gallery';

  @override
  String get themeStudioTabSettings => 'Settings';

  @override
  String get recommendationMode => 'Recommendation mode';

  @override
  String get recommendationModeOfficial => 'Official';

  @override
  String get recommendationModePersonalized => 'Personalized';

  @override
  String get recommendationModeOfficialActive => 'Recommendations: Official';

  @override
  String get recommendationModePersonalizedActive =>
      'Recommendations: Personalized';

  @override
  String get recommendationExploration => 'Exploration balance';

  @override
  String get recommendationExplorationFocused => 'Focused';

  @override
  String get recommendationExplorationBalanced => 'Balanced';

  @override
  String get recommendationExplorationExplore => 'Explore more';

  @override
  String get recommendationProfileSettings => 'Taste profile';

  @override
  String get recommendationManagePreferences => 'Manage preferences';

  @override
  String get cardActionNotInterested => 'Not interested';

  @override
  String get cardActionUndoNotInterested => 'Undo not interested';

  @override
  String get notInterestedApplied => 'You\'ll see fewer works like this';

  @override
  String get notInterestedRemoved => 'Removed from not interested';

  @override
  String get notInterestedFailed =>
      'Couldn\'t update recommendation preference';

  @override
  String get recommendationProfileTagsSection => 'Preferred tags';

  @override
  String get recommendationProfileAuthorsSection => 'Preferred artists';

  @override
  String get recommendationProfileDislikesSection => 'Not interested';

  @override
  String get recommendationProfileMaintenanceSection => 'Profile data';

  @override
  String get recommendationEmptyTags =>
      'No preferred tags yet. Browse or bookmark works to build your profile.';

  @override
  String get recommendationEmptyAuthors => 'No preferred artists yet.';

  @override
  String get recommendationEmptyDislikes => 'No not-interested items.';

  @override
  String get recommendationSignedOutHint =>
      'Sign in to view and manage your local taste profile.';

  @override
  String get recommendationRemove => 'Remove';

  @override
  String get recommendationRestore => 'Restore';

  @override
  String get recommendationTagRemoved => 'Removed tag preference';

  @override
  String get recommendationAuthorRemoved => 'Removed artist preference';

  @override
  String get recommendationDislikeRestored => 'Restored to recommendations';

  @override
  String get recommendationRebuildProfile => 'Rebuild from local history';

  @override
  String get recommendationRebuildHint =>
      'Recompute taste weights from history and watch later.';

  @override
  String get recommendationRebuildDone => 'Taste profile rebuilt';

  @override
  String get recommendationRebuildFailed => 'Couldn\'t rebuild taste profile';

  @override
  String get recommendationClearData => 'Clear recommendation data';

  @override
  String get recommendationClearConfirmTitle =>
      'Clear local recommendation data?';

  @override
  String get recommendationClearConfirmBody =>
      'Removes taste weights, not-interested items, and local caches for this account. Bookmarks and history stay untouched.';

  @override
  String get recommendationClearDone => 'Recommendation data cleared';

  @override
  String get recommendationClearFailed => 'Couldn\'t clear recommendation data';

  @override
  String get recommendationProfileLoadFailed => 'Couldn\'t load taste profile';
}
