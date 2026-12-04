// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get networkDohEndpointsInvalid => 'Недопустимый список DoH-адресов';

  @override
  String get welcome1 => 'Спасибо за использование Parfait';

  @override
  String get welcome2 => 'Настроим приложение для начала';

  @override
  String get start => 'Начать';

  @override
  String get selectLanguage => 'Выберите язык';

  @override
  String get next => 'Далее';

  @override
  String get dark => 'Тёмный';

  @override
  String get light => 'Светлый';

  @override
  String get system => 'Как в системе';

  @override
  String get loginTitle => 'Вход или регистрация';

  @override
  String get loginProxyNoticeTitle => 'Внимание';

  @override
  String get loginProxyNoticeBody =>
      'Из-за ограничений сети перед входом или регистрацией включите системный или внешний прокси. Parfait не содержит встроенного прокси.';

  @override
  String get loginProxyNoticeCancel => 'Отмена';

  @override
  String get loginProxyNoticeContinue => 'Прокси включён';

  @override
  String get register => 'Регистрация';

  @override
  String get login => 'Вход';

  @override
  String get loginPageClosed => 'Страница закрыта. Откройте её снова.';

  @override
  String get loginCallbackInvalid =>
      'Недействительная ссылка или код входа. Повторите попытку.';

  @override
  String loginNetworkError(String status) {
    return 'Сетевая ошибка (HTTP $status)';
  }

  @override
  String get loginPageLoadFailed => 'Не удалось загрузить страницу';

  @override
  String get loginWebView2Missing =>
      'Для входа требуется WebView2 Runtime, который не обнаружен в системе. Установите его и откройте страницу заново.';

  @override
  String get loginInstallWebView2 => 'Установить WebView2 Runtime';

  @override
  String get loginReload => 'Перезагрузить';

  @override
  String get loginRestart => 'Войти снова';

  @override
  String get loginFailed => 'Не удалось войти';

  @override
  String get loginExternalTitle => 'Завершите вход в браузере';

  @override
  String get loginExternalDescription =>
      'Завершите вход в системном браузере, затем вставьте ниже ссылку перенаправления pixiv:// или код авторизации.';

  @override
  String get loginCallbackHint =>
      'pixiv://account/login?code=… или код авторизации';

  @override
  String get loginPasteCallback => 'Вставить ссылку входа или код';

  @override
  String get loginCompleteButton => 'Завершить вход';

  @override
  String get loginBrowserLaunchFailed => 'Не удалось открыть системный браузер';

  @override
  String get networkCompatibility => 'Совместимость с официальной сетью Pixiv';

  @override
  String get networkCompatibilityHint =>
      'Когда включено, к официальным доменам Pixiv приложение подключается тем из способов, который работает: напрямую или через режимы совместимости (зашифрованный DNS, ECH, без SNI), и запоминает успешный. Все подключения проверяют сертификаты; выключите переключатель, чтобы использовать только прямое подключение. Другой трафик не проксируется.';

  @override
  String get useLoginWithClipboard => 'Войти с данными из буфера обмена';

  @override
  String get accountTransferExportTitle => 'Экспорт учётных данных аккаунта';

  @override
  String get accountTransferWarning =>
      'Учётные данные лежат в буфере обмена открытым текстом и могут быть прочитаны другими приложениями; этот формат не обеспечивает шифрование или аутентификацию отправителя. После вставки очистите буфер сами.';

  @override
  String get accountTransferSensitiveWarning =>
      'Это устройство не поддерживает пометку буфера как конфиденциального (только Android 13+), поэтому учётные данные не будут помечены. Вставьте их как можно скорее.';

  @override
  String get accountTransferCopied =>
      'Данные для переноса аккаунта скопированы. Скоро вставьте их на целевом устройстве; буфер очистится, когда вы вернётесь в Parfait через 5 минут.';

  @override
  String get accountTransferImported => 'Перенос аккаунта выполнен';

  @override
  String get accountTransferClipboardReplaced =>
      'Аккаунт импортирован; буфер обмена заменён, поэтому он не очищен.';

  @override
  String get accountTransferCorrupt =>
      'Данные аккаунта в буфере повреждены или не поддерживаются';

  @override
  String get accountTransferCredentialInvalid =>
      'Учетные данные аккаунта недействительны; войдите или скопируйте снова';

  @override
  String get accountTransferVerificationUnavailable =>
      'Проверка учетных данных Pixiv временно недоступна';

  @override
  String get accountTransferNoAccount =>
      'Нет вошедшего аккаунта для копирования';

  @override
  String get accountTransferCredentialUnavailable =>
      'Текущие учетные данные недоступны; войдите снова';

  @override
  String get accountTransferClipboardUnavailable => 'Буфер обмена недоступен';

  @override
  String get accountTransferStorageFailure =>
      'Запись переноса аккаунта не удалось безопасно сохранить';

  @override
  String get loginAgree => 'Входя в систему, вы принимаете';

  @override
  String get userAgreement => '«Пользовательское соглашение Parfait»';

  @override
  String get agreementTitle => 'Соглашение Parfait';

  @override
  String get agreementIntro =>
      'Спасибо за использование Parfait. Используя приложение, вы подтверждаете, что прочитали и приняли эти условия. Если вы не согласны, прекратите использование.';

  @override
  String get agreementServiceTitle => 'О сервисе';

  @override
  String get agreementServiceBody =>
      'Parfait — неофициальный сторонний клиент Pixiv с открытым исходным кодом, не связанный с Pixiv Inc. Исходный код опубликован под лицензией AGPL-3.0.\n\nПриложение не предоставляет собственного контента: все работы и профили загружаются с Pixiv.';

  @override
  String get agreementAccountTitle => 'Аккаунт и вход';

  @override
  String get agreementAccountBody =>
      'Регистрация и вход выполняются на официальных страницах Pixiv, открытых внутри приложения; приложение не читает и не сохраняет ваш пароль. Учётные данные, полученные после входа, хранятся в защищённом хранилище системы.\n\n«Экспорт учётных данных аккаунта» помещает учётные данные в системный буфер обмена открытым текстом: на Android 13 и новее они помечаются как конфиденциальные. Parfait очищает буфер, когда вы возвращаетесь в приложение через 5 минут, но это не гарантировано, поэтому после вставки очистите буфер сами. Используйте эту функцию только между своими устройствами.\n\nСоответствует ли использование стороннего клиента правилам Pixiv, решаете вы сами, и ответственность за возможные ограничения аккаунта лежит на вас.';

  @override
  String get agreementUsageTitle => 'Правила использования';

  @override
  String get agreementUsageBody =>
      'Соблюдайте законы вашей страны и Условия использования Pixiv. Не используйте приложение для массового сбора данных, автоматической накрутки просмотров или закладок, преследования других людей или иных действий, вредящих Pixiv и авторам.\n\nКонтент с возрастными ограничениями показывается согласно настройкам вашего аккаунта Pixiv; несовершеннолетним его просматривать запрещено.';

  @override
  String get agreementContentTitle => 'Контент и авторские права';

  @override
  String get agreementContentBody =>
      'Работы, комментарии, профили и другой контент принадлежат соответствующим правообладателям. Загрузки предназначены только для личного хранения; для публикации в других местах или распространения нужно разрешение правообладателя.';

  @override
  String get agreementNetworkTitle => 'Сетевой доступ';

  @override
  String get agreementNetworkBody =>
      'В сетевом режиме «Авто» (по умолчанию) при обращении к официальным доменам Pixiv (API, вход, веб-страницы, изображения) приложение выбирает работающий из следующих способов подключения, запоминает успешный и в дальнейшем использует его в первую очередь:\n• рукопожатие с шифрованием ECH через Cloudflare;\n• подключение к адресам, полученным через зашифрованный DNS (по умолчанию Cloudflare и Google); конфигурация ECH запрашивается у Alibaba DNS;\n• только для изображений — подключение без SNI к адресам серверов изображений Pixiv — встроенным, найденным через зашифрованный DNS и проверенным или ранее работавшим;\n• обычное прямое подключение системы.\nВсе эти способы проверяют сертификаты. Для изображений запомненный способ не используется: для каждой сети приложение учитывает, насколько быстро и надёжно каждый способ их загружал, выбирает самый быстрый и иногда пробует другие при предзагрузке. В новой сети, а также если обычные адреса Cloudflare загружают изображения медленно, приложение пробует несколько других адресов Cloudflare, по одному небольшому изображению на каждый, и оставляет те, что работают быстрее или ведут в другой дата-центр Cloudflare. Сети различаются по коду мобильного оператора или по хешу адресов Wi-Fi-роутера; эти данные хранятся только на устройстве.\n\nЧтобы использовать только прямое подключение системы, выберите «Только прямое» в разделе «Настройки → Сеть → Режим сети» — это отключит все перечисленные способы совместимости.\n\nИсточник изображений по умолчанию — «Авто»: приложение сравнивает скорость официальных серверов изображений и сторонних зеркал (i.pixiv.re, i.pixiv.nl, i.pixiv.cat) и использует самый быстрый. При загрузке через зеркало его владелец видит адреса запрашиваемых изображений и ваш IP-адрес. Закрепить официальный источник можно в разделе «Настройки → Сеть → Источник изображений».\n\nПриложение не проксирует другой трафик и не гарантирует доступность сети, неизменность API и бесперебойную работу сервисов.';

  @override
  String get agreementThirdPartyTitle => 'Сторонние сервисы';

  @override
  String get agreementThirdPartyBody =>
      'К этим сервисам приложение обращается только при использовании соответствующей функции:\n• перевод комментариев и новелл (по умолчанию выключен): исходный текст отправляется в выбранный вами Google Переводчик, Baidu Translate, Bilibili Index Translate (публичный API) или указанный вами OpenAI-совместимый сервис;\n• поиск по изображению: выбранное изображение загружается в выбранный вами сервис — SauceNAO, iqdb, ascii2d или TinEye.\n\nСтраницы входа предоставляет Pixiv; они могут загружать сторонние ресурсы, которые использует Pixiv (например, проверку CAPTCHA).\n\nПроверка обновлений: приложение автоматически запрашивает файл версий на GitHub не чаще одного раза в 24 часа; версия из F-Droid обновления не проверяет.';

  @override
  String get agreementPrivacyTitle => 'Конфиденциальность и локальные данные';

  @override
  String get agreementPrivacyBody =>
      'Настройки, кэш, история просмотров, «Посмотреть позже» и загруженные файлы хранятся на этом устройстве. В приложении нет аналитики, рекламы и отправки отчётов о сбоях; ваши данные не отправляются на серверы разработчика.\n\nЖурналы сбоев хранятся только на устройстве; поделиться ими или нет, решаете вы через «Профиль → О приложении → Экспорт логов».\n\nУдаление приложения или очистка его данных удаляет всё это (кроме загрузок, сохранённых в общие папки).';

  @override
  String get agreementDisclaimerTitle => 'Отказ от ответственности';

  @override
  String get agreementDisclaimerBody =>
      'Приложение предоставляется «как есть», без гарантий отсутствия ошибок или постоянной доступности. В пределах, допускаемых законом, автор не несёт ответственности за потерю контента, сбои доступа или иные убытки, вызванные сетью, аккаунтами, сторонними сервисами или форс-мажором.';

  @override
  String get agreementUpdatesTitle => 'Изменения соглашения';

  @override
  String get agreementUpdates =>
      'Соглашение может меняться вслед за функциями приложения или законодательством; продолжая пользоваться приложением после изменений, вы принимаете обновлённое соглашение.';

  @override
  String get settingsTitle => 'Настройки';

  @override
  String get settingsSearchHint => 'Поиск настроек';

  @override
  String get settingsSearchEmpty => 'Ничего не найдено';

  @override
  String get settingsGroupAppearance => 'Внешний вид';

  @override
  String get settingsGroupNetwork => 'Сеть и загрузки';

  @override
  String get settingsGroupBrowse => 'Просмотр';

  @override
  String get settingsGroupLibrary => 'Моё';

  @override
  String get settingsGroupDeveloper => 'Разработчику';

  @override
  String get developerOptionsUnlocked => 'Режим разработчика включён';

  @override
  String developerOptionsCountdown(int count) {
    return 'Ещё $count нажатий до режима разработчика';
  }

  @override
  String get settingsGroupData => 'Данные';

  @override
  String get accountSettings => 'Аккаунт';

  @override
  String get networkSettings => 'Сеть';

  @override
  String get networkMode => 'Совместимость с официальной сетью Pixiv';

  @override
  String get networkModeListTitle => 'Режим сети';

  @override
  String get networkModeAutomatic => 'Авто';

  @override
  String get networkModeAutomaticHint =>
      'Автоматически выбирает рабочее подключение.';

  @override
  String get networkModeDirectOnly => 'Только прямое';

  @override
  String get networkModeDirectOnlyHint =>
      'Только прямое системное подключение; если прямой доступ работает.';

  @override
  String get networkModeCompatPrefer => 'Сначала совместимые маршруты';

  @override
  String get networkModeCompatPreferHint =>
      'Сначала совместимые каналы, прямое — как запасной вариант; если прямой доступ заблокирован.';

  @override
  String get networkEffectiveRoutes => 'Текущие маршруты';

  @override
  String get networkEffectiveRoutesEmpty => 'Маршрутов пока нет';

  @override
  String get networkRouteForImages => 'Загрузка изображений';

  @override
  String get networkRouteKindDirect => 'Напрямую';

  @override
  String get networkRouteKindCompat => 'Совместимый канал';

  @override
  String get networkImageRouteOrigin => 'Сервер Pixiv';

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
    return 'Загрузка изображений · ~$seconds с на 100 КБ · сбоев $percent%';
  }

  @override
  String get networkImageRouteInUse => 'Используется';

  @override
  String get networkThirdParty => 'Доступность сторонних сервисов';

  @override
  String get networkReachable => 'Доступно';

  @override
  String get networkUnreachable => 'Недоступно';

  @override
  String get networkChecking => 'Проверка…';

  @override
  String get networkAdvanced => 'Дополнительно';

  @override
  String get networkAdvancedReset => 'Сбросить';

  @override
  String get networkAdvancedResetConfirm =>
      'Сбрасывает DoH-эндпоинты и ECH-фронт до значений по умолчанию.';

  @override
  String get networkDoh => 'Использовать DoH для строгого резерва';

  @override
  String get networkDohHint =>
      'Включено: резервный уровень резолвит через DoH (по умолчанию Cloudflare DoH: доменные эндпоинты привязаны к статическим Anycast IP — никакого отравленного системного DNS; кастомные эндпоинты резолвят свои хосты); выключено — системный DNS.';

  @override
  String get networkDohEndpoints => 'DoH-эндпоинты';

  @override
  String get networkDohEndpointsHint => 'https URL через запятую';

  @override
  String get networkEchFrontHost => 'ECH-фронт-хост';

  @override
  String get networkEchFrontHostHint =>
      'Домен, у которого запрашивается HTTPS RR с ECH config (по умолчанию cloudflare-ech.com)';

  @override
  String get networkEchHostInvalid => 'Неверное имя фронт-хоста';

  @override
  String get networkProbe => 'Многоуровневый зонд связи';

  @override
  String get networkProbeTitle => 'Многоуровневый зонд связи';

  @override
  String get frameProbeTitle => 'Зонд кадров';

  @override
  String get frameProbeHint =>
      'Записывает время кадров при прокрутке. Можно уйти со страницы, прокрутить нужный экран, вернуться и остановить запись, затем скопировать отчёт. Только debug/profile-сборки.';

  @override
  String get heroAnomalyTitle => 'Аномалии Hero';

  @override
  String get heroAnomalyHint =>
      'Перелёты изображения, которые начинаются или заканчиваются не на карточке, записываются здесь (последние 20). Скопируйте их для разработчика.';

  @override
  String get heroAnomalyEmpty => 'Записей нет';

  @override
  String get heroAnomalyRecorded => 'Аномалия Hero записана';

  @override
  String get heroAnomalyClear => 'Очистить журнал';

  @override
  String get frameProbeStart => 'Начать запись';

  @override
  String get frameProbeRecording => 'Запись';

  @override
  String get frameProbeCapHint =>
      'Достигнут лимит кадров — самые старые отбрасываются.';

  @override
  String get frameProbeStop => 'Стоп';

  @override
  String get networkProbeRun => 'Запустить зонд';

  @override
  String get networkProbeRunning => 'Проверка…';

  @override
  String get networkProbeNotRun => 'Ещё не запущен';

  @override
  String get networkProbeHostFailed => 'Проверка хоста не удалась';

  @override
  String get networkProbeCopied => 'Отчёт скопирован';

  @override
  String get networkProbeDnsDiff =>
      'Дополнительно: системный DNS и DoH не имеют общих публичных адресов.';

  @override
  String get networkProbeStepSystemDns => 'Системный DNS';

  @override
  String get networkProbeStepDoh => 'DoH';

  @override
  String get networkProbeStepTcp => 'TCP';

  @override
  String get networkProbeStepTls => 'TLS';

  @override
  String get networkProbeStepHttp => 'Минимальный запрос';

  @override
  String get networkProbeStepEch => 'ECH';

  @override
  String get networkProbeStepNoSni => 'Пустой SNI';

  @override
  String get networkProbeStepOk => 'Успешно';

  @override
  String get networkProbeStepFailed => 'Ошибка';

  @override
  String get networkProbeStepSkipped => 'Пропущено';

  @override
  String get networkProbeConclusionAllReachable => 'Доступен';

  @override
  String get networkProbeConclusionDnsPolluted => 'Загрязнение DNS';

  @override
  String get networkProbeConclusionSniBlocked => 'SNI заблокирован';

  @override
  String get networkProbeConclusionEchAvailable => 'Используйте ECH';

  @override
  String get networkProbeConclusionNoSniAvailable => 'Используйте пустой SNI';

  @override
  String get networkProbeConclusionIpBlackholed => 'IP недоступен';

  @override
  String get networkProbeConclusionAppLayer => 'Прикладной уровень';

  @override
  String get networkProbeConclusionInconclusive => 'Неопределённо';

  @override
  String get networkProbeOverview => 'Обзор';

  @override
  String get networkProbeWorst => 'Худший';

  @override
  String get networkProbeDetails => 'Подробности';

  @override
  String get networkProbeAdviceAllReachable =>
      'Все хосты доступны — менять ничего не нужно.';

  @override
  String get networkProbeAdviceEchAvailable =>
      'ECH доступен — режим «Авто» или «Сначала совместимые маршруты» его использует.';

  @override
  String get networkProbeAdviceNoSniAvailable =>
      'Пустой SNI доступен — режим «Сначала совместимые маршруты» будет его использовать.';

  @override
  String get networkProbeAdviceSniBlocked =>
      'Реальный SNI заблокирован — попробуйте режим «Сначала совместимые маршруты».';

  @override
  String get networkProbeAdviceDnsPolluted =>
      'Системный DNS загрязнён — включённый DoH это обходит.';

  @override
  String get networkProbeAdviceIpBlackholed =>
      'IP-адреса в чёрной дыре — приложение это не обойдёт; смените сеть.';

  @override
  String get networkProbeAdviceAppLayer =>
      'Транспорт в порядке — сбой на уровне приложения; скопируйте отчёт для отзыва.';

  @override
  String get networkProbeAdviceInconclusive =>
      'Не удалось определить — попробуйте другую сеть или повторите позже.';

  @override
  String get networkProbeApplyCompat => 'Переключить на совместимые маршруты';

  @override
  String get networkProbeEnableDoh => 'Включить DoH';

  @override
  String get copy => 'Копировать';

  @override
  String get themeSettings => 'Тема';

  @override
  String get followSystemColors => 'Системные цвета';

  @override
  String get followSystemColorsHint =>
      'Цвет темы берётся из обоев или системного акцента';

  @override
  String get followSystemColorsUnavailable => 'Недоступно в этой системе';

  @override
  String get pureBlackDarkMode => 'Чисто чёрная тёмная тема';

  @override
  String get pureBlackDarkModeHint =>
      'Использовать чисто чёрный фон в тёмной теме для OLED-экранов';

  @override
  String get floatingBottomBar => 'Плавающая нижняя панель';

  @override
  String get floatingBottomBarHint =>
      'Отображать нижнюю панель в виде парящей капсулы';

  @override
  String get languageSettings => 'Язык';

  @override
  String get translateSettings => 'Перевод';

  @override
  String get browseSettings => 'Настройки просмотра';

  @override
  String get navigationSettings => 'Навигация и макет';

  @override
  String get settingsBrowseHint => 'Локальное скрытие, качество изображений';

  @override
  String get settingsNavigationHint => 'Категории рейтинга';

  @override
  String get downloadSettings => 'Настройки загрузки';

  @override
  String get historySettings => 'История';

  @override
  String get historyRecordLocal => 'Сохранять историю на устройстве';

  @override
  String get historyRecordPixiv => 'Записывать в историю Pixiv';

  @override
  String get historyEmpty => 'История просмотров пуста';

  @override
  String historyEmptyRecordingOff(String setting) {
    return '«$setting» выключено';
  }

  @override
  String get historyTurnOnRecording => 'Включить';

  @override
  String get historyLoadFailed => 'Не удалось загрузить историю';

  @override
  String get historyDelete => 'Удалить историю';

  @override
  String get historyDeleteAll => 'Удалить всю историю';

  @override
  String get historyDeleteHint => 'Удалённую историю нельзя восстановить.';

  @override
  String get historySearchHint => 'Название, автор, тег, ID';

  @override
  String get historyFilterAll => 'Все';

  @override
  String get historyFilterEmpty => 'Нет совпадений';

  @override
  String get historyClearFilter => 'Сбросить';

  @override
  String get downloaderSettings => 'Загрузки';

  @override
  String get aboutSettings => 'О приложении';

  @override
  String get signedOut => 'Не выполнен вход';

  @override
  String get currentAccount => 'Текущий аккаунт';

  @override
  String get accountId => 'ID аккаунта';

  @override
  String get reauthRequired => 'Требуется повторный вход';

  @override
  String get accountProfile => 'Профиль';

  @override
  String get accountReadFailed => 'Не удалось прочитать состояние аккаунта';

  @override
  String get dismiss => 'Понятно';

  @override
  String get profileEditTitle => 'Редактировать профиль';

  @override
  String get profileEditLoadFailed => 'Не удалось загрузить профиль';

  @override
  String get profileEditUnavailable =>
      'Сейчас нельзя изменить профиль. Войдите снова и повторите попытку.';

  @override
  String get profileEditNoChanges => 'Нет изменений для сохранения';

  @override
  String get profileEditSaveFailed =>
      'Не удалось сохранить профиль. Попробуйте ещё раз.';

  @override
  String get profileEditConfirmed => 'Профиль подтверждён и синхронизирован.';

  @override
  String get profileEditDisplayName => 'Имя';

  @override
  String get profileEditComment => 'О себе';

  @override
  String get profileEditWebpage => 'Веб-страница';

  @override
  String get profileEditAvatar => 'Аватар';

  @override
  String get profileEditBackground => 'Фоновое изображение';

  @override
  String get profileEditFieldUnsupported => 'Это поле сейчас нельзя изменить';

  @override
  String get profileEditImageChoose => 'Выберите поддерживаемое изображение';

  @override
  String get profileEditImageFailed => 'Не удалось обработать изображение';

  @override
  String get profileEditChooseImage => 'Выбрать изображение';

  @override
  String get profileChangeAvatar => 'Сменить аватар';

  @override
  String get profileChangeBackground => 'Сменить фон';

  @override
  String get profileEditSave => 'Сохранить профиль';

  @override
  String get profileEditLeaveTitle => 'Отменить несохранённые изменения?';

  @override
  String get profileEditLeaveDetail =>
      'Изменения ещё не отправлены и будут потеряны.';

  @override
  String get profileEditLeaveConfirm => 'Отменить изменения';

  @override
  String get accountManagement => 'Управление аккаунтами';

  @override
  String get addAccount => 'Добавить аккаунт';

  @override
  String get accountSwitching => 'Переключение…';

  @override
  String get removeAccount => 'Удалить аккаунт';

  @override
  String get removeAccountConfirm => 'Удалить этот аккаунт?';

  @override
  String get noAccounts => 'Нет аккаунтов';

  @override
  String get profileReadOnly =>
      'Здесь показаны сохранённые данные аккаунта. Полное редактирование профиля предоставляет модуль профиля.';

  @override
  String get serverDisplaySettings => 'Настройки показа аккаунта';

  @override
  String get accountSignedIn => 'Выполнен вход';

  @override
  String get serverShowAi => 'Показывать AI-работы';

  @override
  String get serverRestrictedMode => 'Ограниченный режим';

  @override
  String get serverDisplayLoadFailed =>
      'Не удалось загрузить серверные настройки';

  @override
  String get serverDisplayWriteFailed =>
      'Не удалось сохранить настройку на сервере';

  @override
  String get backupSettings => 'Резервная копия';

  @override
  String get backupHint => 'Настройки, список скрытого, история просмотра';

  @override
  String get backupExport => 'Экспортировать копию';

  @override
  String backupExported(String name) {
    return 'Сохранено: $name';
  }

  @override
  String get backupExportFailed => 'Не удалось экспортировать';

  @override
  String get backupImport => 'Импортировать копию';

  @override
  String get backupImportInvalid => 'Недействительный файл резервной копии';

  @override
  String get backupImportFailed => 'Не удалось импортировать';

  @override
  String importFileTooLarge(int limitMb) {
    return 'Файл больше $limitMb МБ';
  }

  @override
  String get backupImportStrategyTitle => 'Способ импорта';

  @override
  String backupImportPrompt(
    int tags,
    int users,
    int works,
    int history,
    String account,
  ) {
    return 'В файле: скрытых тегов $tags, пользователей $users, скрытых работ $works, записей истории $history.\nЭкспортировано аккаунтом: $account';
  }

  @override
  String get backupImportOverwriteNote =>
      'Замена сначала очищает локальную историю текущего аккаунта и заменяет весь локальный список скрытого (метки, пользователи, работы) и настройки данными из файла.';

  @override
  String get backupMerge => 'Объединить';

  @override
  String get backupOverwrite => 'Заменить';

  @override
  String get backupMergeHint =>
      'Сохранить текущие данные и добавить содержимое файла';

  @override
  String get backupOverwriteHint =>
      'Заменить локальные данные содержимым файла';

  @override
  String backupImportMergeConfirmTitle(
    int tags,
    int users,
    int works,
    int history,
  ) {
    return 'Будет добавлено: меток $tags, пользователей $users, работ $works, записей истории $history';
  }

  @override
  String get backupImportOverwriteConfirmTitle =>
      'Локальная история будет очищена; список скрытого и настройки будут заменены данными из файла';

  @override
  String backupImportDone(int tags, int users, int works, int history) {
    return 'Импортировано: изменений меток $tags, пользователей $users, работ $works, история: $history';
  }

  @override
  String get imageSource => 'Источник изображений';

  @override
  String get imageSourceNormal => 'Официальный';

  @override
  String get imageSourcePixivCat => 'зеркало pixiv.cat';

  @override
  String get imageSourcePixivRe => 'зеркало pixiv.re';

  @override
  String get imageSourcePixivNl => 'зеркало pixiv.nl';

  @override
  String get imageSourceCustom => 'Свой обратный прокси';

  @override
  String get imageSourceCustomHint =>
      'https://host[/path], например https://i.pixiv.cat';

  @override
  String get imageSourceCustomUnset => 'Не настроено';

  @override
  String get imageSourceCustomInvalid =>
      'Недопустимый источник: нужны https, DNS-имя и порт 443';

  @override
  String get imageSourceApplyAndTest => 'Применить и проверить';

  @override
  String imageSourceTestOk(String code) {
    return 'Зеркало доступно (HTTP $code)';
  }

  @override
  String get imageSourceTestFailed => 'Проверка зеркала не удалась';

  @override
  String get imageSourceUnreachableMainland =>
      'Обычно недоступно из сетей материкового Китая';

  @override
  String get imageSourceAuto => 'Авто (по умолчанию, замер для этой сети)';

  @override
  String imageSourceAutoWinner(String host) {
    return 'Текущее: $host';
  }

  @override
  String get imageSourceAutoPending => 'Ещё не измерено — прямая загрузка';

  @override
  String get previewQuality => 'Качество предпросмотра';

  @override
  String get viewQuality => 'Качество просмотра';

  @override
  String get detailQuality => 'Качество картинки в детальной странице';

  @override
  String get novelImageQuality => 'Качество иллюстраций в новеллах';

  @override
  String get feedDensity => 'Плотность сетки';

  @override
  String get feedDensityCompact => 'Компактная';

  @override
  String get feedDensityStandard => 'Обычная';

  @override
  String get feedDensityComfortable => 'Свободная';

  @override
  String get desktopDetailMode => 'Просмотр работы на ПК';

  @override
  String get desktopDetailModeModal => 'Большое окно';

  @override
  String get desktopDetailModeInspector => 'Боковая панель';

  @override
  String get qualityMedium => 'Среднее';

  @override
  String get qualityLarge => 'Большое';

  @override
  String get qualityOriginal => 'Оригинал';

  @override
  String get scaleQuality => 'Качество просмотра (оригинал)';

  @override
  String get blockR18 => 'Локально скрывать работы R-18';

  @override
  String get blockAI => 'Локально скрывать работы AI';

  @override
  String get hideMuted => 'Скрывать заглушенные работы';

  @override
  String get hideMutedHint =>
      'Если выключено, заглушенные работы показываются размытыми карточками; нажатие временно показывает их';

  @override
  String get mutedContent => 'Заглушено';

  @override
  String get mutedItemsSettings => 'Заглушенные';

  @override
  String get mutedTagsSection => 'Теги';

  @override
  String get mutedUsersSection => 'Пользователи';

  @override
  String get mutedWorksSection => 'Работы';

  @override
  String get mutedEmpty => 'Ничего не заглушено';

  @override
  String get muteTagInputHint => 'Тег для заглушения';

  @override
  String get muteWork => 'Заглушить работу';

  @override
  String get unmuteWork => 'Снять заглушение работы';

  @override
  String get muteAuthor => 'Заглушить автора';

  @override
  String get unmuteAuthor => 'Снять заглушение автора';

  @override
  String get unmuteTag => 'Снять заглушение';

  @override
  String get muteFailed => 'Ошибка заглушения';

  @override
  String get reduceMotion => 'Меньше анимаций';

  @override
  String get reduceMotionHint =>
      'Отключить декоративную анимацию: переходы страниц, появление списков и отклик на нажатие';

  @override
  String get pressFeedback => 'Отклик на нажатие';

  @override
  String get pressFeedbackHint => 'Карточки слегка уменьшаются при нажатии';

  @override
  String get animationSpeed => 'Скорость анимации';

  @override
  String get animationSpeedFast => 'Быстро';

  @override
  String get animationSpeedNormal => 'Стандартно';

  @override
  String get animationSpeedSlow => 'Медленно';

  @override
  String get motionSettings => 'Анимация и отклик';

  @override
  String get motionAnimation => 'Анимация';

  @override
  String get motionHaptics => 'Тактильный отклик';

  @override
  String get maxDownloadCount => 'Максимум параллельных загрузок';

  @override
  String get namingRule => 'Правило имени файла';

  @override
  String get namingRuleHint => 'Пусто — использовать имя по умолчанию';

  @override
  String get saveFolder => 'Папка сохранения';

  @override
  String get saveLocation => 'Место сохранения';

  @override
  String get saveLocationAlbum => 'Альбом';

  @override
  String get saveLocationPixivAlbum => 'Альбом Parfait (по умолчанию)';

  @override
  String get saveLocationCustomAlbum => 'Имя своего альбома';

  @override
  String get saveLocationCustomAlbumHint =>
      'Только буквы, цифры, кириллица и _';

  @override
  String get saveLocationAlbumInvalid => 'Недопустимое имя альбома';

  @override
  String get saveLocationSafFolder => 'Папка (системный выбор каталога)';

  @override
  String get safStorageInternal => 'Внутренняя память';

  @override
  String safStorageSdCard(String volume) {
    return 'SD-карта ($volume)';
  }

  @override
  String get saveLocationUriCopied => 'Адрес папки скопирован';

  @override
  String get saveLocationDesktopFolder => 'Папка по умолчанию';

  @override
  String get saveLocationDesktopDefaultFolder => 'Папка Parfait (по умолчанию)';

  @override
  String get saveLocationDesktopCustomSubfolder => 'Имя подпапки';

  @override
  String get saveLocationDesktopCustomFolder => 'Выбранная папка';

  @override
  String get saveLocationMacosBookmarkLabel => 'Разрешённая папка';

  @override
  String get saveLocationPathCopied => 'Путь к папке скопирован';

  @override
  String get namingPreset => 'Пресет имени файла';

  @override
  String get downloadGroupTasks => 'Задачи';

  @override
  String get downloadGroupImages => 'Изображения и альбом';

  @override
  String get downloadGroupNovels => 'Романы';

  @override
  String get namingPresetId => 'ID работы (по умолчанию)';

  @override
  String get namingPresetArtistTitleId => 'Автор - название - ID';

  @override
  String get namingPresetTitleId => 'Название - ID';

  @override
  String get namingPresetCustom => 'Пользовательский шаблон';

  @override
  String get namingTemplate => 'Шаблон имени';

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
      'Шаблон содержит недопустимые переменные или символы';

  @override
  String get namingPreview => 'Предпросмотр';

  @override
  String get namingVarArtist => 'Имя автора';

  @override
  String get namingVarTitle => 'Название';

  @override
  String get namingVarId => 'ID работы';

  @override
  String get namingVarAuthorId => 'ID автора';

  @override
  String get namingVarPage => 'Страница (с 0)';

  @override
  String get namingVarPage1 => 'Страница (с 1)';

  @override
  String get namingVarPages => 'Всего страниц';

  @override
  String get namingVarExt => 'Расширение';

  @override
  String get namingVarW => 'Ширина';

  @override
  String get namingVarH => 'Высота';

  @override
  String get namingVarDate => 'Дата';

  @override
  String get namingVarCreated => 'Дата и время';

  @override
  String get namingVarSeries => 'Название серии';

  @override
  String get namingVarSeriesOrder => 'Номер в серии';

  @override
  String get namingVarChapters => 'Всего эпизодов в серии';

  @override
  String get namingSampleArtist => 'Автор';

  @override
  String get namingSampleTitle => 'Название';

  @override
  String get namingSampleSeries => 'Серия';

  @override
  String get notConfigured => 'Не настроено';

  @override
  String get translateProvider => 'Сервис перевода';

  @override
  String get translateGoogle => 'Google Translate';

  @override
  String get translateDisabled => 'Отключено';

  @override
  String get translateBaidu => 'Переводчик Baidu';

  @override
  String get translateLlm => 'Свой LLM (OpenAI-совместимый)';

  @override
  String get translateIndex => 'Index Translate';

  @override
  String get translateIndexModel => 'Модель Index Translate';

  @override
  String get translateIndexModel2B => '2B';

  @override
  String get translateIndexModel9B => '9B';

  @override
  String get translateIndexModel35B => '35B-A3B';

  @override
  String get translateIndexThinking => 'Включить рассуждение';

  @override
  String get translateIndexThinkingHint =>
      'Разрешает вывод рассуждений модели и может замедлить перевод';

  @override
  String get translateBaiduCredential => 'AppID / секрет Baidu';

  @override
  String get translateLlmCredential => 'Адрес LLM и ключ';

  @override
  String get translateBaiduAppId => 'AppID';

  @override
  String get translateBaiduSecret => 'Секрет';

  @override
  String get translateLlmBaseUrl => 'Базовый URL (HTTPS)';

  @override
  String get translateLlmApiKey => 'API-ключ';

  @override
  String get translateLlmModel => 'Модель';

  @override
  String get translateLlmModelOptional => 'Необязательно';

  @override
  String get translateCredentialsSave => 'Сохранить в защищённое хранилище';

  @override
  String get translateCredentialsClear => 'Очистить учётные данные';

  @override
  String get translateCredentialsClearConfirm =>
      'Сохранённые учётные данные будут удалены; для перевода их придётся ввести заново.';

  @override
  String get translateCredentialsSaved => 'Сохранено в защищённое хранилище';

  @override
  String get translateCredentialsCleared => 'Учётные данные очищены';

  @override
  String get translateCredentialsStoreError => 'Ошибка защищённого хранилища';

  @override
  String get translateCredentialsInvalid => 'Неполный ввод или адрес не HTTPS';

  @override
  String get downloadTasksEmpty => 'Нет задач загрузки';

  @override
  String get downloadQueued => 'В очереди';

  @override
  String get downloadRunning => 'Загрузка';

  @override
  String get downloadCanceling => 'Отмена';

  @override
  String get downloadSucceeded => 'Готово';

  @override
  String get downloadFailed => 'Ошибка';

  @override
  String get downloadCanceled => 'Отменено';

  @override
  String get retryDownload => 'Повторить';

  @override
  String get cancelDownload => 'Отмена';

  @override
  String get downloadPaused => 'Приостановлено';

  @override
  String get pauseDownload => 'Пауза';

  @override
  String get downloadProcessing => 'Обработка';

  @override
  String get downloadViewResult => 'Открыть';

  @override
  String get downloadRemoveRecord => 'Убрать из списка';

  @override
  String get downloadOpenWork => 'Открыть работу';

  @override
  String get downloadClearCompleted => 'Очистить завершённые';

  @override
  String get downloadFilterAll => 'Все';

  @override
  String get downloadFilterActive => 'В процессе';

  @override
  String get downloadFilterFailed => 'Ошибка';

  @override
  String get downloadFilterCompleted => 'Завершено';

  @override
  String get downloadRetryAllFailed => 'Повторить все с ошибкой';

  @override
  String get downloadFilterEmpty => 'Нет задач по этому фильтру';

  @override
  String downloadFailedCount(int count) {
    return 'Ошибок: $count';
  }

  @override
  String downloadTasksRemoved(int count) {
    return 'Удалено записей: $count';
  }

  @override
  String downloadBatchCancelConfirm(int count) {
    return 'Отменить выбранные загрузки ($count)? Незавершённый прогресс будет потерян.';
  }

  @override
  String get resumeDownload => 'Возобновить';

  @override
  String downloadGroupTitle(int count) {
    return 'Пакетная загрузка · $count шт.';
  }

  @override
  String downloadGroupProgress(int done, int count) {
    return 'Готово $done/$count';
  }

  @override
  String downloadGroupAuthorTitle(String name) {
    return 'Работы: $name';
  }

  @override
  String downloadTaskPageLabel(int page, int total) {
    return 'Стр. $page/$total';
  }

  @override
  String get downloadAuthorWorks => 'Скачать все работы';

  @override
  String get downloadAuthorWorksTitle => 'Скачать все работы автора';

  @override
  String downloadAuthorEnumerating(int count) {
    return 'Получение работ… найдено $count';
  }

  @override
  String downloadAuthorConfirmBody(int works, int pages) {
    return 'Будет скачано $works работ ($pages стр.) этого автора.';
  }

  @override
  String downloadAuthorTruncated(int max) {
    return 'Слишком много работ — будут скачаны только первые $max.';
  }

  @override
  String get downloadAuthorEmpty => 'У этого автора нет работ для скачивания.';

  @override
  String get downloadAuthorFailed => 'Не удалось получить работы автора';

  @override
  String get downloadCaption => 'Экспортировать описание работы';

  @override
  String get downloadCaptionHint =>
      'При скачивании иллюстраций и манги сохранять название, автора и описание в одноимённый .txt';

  @override
  String get downloadCaptionAlbumUnsupported =>
      'В альбом нельзя сохранять текстовые файлы; доступно при сохранении в папку';

  @override
  String get aboutVersion => 'Версия';

  @override
  String get aboutCheckUpdate => 'Проверить обновления';

  @override
  String get aboutCheckingUpdate => 'Проверка обновлений…';

  @override
  String get aboutUpdateAvailable => 'Доступно обновление';

  @override
  String get aboutUpdateOpen => 'Открыть';

  @override
  String get aboutExportLogs => 'Экспорт логов';

  @override
  String get aboutNoLogs => 'Логов пока нет';

  @override
  String get aboutUpdateNoUpdate => 'Установлена последняя версия';

  @override
  String get aboutUpdatePrerelease =>
      'Доступен предварительный выпуск; стабильный канал его не установит';

  @override
  String get aboutUpdateDownload => 'Скачать и установить';

  @override
  String get aboutUpdateDownloading => 'Загрузка и проверка…';

  @override
  String get aboutUpdateConfirmTitle => 'Подтвердить обновление';

  @override
  String get aboutUpdateConfirmDetail =>
      'Будет установлено только APK, прошедшее проверку подписи, размера, хэша, пакета и сертификата. Продолжить?';

  @override
  String get aboutUpdatePermission =>
      'Разрешите этому источнику устанавливать приложения и снова подтвердите установку.';

  @override
  String get aboutUpdateStarted => 'Системный установщик открыт';

  @override
  String get aboutUpdateStore => 'Обновления этой сборки управляются F-Droid.';

  @override
  String get aboutUpdateUnavailable => 'Проверка обновлений сейчас недоступна';

  @override
  String get aboutUpdateFailed =>
      'Не удалось проверить или установить обновление. Повторите позже.';

  @override
  String get aboutUpdateOffline =>
      'Не удалось связаться с сервером обновлений — проверьте сеть и повторите попытку';

  @override
  String get aboutUpdateRateLimited =>
      'Достигнут лимит запросов GitHub — повторите позже';

  @override
  String get aboutUpdateInvalid =>
      'Манифест обновления недействителен — сообщите разработчику';

  @override
  String get aboutUpdateBusy => 'Задача обновления уже выполняется';

  @override
  String get aboutUpdateCanceled => 'Установка обновления отменена';

  @override
  String get aboutUpdateSource => 'Источник обновлений';

  @override
  String get aboutUpdateSourceAuto => 'Авто';

  @override
  String get aboutUpdateSourceAutoHint =>
      'Сначала пробует напрямую GitHub, при недоступности переключается на встроенные зеркала';

  @override
  String aboutUpdateSourceAutoActive(String source) {
    return 'Авто ($source)';
  }

  @override
  String get aboutUpdateSourceDirect => 'Напрямую (GitHub)';

  @override
  String get aboutUpdateSourceCustom => 'Своё зеркало';

  @override
  String get aboutUpdateSourceCustomUnset => 'Не задано';

  @override
  String get aboutUpdateSourceCustomHint =>
      'Введите HTTPS-префикс зеркала (например, gh-proxy.org)';

  @override
  String get aboutUpdateSourceCustomInvalid =>
      'Введите корректный публичный HTTPS-адрес (без параметров и локальных хостов)';

  @override
  String get aboutUpdateSourceNotice =>
      'Манифест и APK проверяются офлайн по подписи и SHA-256 — зеркало не может подменить пакет.';

  @override
  String get aboutUpdateSourceTest => 'Тест';

  @override
  String get aboutUpdateSourceTesting => 'Проверка…';

  @override
  String aboutUpdateSourceReachable(int ms) {
    return '$ms мс';
  }

  @override
  String get aboutUpdateSourceUnreachable => 'Недоступно';

  @override
  String get aboutLicense => 'Лицензия';

  @override
  String get aboutSource => 'Исходный код';

  @override
  String get aboutLicenseText =>
      'Проект основан на открытом исходном коде Pixiv Func и распространяется по GNU AGPL v3.0.';

  @override
  String get aboutAttributionText =>
      'Авторские права и сопровождение: Lopution.';

  @override
  String get settingsReadFailed => 'Не удалось прочитать настройки';

  @override
  String get settingsWriteFailed => 'Не удалось сохранить настройки';

  @override
  String settingsMutedSummary(int count) {
    return 'Скрытых элементов: $count';
  }

  @override
  String settingsDownloadTasksSummary(int count) {
    return 'Активных задач: $count';
  }

  @override
  String get settingsCredentialConfigured => 'Настроено';

  @override
  String get settingsCredentialNotConfigured => 'Не настроено';

  @override
  String get add => 'Добавить';

  @override
  String get viewerNoImages => 'Нет изображений для отображения';

  @override
  String get detailDownloaded => 'Скачано';

  @override
  String get downloadAll => 'Скачать всё';

  @override
  String get downloadQueuedMessage => 'Добавлено в очередь загрузки';

  @override
  String get downloadAlreadyQueued => 'Уже в очереди загрузки';

  @override
  String get downloadSubmissionFailed => 'Не удалось скачать';

  @override
  String get downloadFailurePermission =>
      'Нет разрешения на доступ к хранилищу';

  @override
  String get downloadFailureResource =>
      'Недостаточно ресурсов устройства или файл слишком большой';

  @override
  String get downloadFailureNoSpace => 'Недостаточно места в хранилище';

  @override
  String get downloadFailureDestination =>
      'Выбранная папка больше недоступна. Выберите её заново в разделе «Место сохранения».';

  @override
  String get downloadFailureOwnership =>
      'Задача больше недействительна. Скачайте заново.';

  @override
  String get downloadFailureInterrupted =>
      'Загрузка прервана перезапуском приложения. Нажмите «Повторить».';

  @override
  String get ugoiraSaveGif => 'Сохранить GIF';

  @override
  String get ugoiraLoadCanceled => 'Загрузка отменена';

  @override
  String get ugoiraLoginRequired => 'Войдите, чтобы сохранить GIF';

  @override
  String get ugoiraSaved => 'GIF сохранён';

  @override
  String get ugoiraSaveCanceled => 'Сохранение GIF отменено';

  @override
  String get ugoiraSaveFailed => 'Не удалось сохранить GIF';

  @override
  String get ugoiraArchiveInvalid => 'Архив анимации недействителен';

  @override
  String get ugoiraFrameCorrupt => 'Кадр анимации повреждён';

  @override
  String get ugoiraLoadFailed => 'Не удалось загрузить анимацию';

  @override
  String get homeRecommended => 'Для вас';

  @override
  String get homeRanking => 'Рейтинг';

  @override
  String get homeMe => 'Профиль';

  @override
  String get homeExitHint => 'Нажмите ещё раз, чтобы выйти';

  @override
  String get bookmarkIllust => 'Добавить иллюстрацию в закладки';

  @override
  String get bookmarkNovel => 'Добавить новеллу в закладки';

  @override
  String get bookmarkOperationFailed => 'Не удалось изменить закладки';

  @override
  String get save => 'Сохранить';

  @override
  String get saved => 'Сохранено';

  @override
  String get retry => 'Повторить';

  @override
  String get refresh => 'Обновить';

  @override
  String get relatedWorks => 'Похожие работы';

  @override
  String get cancel => 'Отмена';

  @override
  String get confirm => 'Подтвердить';

  @override
  String get continueAction => 'Продолжить';

  @override
  String get errorNetwork => 'Сбой сетевого подключения';

  @override
  String get errorTimeout => 'Время ожидания соединения истекло';

  @override
  String get errorLocalNetwork =>
      'Для подключения к адресу в локальной сети нужно разрешение «Устройства поблизости» — включите его в настройках системы';

  @override
  String get errorRateLimited => 'Слишком много запросов, попробуйте позже';

  @override
  String get errorUnauthorized => 'Требуется повторный вход';

  @override
  String get errorServer => 'Ошибка сервера';

  @override
  String get errorNotFound => 'Контент не найден или удалён';

  @override
  String get errorParse => 'Не удалось разобрать ответ';

  @override
  String get errorStorage => 'Ошибка хранилища';

  @override
  String get errorUnknown => 'Неизвестная ошибка';

  @override
  String get copyDiagnostics => 'Копировать диагностику';

  @override
  String get diagnosticsCopied => 'Диагностика скопирована';

  @override
  String errorWithReason(String action, String reason) {
    return '$action: $reason';
  }

  @override
  String labelValue(String label, String value) {
    return '$label: $value';
  }

  @override
  String get rankingDay => 'День';

  @override
  String get rankingDayR18 => 'День R-18';

  @override
  String get rankingDayMale => 'Мужчины';

  @override
  String get rankingDayMaleR18 => 'Мужчины R-18';

  @override
  String get rankingDayFemale => 'Женщины';

  @override
  String get rankingDayFemaleR18 => 'Женщины R-18';

  @override
  String get rankingWeek => 'Неделя';

  @override
  String get rankingWeekR18 => 'Неделя R-18';

  @override
  String get rankingWeekOriginal => 'Оригинал';

  @override
  String get rankingWeekRookie => 'Дебют';

  @override
  String get rankingAi => 'AI';

  @override
  String get rankingAiR18 => 'AI R-18';

  @override
  String get rankingWeekR18G => 'R-18G';

  @override
  String get rankingMonth => 'Месяц';

  @override
  String get rankingDayManga => 'Манга · день';

  @override
  String get rankingWeekManga => 'Манга · неделя';

  @override
  String get rankingMonthManga => 'Манга · месяц';

  @override
  String get rankingWeekRookieManga => 'Манга · дебют';

  @override
  String get rankingDayR18Manga => 'Манга · день R-18';

  @override
  String get rankingWeekR18Manga => 'Манга · неделя R-18';

  @override
  String get rankingWeekR18GManga => 'Манга R-18G';

  @override
  String get rankingEmpty => 'Нет содержимого рейтинга';

  @override
  String get rankingPickDate => 'Выбрать дату';

  @override
  String rankingDateLabel(String date) {
    return 'Рейтинг за $date';
  }

  @override
  String get rankingBackToLatest => 'К последнему';

  @override
  String rankingLoadFailed(String mode) {
    return 'Не удалось загрузить: $mode';
  }

  @override
  String get rankingLoadMoreFailed => 'Не удалось загрузить ещё';

  @override
  String get rankingAllCategories => 'Все категории';

  @override
  String get rankingIllust => 'Рейтинг иллюстраций';

  @override
  String get rankingLatest => 'Последний';

  @override
  String get rankingMyCategories => 'Мои категории';

  @override
  String get rankingEdit => 'Изменить';

  @override
  String get rankingEditDone => 'Готово';

  @override
  String get rankingDragHint =>
      'Перетащите значок слева для сортировки или нажмите ×, чтобы скрыть';

  @override
  String get arrangementHidden => 'Скрытые';

  @override
  String get rankingHiddenEmpty => 'Показаны все категории';

  @override
  String get restoreDefault => 'Сбросить';

  @override
  String get rankingBlocked => 'Скрыто в настройках просмотра';

  @override
  String get rankingMoveToFront => 'В начало';

  @override
  String get rankingMoveEarlier => 'Переместить раньше';

  @override
  String get rankingMoveLater => 'Переместить позже';

  @override
  String get rankingHideCategory => 'Скрыть категорию';

  @override
  String get rankingShowCategory => 'Показать категорию';

  @override
  String get rankingEditCategories => 'Изменить категории…';

  @override
  String get rankingR18gHint => 'Включите показ R-18G в веб-настройках pixiv';

  @override
  String get rankingR18gOpenSettings => 'Открыть настройки pixiv';

  @override
  String get illustRankingCategories => 'Категории рейтинга иллюстраций';

  @override
  String get novelRankingCategories => 'Категории рейтинга новелл';

  @override
  String get bottomBarItems => 'Пункты навигации';

  @override
  String get navigationBottomBar => 'Панель навигации';

  @override
  String get navigationRanking => 'Категории рейтинга';

  @override
  String get bottomBarMeLocked => 'Всегда на панели: здесь настройки';

  @override
  String get homeStartPage => 'Стартовая страница';

  @override
  String get interfaceForm => 'Интерфейс';

  @override
  String get interfaceFormAuto => 'Автоматически';

  @override
  String get interfaceFormTouch => 'Сенсорный экран';

  @override
  String get interfaceFormPc => 'ПК';

  @override
  String get railExpand => 'Развернуть боковую панель';

  @override
  String get railCollapse => 'Свернуть боковую панель';

  @override
  String get railBookmarks => 'Закладки';

  @override
  String get railDownloads => 'Загрузки';

  @override
  String get homeStartFirstVisible => 'Первый пункт навигации';

  @override
  String get homeStartLastUsed => 'Последняя открытая';

  @override
  String shownOfTotal(int shown, int total) {
    return 'Показано $shown из $total';
  }

  @override
  String get profileBookmarked => 'Закладки';

  @override
  String get profileFollowing => 'Подписки';

  @override
  String get profileFans => 'Подписчики';

  @override
  String get profileMyPixiv => 'Мои Pixiv';

  @override
  String profileWorksTotal(String count) {
    return 'Всего: $count';
  }

  @override
  String get profileTagFilterAll => 'Тег: все';

  @override
  String profileTagFilter(String tag) {
    return 'Тег: $tag';
  }

  @override
  String get profileTagAny => 'Все';

  @override
  String get profileTagMore => 'Другие теги…';

  @override
  String get profileAbout => 'О пользователе';

  @override
  String get profileIllust => 'Иллюстрации';

  @override
  String get profileManga => 'Манга';

  @override
  String get profileNovel => 'Новеллы';

  @override
  String get searchTitle => 'Поиск';

  @override
  String get searchHint => 'Работы, пользователи или теги';

  @override
  String get searchBarHint => 'Поиск';

  @override
  String get searchReverseImage => 'Поиск по фото';

  @override
  String get searchTrending => 'Популярные теги';

  @override
  String get searchNoTrending => 'Нет популярных тегов';

  @override
  String get searchTrendingFailed => 'Не удалось загрузить популярные теги';

  @override
  String get searchIllustManga => 'Иллюстрации и манга';

  @override
  String get searchNovel => 'Новеллы';

  @override
  String get searchUser => 'Пользователи';

  @override
  String get searchCancel => 'Отмена';

  @override
  String get searchClear => 'Очистить';

  @override
  String get searchUserFiltersUnavailable =>
      'В поиске пользователей нет фильтров';

  @override
  String get contentLoading => 'Загрузка';

  @override
  String get searchLoading => 'Поиск';

  @override
  String get searchNoResults => 'Нет результатов поиска';

  @override
  String get searchLoadFailed => 'Поиск не удался';

  @override
  String get searchLoadMoreFailed => 'Не удалось загрузить ещё результаты';

  @override
  String get searchRetry => 'Повторить';

  @override
  String get searchRefreshFailed => 'Не удалось обновить';

  @override
  String get searchInputEmpty => 'Введите запрос';

  @override
  String get searchReversePick => 'Выбрать изображение';

  @override
  String get searchReversePreparing => 'Подготовка изображения…';

  @override
  String get searchReverseSearching => 'Поиск…';

  @override
  String get searchReverseCancel => 'Отмена';

  @override
  String get searchReverseUse => 'Начать поиск по изображению';

  @override
  String get searchReverseRetry => 'Выбрать другое изображение';

  @override
  String get searchReverseReady => 'Изображение готово';

  @override
  String get searchReverseNoResults => 'Совпадений не найдено';

  @override
  String get searchReverseIntentFailed =>
      'Общее изображение нельзя использовать';

  @override
  String get searchReverseOpenFailed => 'Не удалось открыть ссылку источника';

  @override
  String get searchReverseRateLimited =>
      'Слишком много запросов, попробуйте позже';

  @override
  String searchReverseRateLimitedWait(int seconds) {
    return 'Повторите попытку примерно через $seconds с';
  }

  @override
  String get searchReverseDailyLimit =>
      'Дневной лимит анонимного поиска исчерпан. Попробуйте завтра.';

  @override
  String searchReverseChallenge(String engine) {
    return '$engine просит подтвердить, что вы человек. Пройдите проверку и выполните поиск на его странице.';
  }

  @override
  String get searchReversePageLoadFailed =>
      'Не удалось загрузить страницу результатов';

  @override
  String get searchReverseUploadTapHint =>
      'Нажмите кнопку загрузки на странице, чтобы начать поиск — выбранное изображение подставится автоматически.';

  @override
  String get searchReverseUploadPickHint =>
      'Выберите то же изображение ещё раз в диалоге выбора файла на странице.';

  @override
  String get searchReverseRetrySameEngine => 'Повторить в этом движке';

  @override
  String get searchReverseEngineUnsupported =>
      'Выбранное изображение не соответствует ограничениям этого движка';

  @override
  String get searchReverseIntro =>
      'Выбранное изображение отправляется в выбранный движок; страница результатов открывается в приложении.';

  @override
  String get searchReverseFailed => 'Ошибка поиска';

  @override
  String get searchReverseDone => 'Готово';

  @override
  String get searchReverseEngineSwitch => 'Сменить сервис';

  @override
  String searchReverseEngineUnavailable(String engine) {
    return '$engine сейчас недоступен';
  }

  @override
  String get searchReverseNetwork =>
      'Нет соединения. Проверьте сеть и повторите попытку.';

  @override
  String searchReverseBadResponse(String engine) {
    return '$engine вернул страницу, которую приложение не может прочитать';
  }

  @override
  String get searchReverseStopped => 'Поиск остановлен';

  @override
  String get searchReverseImageFormat =>
      'Этот формат не поддерживается. Выберите PNG, JPEG, GIF или WebP.';

  @override
  String get searchReverseImageTooLarge => 'Изображение слишком большое';

  @override
  String get searchReverseImagePermission =>
      'Нет доступа к изображению. Выберите его снова.';

  @override
  String get searchReverseImageUnreadable =>
      'Не удалось прочитать изображение. Выберите другое.';

  @override
  String get searchReverseCleanupFailed =>
      'Не удалось удалить временное изображение';

  @override
  String get searchReversePickerUnavailable =>
      'На этом устройстве нельзя выбрать изображение';

  @override
  String get searchReverseOpenInBrowser => 'Искать на веб-странице';

  @override
  String searchReverseTryEngine(String engine) {
    return 'Искать в $engine';
  }

  @override
  String get searchReverseAllEnginesTried =>
      'Ни один сервис не нашёл совпадений';

  @override
  String get searchFilters => 'Фильтры';

  @override
  String searchFiltersActive(int count) {
    return 'Фильтры, включено: $count';
  }

  @override
  String get searchReset => 'Сбросить';

  @override
  String get searchApply => 'Применить';

  @override
  String get searchTarget => 'Область поиска';

  @override
  String get searchPartialTags => 'Частично по тегам';

  @override
  String get searchExactTags => 'Точно по тегам';

  @override
  String get searchTitleCaption => 'Название и описание';

  @override
  String get searchTargetText => 'Текст';

  @override
  String get searchTargetKeyword => 'Ключевое слово';

  @override
  String get searchSort => 'Сортировка';

  @override
  String get searchDateDesc => 'Сначала новые';

  @override
  String get searchDateAsc => 'Сначала старые';

  @override
  String get searchPopularDesc => 'Популярные';

  @override
  String get searchPopularMaleDesc => 'Популярное (муж.)';

  @override
  String get searchPopularFemaleDesc => 'Популярное (жен.)';

  @override
  String get searchAiSection => 'AI-работы';

  @override
  String get searchAiAll => 'Все';

  @override
  String get searchAiExclude => 'Скрыть AI';

  @override
  String get searchAiOnly => 'Только AI';

  @override
  String get searchBookmarkSection => 'Закладки';

  @override
  String get searchMin => 'Мин.';

  @override
  String get searchMax => 'Макс.';

  @override
  String get searchRatioSection => 'Формат';

  @override
  String get searchRatioAny => 'Любая';

  @override
  String get searchRatioLandscape => 'Альбомная';

  @override
  String get searchRatioPortrait => 'Портретная';

  @override
  String get searchRatioSquare => 'Квадрат';

  @override
  String get searchContentSection => 'Тип работ';

  @override
  String get searchContentAll => 'Илл.+манга+угоира';

  @override
  String get searchContentIllustUgoira => 'Илл.+угоира';

  @override
  String get searchContentIllust => 'Только иллюстр.';

  @override
  String get searchContentUgoira => 'Только угоира';

  @override
  String get searchContentManga => 'Только манга';

  @override
  String get searchResolutionSection => 'Разрешение';

  @override
  String get searchWidth => 'Ширина';

  @override
  String get searchHeight => 'Высота';

  @override
  String get searchTextLength => 'Длина текста';

  @override
  String get searchChars => 'Симв.';

  @override
  String get searchOriginalOnly => 'Только оригинал';

  @override
  String get searchSetDefault => 'Сделать значением по умолчанию';

  @override
  String searchRangeAtLeast(String label, String value) {
    return '$label: от $value';
  }

  @override
  String searchRangeAtMost(String label, String value) {
    return '$label: до $value';
  }

  @override
  String searchRangeBetween(String label, String min, String max) {
    return '$label: $min–$max';
  }

  @override
  String searchDateFrom(String date) {
    return 'С $date';
  }

  @override
  String searchDateUntil(String date) {
    return 'По $date';
  }

  @override
  String searchDateBetween(String start, String end) {
    return '$start – $end';
  }

  @override
  String get searchDuration => 'Дата публикации';

  @override
  String get searchAllTime => 'Любое время';

  @override
  String get searchWithinDay => 'За день';

  @override
  String get searchWithinWeek => 'За неделю';

  @override
  String get searchWithinMonth => 'За месяц';

  @override
  String get searchStartDate => 'Дата начала';

  @override
  String get searchEndDate => 'Дата окончания';

  @override
  String get searchInvalidDateRange =>
      'Дата начала не может быть позже даты окончания';

  @override
  String get searchInvalidBoundRange =>
      'Минимум не может быть больше максимума';

  @override
  String get searchPopularPreviewHint =>
      'Без Premium сортировка по популярности использует предпросмотр';

  @override
  String get searchNoSuggestions => 'Нет подходящих вариантов';

  @override
  String get searchSuggestionFill => 'Подставить в строку поиска';

  @override
  String get searchSuggestionSearch => 'Искать сразу';

  @override
  String get searchHistoryTitle => 'Недавние запросы';

  @override
  String get searchHistoryClear => 'Очистить всё';

  @override
  String get searchHistoryClearConfirm => 'Очистить все недавние запросы?';

  @override
  String get searchHistoryRemoved => 'Удалено из недавних запросов';

  @override
  String get searchHistoryRemove => 'Удалить из недавних запросов';

  @override
  String searchOpenIllust(int id) {
    return 'Открыть иллюстрацию/мангу ID $id';
  }

  @override
  String searchOpenNovel(int id) {
    return 'Открыть новеллу ID $id';
  }

  @override
  String searchOpenUser(int id) {
    return 'Открыть пользователя ID $id';
  }

  @override
  String get searchModifyQuery => 'Изменить запрос';

  @override
  String get searchResetFilters => 'Сбросить фильтры';

  @override
  String get illustDetailTitle => 'Работа';

  @override
  String detailMetaCountsSemantics(String views, String bookmarks) {
    return 'Просмотров: $views, закладок: $bookmarks';
  }

  @override
  String seriesEpisodeOf(int order, int total) {
    return 'Часть $order из $total';
  }

  @override
  String detailStatsSemantics(String views, String bookmarks, String date) {
    return 'Просмотров: $views, закладок: $bookmarks, опубликовано $date';
  }

  @override
  String get detailTools => 'Инструменты';

  @override
  String get detailCollapsePages => 'Свернуть';

  @override
  String get detailStatViews => 'Просмотры';

  @override
  String get detailStatBookmarks => 'Закладки';

  @override
  String get detailSectionCaption => 'Описание';

  @override
  String detailPageCount(int count) {
    return '$count стр.';
  }

  @override
  String get copyArtworkId => 'Копировать ID работы';

  @override
  String get artworkIdCopied => 'ID работы скопирован';

  @override
  String get detailSectionTags => 'Теги';

  @override
  String get detailViewAll => 'Все';

  @override
  String get detailSectionAuthorWorks => 'Другие работы автора';

  @override
  String get detailAuthorNoOtherWorks => 'Других работ пока нет';

  @override
  String get detailAuthorWorksLoadFailed =>
      'Не удалось загрузить работы автора';

  @override
  String get feedContinueLoading => 'Загрузить ещё';

  @override
  String get feedAllHidden =>
      'Все загруженные работы скрыты, заглушены или отсеяны фильтрами';

  @override
  String get commentAuthorBadge => 'Автор';

  @override
  String get commentShowReplies => 'Показать ответы';

  @override
  String novelEntryBookmarks(String count) {
    return 'Закладок: $count';
  }

  @override
  String detailExpandPages(int count) {
    return 'Показать все ($count)';
  }

  @override
  String get illustDetailOpenLinkFailed => 'Не удалось открыть ссылку';

  @override
  String illustDetailRestricted(int id) {
    return 'Работа удалена или ограничена (ID: $id)';
  }

  @override
  String get illustDetailNotFound => 'Работа не существует или была удалена';

  @override
  String get illustDetailLoadFailed => 'Не удалось загрузить работу';

  @override
  String get commentTitle => 'Комментарии';

  @override
  String get commentsClosed => 'Автор отключил комментарии';

  @override
  String commentTitleCount(String count) {
    return 'Комментарии ($count)';
  }

  @override
  String get commentInput => 'Добавить комментарий';

  @override
  String get commentReply => 'Ответить';

  @override
  String get commentReplyTo => 'Ответить пользователю';

  @override
  String get commentCancelReply => 'Отменить ответ';

  @override
  String get commentSend => 'Отправить';

  @override
  String get commentDelete => 'Удалить комментарий';

  @override
  String get commentDeleteConfirm => 'Удалить этот комментарий?';

  @override
  String get commentDeleteFailed => 'Не удалось удалить комментарий';

  @override
  String get commentSendFailed => 'Не удалось отправить комментарий';

  @override
  String get commentLoadFailed => 'Не удалось загрузить комментарии';

  @override
  String get relatedLoadFailed => 'Не удалось загрузить похожие работы';

  @override
  String get commentLoadMoreFailed => 'Не удалось загрузить ещё комментарии';

  @override
  String get commentNoResults => 'Комментариев нет';

  @override
  String get commentFirst => 'Оставьте первый комментарий';

  @override
  String get commentDeletedUser => 'Удалённый пользователь';

  @override
  String get commentReplies => 'Ответы';

  @override
  String commentViewReplies(int count) {
    return 'Ответы: $count';
  }

  @override
  String get commentMoreActions => 'Другие действия';

  @override
  String get translateAction => 'Перевести';

  @override
  String get translationResult => 'Перевод';

  @override
  String get translationUnavailable => 'Перевод отключён';

  @override
  String get translationFailed => 'Перевод не удался';

  @override
  String get translationInvalidCredentials =>
      'Учётные данные перевода недействительны или вход истёк';

  @override
  String get translationRateLimited =>
      'Слишком много переводов или исчерпана квота';

  @override
  String get translationRejected => 'Сервис перевода отклонил этот текст';

  @override
  String get translationNotConfigured =>
      'Перевод ещё не настроен (нет учётных данных или вход не выполнен)';

  @override
  String get translationOpenSettings => 'Настройки';

  @override
  String get translationHide => 'Скрыть перевод';

  @override
  String get translationCopied => 'Перевод скопирован';

  @override
  String get commentEmoji => 'Эмодзи';

  @override
  String get commentSending => 'Отправка';

  @override
  String commentStampLabel(int id) {
    return 'Стикер $id';
  }

  @override
  String get commentStamps => 'Стикеры';

  @override
  String get commentPermissionDenied => 'Можно удалять только свои комментарии';

  @override
  String get newTitle => 'Новинки';

  @override
  String get newFollowing => 'Подписки';

  @override
  String get newEveryone => 'Все';

  @override
  String get newMyPixiv => 'Мои Pixiv';

  @override
  String get newNovels => 'Новые новеллы';

  @override
  String get recommendedIllust => 'Иллюстрации';

  @override
  String get recommendedManga => 'Манга';

  @override
  String get recommendedNovel => 'Новеллы';

  @override
  String get recommendedUser => 'Пользователи';

  @override
  String get recommendedEmpty => 'Нет рекомендаций';

  @override
  String get recommendedLoadFailed => 'Не удалось загрузить рекомендации';

  @override
  String get recommendedLoadMoreFailed => 'Не удалось загрузить ещё';

  @override
  String get recommendedEnd => 'Больше нет';

  @override
  String get newLoading => 'Загрузка новинок';

  @override
  String get newEmpty => 'Нет содержимого';

  @override
  String get newLoadFailed => 'Не удалось загрузить новинки';

  @override
  String get newLoadMoreFailed => 'Не удалось загрузить ещё';

  @override
  String get newRetry => 'Повторить';

  @override
  String get newRefreshFailed => 'Не удалось обновить';

  @override
  String get recommendedRefreshFailed => 'Не удалось обновить';

  @override
  String get profileId => 'ID пользователя';

  @override
  String get profileAccount => 'Аккаунт';

  @override
  String get profileIntroduction => 'Описание';

  @override
  String get profileBirthday => 'День рождения';

  @override
  String get profileGender => 'Пол';

  @override
  String get profileRegion => 'Регион';

  @override
  String get profileJob => 'Профессия';

  @override
  String get profileWebsite => 'Сайт';

  @override
  String get profileWorkspace => 'Рабочее место';

  @override
  String get profileStats => 'Статистика';

  @override
  String get profileLoading => 'Загрузка профиля пользователя';

  @override
  String get profileNotFound => 'Пользователь не существует или удалён';

  @override
  String get profileBlocked => 'Профиль пользователя недоступен';

  @override
  String get profileLoadFailed => 'Не удалось загрузить профиль';

  @override
  String get profileItemsEmpty => 'Нет содержимого';

  @override
  String get profileLoadMoreFailed => 'Не удалось загрузить ещё';

  @override
  String get profileRetry => 'Повторить';

  @override
  String get profileNovelPending =>
      'Списки новелл подключит модуль Novel Reader';

  @override
  String get profileShare => 'Поделиться пользователем';

  @override
  String get profileShareClose => 'Закрыть';

  @override
  String get profileSettings => 'Настройки';

  @override
  String get restrictSelector => 'Выбрать видимость';

  @override
  String get restrictPublic => 'Открытый';

  @override
  String get restrictPrivate => 'Приватный';

  @override
  String get follow => 'Подписаться';

  @override
  String get followed => 'Вы подписаны';

  @override
  String get followPrivately => 'Подписаться приватно';

  @override
  String get unfollow => 'Отписаться';

  @override
  String get followPublicAction => 'Подписаться';

  @override
  String get followSwitchToPrivate => 'Сделать приватной';

  @override
  String get followSwitchToPublic => 'Сделать публичной';

  @override
  String get followSwitchVisibility => 'Изменить видимость подписки';

  @override
  String get followFailed => 'Не удалось изменить подписку';

  @override
  String get userPreviewFollow => 'Подписаться';

  @override
  String get novelLoading => 'Загрузка новеллы';

  @override
  String get novelNotFound => 'Новелла не существует или удалена';

  @override
  String get novelRestricted => 'Новелла ограничена';

  @override
  String get novelContentUnavailable => 'Текст новеллы сейчас недоступен';

  @override
  String get novelLoadFailed => 'Не удалось загрузить новеллу';

  @override
  String get novelLayoutFailed => 'Не удалось сверстать новеллу';

  @override
  String get novelRetry => 'Повторить';

  @override
  String get novelNoContent => 'Нет текста';

  @override
  String get novelWords => 'слов';

  @override
  String get novelSeries => 'Серия';

  @override
  String get novelRanking => 'Рейтинг новелл';

  @override
  String get novelSeriesUnavailable => 'Информация о серии недоступна';

  @override
  String get novelSeriesConcluded => 'Завершена';

  @override
  String get novelSeriesOriginal => 'Оригинальная';

  @override
  String get novelSeriesReadLatest => 'Читать последний эпизод';

  @override
  String novelSeriesReadLatestEpisode(int n) {
    return 'Читать последний: эпизод $n';
  }

  @override
  String get novelInfoTitle => 'О произведении';

  @override
  String get novelPrevious => 'Предыдущая новелла';

  @override
  String get novelNext => 'Следующая новелла';

  @override
  String get novelDecreaseFont => 'Уменьшить шрифт';

  @override
  String get novelIncreaseFont => 'Увеличить шрифт';

  @override
  String get novelReadingProgress => 'Прогресс чтения';

  @override
  String get novelReaderSettings => 'Настройки чтения';

  @override
  String get novelTranslatePage => 'Перевести страницу';

  @override
  String get novelTranslating => 'Перевод';

  @override
  String get novelSettingsSaveFailed =>
      'Не удалось сохранить настройки чтения — они действуют только в этом сеансе';

  @override
  String get novelFontSize => 'Размер шрифта';

  @override
  String get novelLineHeight => 'Межстрочный интервал';

  @override
  String get novelThemeSystem => 'Системная';

  @override
  String get novelThemePaper => 'Бумага';

  @override
  String get novelThemeSepia => 'Защита глаз';

  @override
  String get novelThemeNight => 'Ночная';

  @override
  String get novelPageTurnScroll => 'Прокрутка';

  @override
  String get novelPageTurnPages => 'Листание';

  @override
  String novelJumpToPage(int page) {
    return '→ Страница $page';
  }

  @override
  String get aboutDisplayRefreshRate => 'Частота обновления';

  @override
  String get cardActionDownload => 'Скачать';

  @override
  String get cardActionWatchLater => 'Посмотреть позже';

  @override
  String get cardActionRemoveWatchLater => 'Убрать из «Посмотреть позже»';

  @override
  String get cardActionShare => 'Поделиться';

  @override
  String get share => 'Поделиться';

  @override
  String get openInBrowser => 'Открыть в браузере';

  @override
  String get linkCopied => 'Ссылка скопирована';

  @override
  String get copyLink => 'Копировать ссылку';

  @override
  String get openLink => 'Открыть ссылку';

  @override
  String get watchLaterAdded => 'Добавлено в «Посмотреть позже»';

  @override
  String get watchLaterTitle => 'Посмотреть позже';

  @override
  String get watchLaterEmpty => 'В «Посмотреть позже» пока пусто';

  @override
  String get watchLaterLoadFailed => 'Не удалось загрузить «Посмотреть позже»';

  @override
  String get watchLaterSaveFailed => 'Не удалось сохранить «Посмотреть позже»';

  @override
  String get bookmarkEditTitle => 'Изменить закладку';

  @override
  String get bookmarkTags => 'Теги закладок';

  @override
  String get bookmarkTagNewHint => 'Новый тег, затем Enter';

  @override
  String get bookmarkTagFilterEmpty => 'Среди загруженных работ нет совпадений';

  @override
  String get bookmarkTagFilterHint => 'Фильтр загруженных работ';

  @override
  String get bookmarkTagSuggestions => 'Частые теги';

  @override
  String get bookmarkTagsEmpty => 'Тегов закладок пока нет';

  @override
  String get bookmarkTagsLoadFailed => 'Не удалось загрузить теги закладок';

  @override
  String get bookmarkTagsEnd => 'Все теги загружены';

  @override
  String get seriesTitle => 'Серия';

  @override
  String get seriesLoadFailed => 'Не удалось загрузить серию';

  @override
  String get seriesLoadMoreFailed => 'Не удалось загрузить ещё';

  @override
  String get seriesEmpty => 'В этой серии пока нет работ';

  @override
  String seriesWorksCount(int count) {
    return '$count работ';
  }

  @override
  String seriesEpisode(int order) {
    return 'Часть $order';
  }

  @override
  String get seriesStartReading => 'Начать чтение';

  @override
  String seriesContinueEpisode(int n) {
    return 'Продолжить: эпизод $n';
  }

  @override
  String get seriesContinue => 'Продолжить чтение';

  @override
  String get seriesStartFromFirst => 'С первого эпизода';

  @override
  String get seriesPrevious => 'Предыдущая';

  @override
  String get seriesNext => 'Следующая';

  @override
  String get watchlistTitle => 'Мои серии';

  @override
  String get watchlistManga => 'Манга';

  @override
  String get watchlistNovel => 'Новелла';

  @override
  String get watchlistEmpty => 'Вы пока не отслеживаете ни одной серии';

  @override
  String get watchlistLoadFailed => 'Не удалось загрузить список';

  @override
  String get watchlistLoadMoreFailed => 'Не удалось загрузить ещё';

  @override
  String get watchlistAdd => 'Следить за серией';

  @override
  String get watchlistRemove => 'Не следить';

  @override
  String get watchlistFailed => 'Не удалось изменить отслеживание серии';

  @override
  String get watchlistNewContent => 'Новое';

  @override
  String get localNovelsTitle => 'Локальные новеллы';

  @override
  String get localNovelsEmpty => 'Пока нет импортированных новелл';

  @override
  String get localNovelsLoadFailed => 'Не удалось загрузить локальные новеллы';

  @override
  String get localNovelsImport => 'Импорт TXT';

  @override
  String get localNovelsImportFailed => 'Не удалось импортировать';

  @override
  String localNovelsImported(String title) {
    return 'Импортировано «$title»';
  }

  @override
  String get localNovelsImportedLossy =>
      'Импортировано, но кодировка распознана не полностью — текст может содержать искажённые символы';

  @override
  String get localNovelsDelete => 'Удалить';

  @override
  String get localNovelsDeleteFailed => 'Не удалось удалить локальную новеллу';

  @override
  String localNovelsTooManyChars(int limit) {
    return 'Превышен лимит читалки ($limit символов)';
  }

  @override
  String localNovelsTooManyParagraphs(int limit) {
    return 'Превышен лимит читалки ($limit абзацев)';
  }

  @override
  String localNovelsDeleteConfirm(String title) {
    return 'Удалить «$title»? Локальный файл тоже будет удалён.';
  }

  @override
  String get novelChapters => 'Главы';

  @override
  String get novelMarker => 'Метка';

  @override
  String get novelMarkerAdd => 'Отметить эту страницу';

  @override
  String get novelMarkerMove => 'Перенести сюда';

  @override
  String get novelMarkerDelete => 'Удалить метку';

  @override
  String get novelMarkerFailed => 'Не удалось изменить метку';

  @override
  String get novelMarkers => 'Метки в новеллах';

  @override
  String novelMarkerAtPage(int page) {
    return 'Метка · стр. $page';
  }

  @override
  String get novelMarkerRestore => 'Вернуть метку';

  @override
  String get novelMarkersEmpty => 'Пока нет меток в новеллах';

  @override
  String get novelMarkersLoadFailed => 'Не удалось загрузить метки';

  @override
  String get novelIllustration => 'Иллюстрация';

  @override
  String get novelIllustrationUnavailable =>
      'Иллюстрация удалена или недоступна';

  @override
  String get localNovelFileInfo => 'Информация о файле';

  @override
  String localNovelFileEncoding(String encoding) {
    return 'Кодировка: $encoding';
  }

  @override
  String localNovelFileImportedAt(String date) {
    return 'Импортировано $date';
  }

  @override
  String localNovelsChars(int count) {
    return '$count символов';
  }

  @override
  String localNovelContinue(int percent) {
    return 'Продолжить чтение · $percent%';
  }

  @override
  String get profileSeries => 'Серии';

  @override
  String get spotlightTitle => 'Спотлайт';

  @override
  String get spotlightArticleLoadFailed => 'Не удалось загрузить статью';

  @override
  String get spotlightChallengeVerifying => 'Проверяем pixivision…';

  @override
  String get spotlightChallengeManual =>
      'pixivision требует проверки вручную. Завершите её ниже';

  @override
  String get spotlightChallengeFailed =>
      'pixivision сейчас требует проверки или прокси';

  @override
  String get spotlightExternalBrowserHint =>
      'Эту страницу нельзя открыть в приложении. Откройте её в браузере.';

  @override
  String get spotlightCategoryAll => 'Все';

  @override
  String get spotlightCategoryIllust => 'Иллюстрации';

  @override
  String get spotlightCategoryManga => 'Манга';

  @override
  String get spotlightLoadFailed => 'Не удалось загрузить спотлайт';

  @override
  String get spotlightLoadMoreFailed => 'Не удалось загрузить ещё статьи';

  @override
  String get spotlightEmpty => 'Нет статей спотлайта';

  @override
  String get hapticStrength => 'Сила тактильного отклика';

  @override
  String get hapticStrengthOff => 'Выкл.';

  @override
  String get hapticStrengthLight => 'Слабая';

  @override
  String get hapticStrengthStandard => 'Обычная';

  @override
  String get hapticStrengthStrong => 'Сильная';

  @override
  String get hapticTierComposition =>
      'Устройство поддерживает точную вибрацию, каждый уровень различим';

  @override
  String get hapticTierPredefined =>
      'Устройство использует системные эффекты вибрации, уровень выбирает эффект';

  @override
  String get hapticTierSystem =>
      'Устройство поддерживает только системный отклик, сила не регулируется';

  @override
  String get hapticTierNone => 'На устройстве нет вибромотора';

  @override
  String get hapticTierUnknown =>
      'Не удалось определить возможности вибрации устройства';

  @override
  String get hapticSystemOff =>
      'Вибрация при касании выключена в настройках системы, отклик приложения не сработает';

  @override
  String get downloadSelectPages => 'Выберите страницы для скачивания';

  @override
  String get downloadSelectedPages => 'Скачать выбранные страницы';

  @override
  String get selectAll => 'Выбрать все';

  @override
  String viewerPageLabel(int page, int total) {
    return 'Страница $page из $total';
  }

  @override
  String get tagActionSearch => 'Искать этот тег';

  @override
  String get tagActionCopy => 'Копировать имя тега';

  @override
  String get tagActionTranslate => 'Перевести тег';

  @override
  String get tagActionCopyTranslation => 'Копировать перевод';

  @override
  String get tagActionMute => 'Скрыть этот тег';

  @override
  String get tagActionUnmute => 'Показать этот тег';

  @override
  String get tagActionMuteMode => 'Выбрать теги для скрытия';

  @override
  String get tagCopied => 'Тег скопирован';

  @override
  String ugoiraExporting(int percent) {
    return 'Экспорт GIF… $percent%';
  }

  @override
  String get viewerFitScreen => 'По размеру экрана';

  @override
  String get viewerSavePage => 'Сохранить страницу';

  @override
  String get viewerJumpToPage => 'Перейти к странице';

  @override
  String get viewerInfo => 'Об иллюстрации';

  @override
  String get viewerOpenDetail => 'Открыть страницу работы';

  @override
  String illustPagesTotal(int count) {
    return 'Всего страниц: $count';
  }

  @override
  String get badgeUgoira => 'Анимация';

  @override
  String get badgeAi => 'Создано ИИ';

  @override
  String rankLabel(int rank) {
    return '$rank-е место';
  }

  @override
  String get openAuthorProfile => 'Открыть профиль автора';

  @override
  String get expandText => 'Развернуть';

  @override
  String get collapseText => 'Свернуть';

  @override
  String get illustInfoJump => 'К информации о работе';

  @override
  String get manage => 'Управление';

  @override
  String selectedCount(int n) {
    return 'Выбрано: $n';
  }

  @override
  String get undo => 'Отменить';

  @override
  String get watchLaterRemoved => 'Удалено из «Посмотреть позже»';

  @override
  String get followRemoved => 'Вы отписались';

  @override
  String get muteRemoved => 'Скрытие снято';

  @override
  String get muteAdded => 'Заглушено';

  @override
  String get watchlistOpenContents => 'Открыть содержание';

  @override
  String get imageRetry => 'Загрузить изображение снова';

  @override
  String get imageLoading => 'Загрузка изображения';

  @override
  String get timeJustNow => 'Только что';

  @override
  String timeMinutesAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count минуты назад',
      many: '$count минут назад',
      few: '$count минуты назад',
      one: '$count минуту назад',
    );
    return '$_temp0';
  }

  @override
  String timeHoursAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count часа назад',
      many: '$count часов назад',
      few: '$count часа назад',
      one: '$count час назад',
    );
    return '$_temp0';
  }

  @override
  String timeDaysAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count дня назад',
      many: '$count дней назад',
      few: '$count дня назад',
      one: '$count день назад',
    );
    return '$_temp0';
  }

  @override
  String get meOpenProfile => 'Открыть профиль';

  @override
  String get premiumBadge => 'Premium';

  @override
  String get windowMinimize => 'Свернуть';

  @override
  String get windowMaximize => 'Развернуть';

  @override
  String get windowRestore => 'Восстановить';

  @override
  String get windowClose => 'Закрыть';

  @override
  String get trayShowWindow => 'Показать окно';

  @override
  String get trayDownloads => 'Загрузки';

  @override
  String get trayQuit => 'Выйти';

  @override
  String get closeToTray => 'Сворачивать в трей при закрытии';

  @override
  String get closeToTrayHint =>
      'Скрывать окно в системный трей вместо выхода при закрытии';

  @override
  String get novelSpreadMode => 'Двухстраничный разворот';

  @override
  String get novelSpreadOff => 'Одна';

  @override
  String get novelSpreadAuto => 'Авто';

  @override
  String get novelSpreadLandscape => 'Альбомная';

  @override
  String get novelSpreadAlways => 'Всегда';

  @override
  String get novelShowToolbar => 'Показать панель';

  @override
  String get navBack => 'Назад';

  @override
  String get navForward => 'Вперёд';

  @override
  String get commandContentFilter => 'Фильтр контента';

  @override
  String get commandSwitchAccount => 'Сменить аккаунт';

  @override
  String get menuFile => 'Файл';

  @override
  String get menuView => 'Вид';

  @override
  String get menuNavigate => 'Навигация';

  @override
  String get menuWindow => 'Окно';

  @override
  String get menuPreferences => 'Настройки…';

  @override
  String get menuEnterFullScreen => 'Войти в полноэкранный режим';

  @override
  String get menuExitFullScreen => 'Выйти из полноэкранного режима';

  @override
  String get viewerPreviousPage => 'Предыдущая страница';

  @override
  String get viewerNextPage => 'Следующая страница';

  @override
  String get copyOriginalImage => 'Копировать оригинал';

  @override
  String get imageCopiedToClipboard =>
      'Оригинал изображения скопирован в буфер обмена';

  @override
  String get imageCopyFailed => 'Не удалось скопировать оригинал';

  @override
  String get batchDownloadOriginal => 'Скачать оригиналы';

  @override
  String get batchBookmarkPublic => 'В публичные';

  @override
  String get batchBookmarkPrivate => 'В приватные';

  @override
  String get batchClearSelection => 'Снять выбор';

  @override
  String batchBookmarkEnqueued(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'В очередь закладок добавлено $count работ',
      many: 'В очередь закладок добавлено $count работ',
      few: 'В очередь закладок добавлено $count работы',
      one: 'В очередь закладок добавлена $count работа',
    );
    return '$_temp0';
  }

  @override
  String get previousArtworkTooltip => 'Предыдущая работа';

  @override
  String get nextArtworkTooltip => 'Следующая работа';

  @override
  String get batchSelectWork => 'Выбрать работу';

  @override
  String get batchDeselectWork => 'Снять выбор с работы';

  @override
  String get cardActionSelect => 'Выбрать';

  @override
  String get viewerZoomIn => 'Увеличить (2.5×)';

  @override
  String get ugoiraPreparingExport => 'Подготовка угоиры…';

  @override
  String get tagMuteModeDone => 'Готово';

  @override
  String get downloadOpenFile => 'Открыть файл';

  @override
  String get downloadShowInFolder => 'Показать в папке';

  @override
  String get downloadFileMissing => 'Скачанный файл больше не существует';

  @override
  String get downloadOpenFailed => 'Не удалось открыть файл';

  @override
  String get reverseImagePasteImage => 'Вставить изображение';

  @override
  String get reverseImagePasteEmpty => 'В буфере обмена нет изображения';

  @override
  String get reverseImageDropHint => 'Перетащите изображение для поиска';

  @override
  String get localNovelsDropHint => 'Перетащите файлы TXT для импорта';

  @override
  String get localNovelsDropUnsupported =>
      'Поддерживается импорт только файлов .txt';

  @override
  String get ugoiraPlay => 'Воспроизвести анимацию';

  @override
  String get ugoiraPause => 'Приостановить анимацию';

  @override
  String get ugoiraPlaybackSpeed => 'Скорость воспроизведения';

  @override
  String get loginWebViewStalled =>
      'Страница входа не отвечает. Откройте её в браузере или вставьте ссылку входа или токен.';

  @override
  String get accountTransferExportToken => 'Копировать refresh_token';

  @override
  String get accountTransferTokenCopied =>
      'refresh_token скопирован. Вставьте его скорее; он очистится при возвращении в Parfait через 5 минут.';

  @override
  String get offlineQueueTitle => 'Отложенные офлайн-действия';

  @override
  String offlineQueuePendingCount(int count) {
    return 'Ожидает синхронизации: $count';
  }

  @override
  String get offlineQueueClear => 'Очистить очередь';

  @override
  String get offlineQueueCleared => 'Отложенные действия очищены';

  @override
  String get offlineQueueRetrying => 'Повторная отправка офлайн-действий…';

  @override
  String get bookmarkDefaultRestrict => 'Видимость закладок по умолчанию';

  @override
  String get bookmarkAttachWorkTags => 'Автодобавление тегов работы';

  @override
  String get bookmarkAttachWorkTagsHint =>
      'Автоматически добавлять до 10 тегов работы при быстром или новом сохранении в закладки.';

  @override
  String get bookmarkWorkTags => 'Теги работы';

  @override
  String get bookmarkTagLimitReached => 'Максимум 10 тегов для закладки';

  @override
  String get bookmarkTagUncategorized => 'Без категории';

  @override
  String get bookmarkRemove => 'Удалить из закладок';

  @override
  String get menuHelp => 'Справка';

  @override
  String get keyboardShortcutsTitle => 'Горячие клавиши';

  @override
  String get shortcutsGroupNavigation => 'Навигация';

  @override
  String get shortcutsGroupArtwork => 'Просмотр работ';

  @override
  String get shortcutsGroupNovel => 'Чтение новелл';

  @override
  String get shortcutNavBackForward => 'Назад / Вперёд';

  @override
  String get shortcutNavTabs => 'Переключить вкладки';

  @override
  String get shortcutNavSearch => 'Поиск';

  @override
  String get shortcutNavRefresh => 'Обновить';

  @override
  String get shortcutNavSettings => 'Настройки';

  @override
  String get shortcutNavRailOrBookmarks => 'Панель / Закладки';

  @override
  String get shortcutNavSelectAll => 'Выбрать всё в ленте';

  @override
  String get shortcutNavShortcuts => 'Список горячих клавиш';

  @override
  String get shortcutArtworkBookmark => 'В закладки / Теги';

  @override
  String get shortcutArtworkSave => 'Сохранить изображение';

  @override
  String get shortcutArtworkCopy => 'Копировать оригинал';

  @override
  String get shortcutArtworkChrome => 'Показать / скрыть панель';

  @override
  String get shortcutArtworkInfo => 'Информация о работе';

  @override
  String get shortcutArtworkSwitchWork => 'Предыдущая / следующая работа';

  @override
  String get shortcutArtworkSwitchPage => 'Предыдущая / следующая страница';

  @override
  String get shortcutArtworkZoom => 'Масштаб / по размеру';

  @override
  String get shortcutNovelToc => 'Оглавление и прогресс';

  @override
  String get shortcutNovelNavigate => 'Листание / прокрутка';

  @override
  String get searchBookmarkLocalFilterHint =>
      'Для поиска не по тегам число закладок фильтруется локально по загруженным результатам';

  @override
  String get searchExcludeTag => 'Исключить тег';

  @override
  String get searchInsertOr => 'Вставить OR';

  @override
  String get searchHistoryPin => 'Закрепить';

  @override
  String get searchHistoryUnpin => 'Открепить';

  @override
  String get profileWorkTagPickerTitle => 'Фильтр работ по тегу';

  @override
  String get profileWorkTagSearchHint => 'Поиск тегов или ключевого слова';

  @override
  String get profileWorkTagClear => 'Сбросить фильтр';

  @override
  String get profileWorkTagLoadMore => 'Загрузить ещё';

  @override
  String get downloadSubfolderMode => 'Группировка по подпапкам';

  @override
  String get downloadSubfolderNone => 'Без подпапок';

  @override
  String get downloadSubfolderByArtist => 'По автору';

  @override
  String get downloadSubfolderByArtistAndSeries => 'По автору и серии';

  @override
  String get downloadMultiPageSubfolder => 'Подпапка для многостраничных работ';

  @override
  String get downloadMultiPageSubfolderHint =>
      'Сохранять работы с несколькими страницами в подпапку с ID работы';

  @override
  String get downloadPadPageNumbers => 'Ведущие нули в номерах страниц';

  @override
  String get downloadPadPageNumbersHint =>
      'Дополнять номера страниц нулями по числу цифр (например, _p00, _p01) для правильной сортировки';

  @override
  String get downloadAuthorSubfolderToggle => 'Сохранить в подпапку автора';

  @override
  String downloadAuthorConfirmBodyWithUgoira(int works, int pages, int ugoira) {
    return 'Будут добавлены в очередь $works работ ($pages стр.) и $ugoira угойра.';
  }

  @override
  String downloadAuthorIncludeUgoira(int count) {
    return 'Включить угойра ($count, экспорт в GIF)';
  }

  @override
  String downloadAuthorUgoiraOnlyHint(int count) {
    return 'Найдено только $count угойра. Включите переключатель ниже для экспорта в GIF.';
  }

  @override
  String get novelSaveOffline => 'Сохранить офлайн';

  @override
  String get novelSavedOffline => 'Сохранено в офлайн-библиотеку';

  @override
  String get novelSaveOfflineFailed => 'Не удалось сохранить офлайн';

  @override
  String get novelExportTxt => 'Экспорт в TXT';

  @override
  String get novelExportTxtQueued => 'Экспорт TXT добавлен в очередь';

  @override
  String get novelExportTxtShared => 'Файл TXT отправлен';

  @override
  String get novelExportTxtFailed => 'Не удалось экспортировать TXT';

  @override
  String get novelExportAndroidFolderRequired =>
      'Выберите папку для экспорта TXT';

  @override
  String get novelExportPickFolder => 'Выбрать';

  @override
  String get novelExportLocation => 'Папка для романов';

  @override
  String get novelExportFollowDownload => 'Не задана (по умолчанию)';

  @override
  String get novelExportNotSet => 'Не задана (выбор при экспорте TXT)';

  @override
  String novelExportFollowSummary(String location) {
    return 'Общая с фото ($location)';
  }

  @override
  String get novelExportCustomFolder => 'Своя папка';

  @override
  String get novelSeriesSaveOffline => 'Сохранить серию офлайн';

  @override
  String get novelSeriesExportTxt => 'Экспорт серии в TXT';

  @override
  String get novelSeriesExportMerged => 'Объединить в один TXT';

  @override
  String get novelSeriesExportSplit => 'Отдельный TXT на главу';

  @override
  String novelSeriesSavedWithSkipped(int saved, int skipped) {
    return 'Сохранено глав: $saved (пропущено недоступных: $skipped)';
  }

  @override
  String novelSeriesExportQueuedWithSkipped(int queued, int skipped) {
    return 'В очереди глав: $queued (пропущено недоступных: $skipped)';
  }

  @override
  String get novelSeriesNoViewableChapters =>
      'В серии нет доступных глав для сохранения';

  @override
  String get openInNewTab => 'Открыть в новой вкладке';

  @override
  String get workspaceRootTab => 'Рабочая область';

  @override
  String get windowCloseTab => 'Закрыть вкладку';

  @override
  String get closeTabTooltip => 'Закрыть вкладку';

  @override
  String get shortcutCloseTab => 'Закрыть окно или вкладку';

  @override
  String get shortcutNextTab => 'Переключить вкладку';

  @override
  String get themeAccentPalette => 'Акцентный цвет';

  @override
  String get themeColorStyle => 'Стиль цвета';

  @override
  String get themePaletteSakura => 'Сакура';

  @override
  String get themePaletteAzure => 'Лазурь';

  @override
  String get themePaletteAmber => 'Янтарь';

  @override
  String get themePaletteEmerald => 'Изумруд';

  @override
  String get themePaletteIris => 'Ирис';

  @override
  String get themePaletteMonochrome => 'Графит';

  @override
  String get themePaletteCustom => 'Свой';

  @override
  String get themeColorStyleVivid => 'Яркий';

  @override
  String get themeColorStyleTinted => 'Оттенок';

  @override
  String get themeColorStyleSoft => 'Мягкий';

  @override
  String get themeColorStyleMonochrome => 'Моно';

  @override
  String get backButtonTooltip => 'Назад';

  @override
  String get closeButtonTooltip => 'Закрыть';

  @override
  String get showMenuTooltip => 'Показать меню';

  @override
  String get modalBarrierDismissLabel => 'Закрыть';

  @override
  String get previousMonthTooltip => 'Предыдущий месяц';

  @override
  String get nextMonthTooltip => 'Следующий месяц';

  @override
  String get expandedIconTapHint => 'Свернуть';

  @override
  String get collapsedIconTapHint => 'Развернуть';

  @override
  String get licensesPageTitle => 'Лицензии';

  @override
  String licensesPackageDetailText(int count) {
    return '$count лиц.';
  }

  @override
  String tabLabel(int tabIndex, int tabCount) {
    return 'Вкладка $tabIndex из $tabCount';
  }

  @override
  String get pageSearchHint => 'Поиск на странице…';

  @override
  String get clearSearchTooltip => 'Очистить поиск';

  @override
  String get themeGlassMaterial => 'Стекло';

  @override
  String get themeGlassMaterialHint =>
      'Только для плавающих панелей; по умолчанию выключено';

  @override
  String get themeGlassNone => 'Выкл.';

  @override
  String get themeGlassStandard => 'Станд.';

  @override
  String get themeGlassUltra => 'Ультра';

  @override
  String get themeTabTransition => 'Переход вкладок';

  @override
  String get themeTabTransitionSlide => 'Сдвиг';

  @override
  String get themeTabTransitionFade => 'Затух.';

  @override
  String get themeTabTransitionNone => 'Нет';

  @override
  String get themeCustomColorTitle => 'Свой акцент';

  @override
  String get themeCustomColorGrid => 'Сетка';

  @override
  String get themeCustomColorSpectrum => 'Спектр';

  @override
  String get themeCustomColorSliders => 'Ползунки';

  @override
  String get themeCustomColorHexLabel => 'Цвет HEX';

  @override
  String get themeCustomColorReset => 'Сброс';

  @override
  String get themeStudioPreviewLabel => 'Предпросмотр';

  @override
  String get themeStudioTabGallery => 'Галерея';

  @override
  String get themeStudioTabSettings => 'Настройки';

  @override
  String get recommendationMode => 'Режим рекомендаций';

  @override
  String get recommendationModeOfficial => 'Официальный';

  @override
  String get recommendationModePersonalized => 'Персональный';

  @override
  String get recommendationModeOfficialActive => 'Рекомендации: Официальный';

  @override
  String get recommendationModePersonalizedActive =>
      'Рекомендации: Персональный';

  @override
  String get recommendationExploration => 'Баланс поиска';

  @override
  String get recommendationExplorationFocused => 'По интересам';

  @override
  String get recommendationExplorationBalanced => 'Баланс';

  @override
  String get recommendationExplorationExplore => 'Больше нового';

  @override
  String get recommendationProfileSettings => 'Профиль интересов';

  @override
  String get recommendationManagePreferences => 'Настроить интересы';

  @override
  String get cardActionNotInterested => 'Не интересно';

  @override
  String get cardActionUndoNotInterested => 'Вернуть в рекомендации';

  @override
  String get notInterestedApplied => 'Похожих работ станет меньше';

  @override
  String get notInterestedRemoved => 'Ограничение снято';

  @override
  String get notInterestedFailed => 'Не удалось обновить предпочтения';

  @override
  String get recommendationProfileTagsSection => 'Любимые теги';

  @override
  String get recommendationProfileAuthorsSection => 'Любимые авторы';

  @override
  String get recommendationProfileDislikesSection => 'Не интересно';

  @override
  String get recommendationProfileMaintenanceSection => 'Данные профиля';

  @override
  String get recommendationEmptyTags =>
      'Теги пока не собраны. Просматривайте и сохраняйте работы.';

  @override
  String get recommendationEmptyAuthors => 'Авторы пока не собраны.';

  @override
  String get recommendationEmptyDislikes => 'Список пуст.';

  @override
  String get recommendationSignedOutHint =>
      'Войдите в аккаунт для управления профилем интересов.';

  @override
  String get recommendationRemove => 'Убрать';

  @override
  String get recommendationRestore => 'Вернуть';

  @override
  String get recommendationTagRemoved => 'Тег убран из профиля';

  @override
  String get recommendationAuthorRemoved => 'Автор убран из профиля';

  @override
  String get recommendationDislikeRestored => 'Возвращено в рекомендации';

  @override
  String get recommendationRebuildProfile => 'Пересобрать из истории';

  @override
  String get recommendationRebuildHint =>
      'Пересчитать интересы по истории и отложенным.';

  @override
  String get recommendationRebuildDone => 'Профиль интересов пересобран';

  @override
  String get recommendationRebuildFailed => 'Не удалось пересобрать профиль';

  @override
  String get recommendationClearData => 'Очистить данные рекомендаций';

  @override
  String get recommendationClearConfirmTitle => 'Очистить данные рекомендаций?';

  @override
  String get recommendationClearConfirmBody =>
      'Удалит веса интересов, скрытые рекомендации и локальный кэш этого аккаунта. Закладки и история останутся.';

  @override
  String get recommendationClearDone => 'Данные рекомендаций очищены';

  @override
  String get recommendationClearFailed => 'Не удалось очистить данные';

  @override
  String get recommendationProfileLoadFailed => 'Не удалось загрузить профиль';
}
