// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get mediaChannel => 'Прослушивание книг';

  @override
  String get mediaPrevious => 'Предыдущий отрезок';

  @override
  String get mediaNext => 'Следующий отрезок';

  @override
  String get shelfTitle => 'Книги';

  @override
  String get settings => 'Настройки';

  @override
  String get fakeVoice => 'Подставной голос';

  @override
  String get addBook => 'Добавить книгу';

  @override
  String get continueReading => 'Продолжить';

  @override
  String get progressNew => 'новая';

  @override
  String get adding => 'Добавляется…';

  @override
  String get dismiss => 'Убрать';

  @override
  String get emptyTitle => 'Полка пуста';

  @override
  String get emptyBody =>
      'Добавьте книгу в FB2 или EPUB кнопкой «+» или откройте файл из другого приложения через «Открыть с помощью».';

  @override
  String get addFailedUnsupported => 'Этот формат не поддерживается';

  @override
  String get addFailedUnreadable => 'Не удалось прочитать книгу';

  @override
  String get addFailedProtected =>
      'Книга защищена от копирования, открыть её нельзя';

  @override
  String get deleteNarration => 'Удалить озвучку';

  @override
  String get deleteBook => 'Удалить книгу';

  @override
  String get deleteBookTitle => 'Удалить книгу?';

  @override
  String deleteBookBody(String title, String size) {
    return '«$title» и её озвучка удалятся с телефона. Освободится $size.';
  }

  @override
  String get deleteNarrationTitle => 'Удалить озвучку книги?';

  @override
  String deleteNarrationBody(String title, String size) {
    return 'Звук «$title» удалится, освободится $size. Чтобы послушать снова, его придётся озвучить и оплатить заново.';
  }

  @override
  String get cancel => 'Отмена';

  @override
  String get delete => 'Удалить';

  @override
  String get pickerTitle => 'Выбор файла';

  @override
  String get pickerNote =>
      'В прототипе — имитация системного окна выбора файла.';

  @override
  String get back => 'Назад';

  @override
  String get contents => 'Оглавление';

  @override
  String get textAppearance => 'Вид текста';

  @override
  String get listen => 'Слушать';

  @override
  String get readFromHere => 'Читать отсюда';

  @override
  String get toReadingPlace => 'К месту чтения';

  @override
  String percent(double value) {
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.percentPattern(localeName);
    final String valueString = valueNumberFormat.format(value);

    return '$valueString';
  }

  @override
  String ofBook(double value) {
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.percentPattern(localeName);
    final String valueString = valueNumberFormat.format(value);

    return '$valueString книги';
  }

  @override
  String note(String number) {
    return 'Примечание $number';
  }

  @override
  String get size => 'Размер';

  @override
  String get smaller => 'Мельче';

  @override
  String get larger => 'Крупнее';

  @override
  String get theme => 'Тема';

  @override
  String get asSystem => 'Как в системе';

  @override
  String get themeLight => 'Светлая';

  @override
  String get themeSepia => 'Сепия';

  @override
  String get themeDark => 'Тёмная';

  @override
  String get preparing => 'Готовлю голос…';

  @override
  String get waiting => 'Жду связь…';

  @override
  String get close => 'Закрыть';

  @override
  String get pause => 'Пауза';

  @override
  String get previous => 'Предыдущий абзац';

  @override
  String get next => 'Следующий абзац';

  @override
  String get speed => 'Скорость';

  @override
  String get sleepTimer => 'Таймер сна';

  @override
  String get voice => 'Голос';

  @override
  String minutesShort(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '$countString мин';
  }

  @override
  String get endOfChapterShort => 'глава';

  @override
  String speedValue(double value) {
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String valueString = valueNumberFormat.format(value);

    return '$valueString×';
  }

  @override
  String get endOfBook => 'Книга закончилась';

  @override
  String get endOfBookBody => 'Чтобы читать глазами, закройте панель.';

  @override
  String get error402Title => 'На счёте Gemini закончились деньги';

  @override
  String get error402Body =>
      'Пополните счёт и нажмите «Слушать» — продолжим с этого абзаца.';

  @override
  String error404Title(String model) {
    return 'Модель $model больше недоступна';
  }

  @override
  String get error404Body => 'Выберите другую модель.';

  @override
  String get errorKeyTitle => 'Google не принял ключ Gemini';

  @override
  String get errorKeyBody => 'Проверьте ключ в настройках и нажмите «Слушать».';

  @override
  String get changeKey => 'Изменить ключ';

  @override
  String get deleteKeyTitle => 'Удалить ключ Gemini?';

  @override
  String get deleteKeyBody => 'Сохранённый ключ будет удалён с этого телефона.';

  @override
  String get deleteKeyFailed =>
      'Не удалось удалить ключ из защищённого хранилища. Повторите попытку.';

  @override
  String get errorOtherTitle => 'Google отказал в озвучке';

  @override
  String google(String message) {
    return 'Google: «$message»';
  }

  @override
  String quoted(String message) {
    return '«$message»';
  }

  @override
  String get topUp => 'Пополнить';

  @override
  String get chooseModel => 'Выбрать модель';

  @override
  String linkStub(String url) {
    return 'В прототипе ссылки не открываются: $url';
  }

  @override
  String sleepMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count минуты',
      many: '$count минут',
      few: '$count минуты',
      one: '$count минута',
    );
    return '$_temp0';
  }

  @override
  String get sleepEndOfChapter => 'До конца главы';

  @override
  String get sleepOff => 'Выключить';

  @override
  String sleepActive(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'Пауза через $countString мин';
  }

  @override
  String get sleepActiveChapter => 'Пауза в конце главы';

  @override
  String get voiced => 'озвучена';

  @override
  String notVoicedEstimate(int minutes, double price) {
    final intl.NumberFormat minutesNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String minutesString = minutesNumberFormat.format(minutes);
    final intl.NumberFormat priceNumberFormat = intl.NumberFormat.currency(
      locale: localeName,
      symbol: '\$',
      decimalDigits: 2,
    );
    final String priceString = priceNumberFormat.format(price);

    return 'Не озвучено: ≈ $minutesString мин звука, ≈ $priceString';
  }

  @override
  String get downloadChapter => 'Скачать главу';

  @override
  String get downloadAgain => 'Скачать снова';

  @override
  String downloading(int ready, int total) {
    final intl.NumberFormat readyNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String readyString = readyNumberFormat.format(ready);
    final intl.NumberFormat totalNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String totalString = totalNumberFormat.format(total);

    return 'Озвучиваю: готово $readyString из $totalString мин';
  }

  @override
  String get downloadingWhileOpen => 'Идёт, пока приложение открыто.';

  @override
  String get downloadSavedNote => 'Готовое сохраняется';

  @override
  String get stopDownload => 'Остановить';

  @override
  String downloadStrip(double value) {
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.percentPattern(localeName);
    final String valueString = valueNumberFormat.format(value);

    return 'Скачиваю главу · $valueString';
  }

  @override
  String get stopShort => 'Стоп';

  @override
  String get downloadFailed => 'Скачивание остановилось';

  @override
  String voiceForBook(String title) {
    return 'для книги «$title»';
  }

  @override
  String get voiceForApp => 'для всех книг';

  @override
  String get voiceAsSettings => 'Как в настройках';

  @override
  String voiceNow(String name) {
    return 'сейчас $name';
  }

  @override
  String female(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'Женские · $countString';
  }

  @override
  String male(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'Мужские · $countString';
  }

  @override
  String get probe => 'Проба';

  @override
  String probeNote(String phrase) {
    return 'Проба читает одну и ту же фразу на языке книги: «$phrase» Стоит меньше цента и оплачивается один раз.';
  }

  @override
  String get probeFailed => 'Проба не удалась';

  @override
  String get geminiKey => 'Ключ Gemini';

  @override
  String get change => 'Изменить';

  @override
  String get whereKey => 'Где взять ключ: aistudio.google.com';

  @override
  String get needKey =>
      'Чтобы слушать, нужен ключ Gemini. Он вводится один раз и хранится только на телефоне.';

  @override
  String get pasteKey => 'Вставьте ключ';

  @override
  String get paste => 'Вставить';

  @override
  String get model => 'Модель';

  @override
  String perHour(double price) {
    final intl.NumberFormat priceNumberFormat = intl.NumberFormat.currency(
      locale: localeName,
      symbol: '\$',
      decimalDigits: 2,
    );
    final String priceString = priceNumberFormat.format(price);

    return '$priceString за час звука';
  }

  @override
  String get byDefault => 'по умолчанию';

  @override
  String get thirdCheaper => 'на треть дешевле';

  @override
  String price2027(double a, double b) {
    final intl.NumberFormat aNumberFormat = intl.NumberFormat.currency(
      locale: localeName,
      symbol: '\$',
      decimalDigits: 2,
    );
    final String aString = aNumberFormat.format(a);
    final intl.NumberFormat bNumberFormat = intl.NumberFormat.currency(
      locale: localeName,
      symbol: '\$',
      decimalDigits: 2,
    );
    final String bString = bNumberFormat.format(b);

    return 'С 1 января 2027 года Google берёт вдвое больше: $aString и $bString за час. Звук одной модели другой не засчитывается: после смены книги озвучиваются заново.';
  }

  @override
  String get spent => 'Потрачено';

  @override
  String money(double amount) {
    final intl.NumberFormat amountNumberFormat = intl.NumberFormat.currency(
      locale: localeName,
      symbol: '\$',
      decimalDigits: 2,
    );
    final String amountString = amountNumberFormat.format(amount);

    return '$amountString';
  }

  @override
  String get storage => 'Озвучка на телефоне';

  @override
  String get clear => 'Очистить';

  @override
  String get storageNote =>
      'Озвученное второй раз не оплачивается. После очистки его придётся озвучить и оплатить заново.';

  @override
  String get storageSingleBookHint =>
      'Озвучку одной книги можно удалить долгим нажатием на полке.';

  @override
  String get clearTitle => 'Очистить озвучку?';

  @override
  String clearBody(String size) {
    return 'Удалится $size звука всех книг и проб голоса. Чтобы послушать снова, его придётся озвучить и оплатить заново.';
  }

  @override
  String megabytes(int size) {
    final intl.NumberFormat sizeNumberFormat = intl.NumberFormat.decimalPattern(
      localeName,
    );
    final String sizeString = sizeNumberFormat.format(size);

    return '$sizeString МБ';
  }

  @override
  String gigabytes(double size) {
    final intl.NumberFormat sizeNumberFormat =
        intl.NumberFormat.decimalPatternDigits(
          locale: localeName,
          decimalDigits: 1,
        );
    final String sizeString = sizeNumberFormat.format(size);

    return '$sizeString ГБ';
  }

  @override
  String get language => 'Язык';

  @override
  String get langRu => 'Русский';

  @override
  String get langEn => 'English';

  @override
  String get langPl => 'Polski';

  @override
  String get langDe => 'Deutsch';

  @override
  String get langUk => 'Українська';

  @override
  String get voiceCharSoft => 'мягкий';

  @override
  String get voiceCharBreezy => 'лёгкий, непринуждённый';

  @override
  String get voiceCharBright => 'яркий';

  @override
  String get voiceCharCalm => 'спокойный';

  @override
  String get voiceCharSmooth => 'плавный';

  @override
  String get voiceCharClear => 'чёткий';

  @override
  String get voiceCharMature => 'зрелый';

  @override
  String get voiceCharFirm => 'твёрдый';

  @override
  String get voiceCharUpbeat => 'бодрый';

  @override
  String get voiceCharYouthful => 'молодой';

  @override
  String get voiceCharForward => 'напористый';

  @override
  String get voiceCharWarm => 'тёплый';

  @override
  String get voiceCharGentle => 'нежный';

  @override
  String get voiceCharFriendly => 'дружелюбный';

  @override
  String get voiceCharGravelly => 'с хрипотцой';

  @override
  String get voiceCharInformative => 'деловой';

  @override
  String get voiceCharBreathy => 'с придыханием';

  @override
  String get voiceCharExcitable => 'возбуждённый';

  @override
  String get voiceCharLively => 'живой';

  @override
  String get voiceCharKnowledgeable => 'знающий';

  @override
  String get voiceCharEven => 'ровный';

  @override
  String get voiceCharEasygoing => 'непринуждённый';

  @override
  String get voiceCharConversational => 'разговорный';

  @override
  String get translationLanguage => 'Язык перевода';

  @override
  String get sameAsInterface => 'Как интерфейс';

  @override
  String get readingMode => 'Текст на экране';

  @override
  String get viewOriginal => 'Оригинал';

  @override
  String get viewTranslation => 'Перевод';

  @override
  String get viewBilingual => 'Двуязычный';

  @override
  String get narrationSource => 'Язык озвучки';

  @override
  String get translateChapterAhead => 'Перевести всю главу';

  @override
  String get retranslateChapter => 'Перевести главу заново';

  @override
  String get translatingProgress => 'Перевожу…';

  @override
  String translationSettingsHint(String lang) {
    return 'Целевой язык: $lang';
  }

  @override
  String get changeInSettings => 'В настройках';

  @override
  String get recapTitle => 'Что было раньше?';

  @override
  String get recapLoading => 'Собираю пересказ без спойлеров…';

  @override
  String get recapEmpty =>
      'Пока нечего пересказывать — прочитайте немного вперёд.';

  @override
  String get recapCharacters => 'Персонажи и места';

  @override
  String get recapLiveChapter => 'Текущая глава (до места чтения)';

  @override
  String get recapRetry => 'Повторить';

  @override
  String recapProgress(int done, int total) {
    return 'Обработано разделов: $done из $total';
  }

  @override
  String get langEs => 'Español';

  @override
  String get langFr => 'Français';

  @override
  String get langIt => 'Italiano';

  @override
  String get langPt => 'Português';

  @override
  String get audioQuote => 'Аудиоцитата';

  @override
  String get quoteReaderShort => 'Цитата';

  @override
  String get quoteBuilderTitle => 'Конструктор цитаты';

  @override
  String get quoteWatermark => 'Создано с помощью Book AudioReader';

  @override
  String get quoteThemeCover => 'Обложка';

  @override
  String get quoteThemePaper => 'Бумага';

  @override
  String get quoteThemeSepia => 'Сепия';

  @override
  String get quoteThemeDark => 'Тёмная';

  @override
  String get quoteFormatVertical => '9:16 Сторис';

  @override
  String get quoteFormatPortrait => '4:5 Пост';

  @override
  String get quoteFormatSquare => '1:1 Квадрат';

  @override
  String get quoteExportVideo => 'Видео MP4';

  @override
  String get quoteExportVoice => 'Голосовое сообщение';

  @override
  String get quoteExportImage => 'Картинка PNG';

  @override
  String get quoteExportMarkdown => 'Скопировать текст';

  @override
  String get quoteExportVideoSub => 'Карточка с голосом чтеца';

  @override
  String get quoteExportVoiceSub => 'для Telegram';

  @override
  String get quoteExportImageSub => 'Без озвучки · мгновенно';

  @override
  String get quoteExportMarkdownSub => 'для заметок, с автором и главой';

  @override
  String get quoteCopied => 'Текст скопирован';

  @override
  String get quoteFragmentButton => 'Фрагмент';

  @override
  String get quoteStyleButton => 'Вид';

  @override
  String get quoteShareButton => 'Поделиться';

  @override
  String get quoteFragmentTitle => 'Выбрать фрагмент';

  @override
  String get quoteFragmentHint =>
      'Нажмите на слово, чтобы сдвинуть ближайшую границу, или потяните капли.';

  @override
  String get quoteDone => 'Готово';

  @override
  String get quoteLoadEarlierParagraph => 'Показать абзац выше';

  @override
  String get quoteLoadLaterParagraph => 'Показать абзац ниже';

  @override
  String get quoteFontSizeLabel => 'Размер шрифта';

  @override
  String quoteFontSizeAuto(String size) {
    return 'Авто ($size)';
  }

  @override
  String quoteFontSizeValue(int size) {
    return '$size пт';
  }

  @override
  String get quoteFontSizeMaxHint => 'макс.';

  @override
  String get quoteResetAuto => 'Авто';

  @override
  String get quoteThemeLabel => 'Вид карточки';

  @override
  String get quoteAspectLabel => 'Пропорции';

  @override
  String get quoteAspectAuto => 'Авто';

  @override
  String get quoteBilingualToggle => 'Двуязычная цитата';

  @override
  String get quoteBilingualHint => 'Показывать оригинал над переводом';

  @override
  String quoteOverflowBadge(int count) {
    return 'Не поместилось ~$count';
  }

  @override
  String get quoteOverflowBanner =>
      'В этом формате текст не помещается целиком';

  @override
  String get quoteSwitchVertical => 'Переключить на 9:16';

  @override
  String get quoteTrimFragmentAction => 'Сократить';

  @override
  String get quoteOverflowExportHint =>
      'Карточка переполнена — уменьшите шрифт, выберите 9:16 или отправьте звук / текст.';

  @override
  String get quotePreviewPrepare => 'Послушать (создаст озвучку)';

  @override
  String get quotePreviewCached => 'Послушать (из кэша)';

  @override
  String get quotePreviewPreparing => 'Готовим озвучку…';

  @override
  String quotePreviewPlaying(String elapsed, String total) {
    return 'Пауза · $elapsed / $total';
  }

  @override
  String get quoteShareConfirmAudio => 'Создать и поделиться';

  @override
  String get quoteShareConfirmReady => 'Поделиться';

  @override
  String get quoteShareConfirmImage => 'Поделиться PNG';

  @override
  String quoteCharCount(int count) {
    return '$count / 1000 симв.';
  }

  @override
  String get quoteAudioCached => 'Готовый звук из книги (0 списаний)';

  @override
  String get quoteAudioCustom =>
      'Выбрана своя граница — звук создаётся отдельно';

  @override
  String get continueChapterTranslation => 'Продолжить перевод';

  @override
  String get translationLanguageGlobalHint => 'Применяется ко всем книгам';

  @override
  String get translationErrorTitle => 'Не удалось перевести';

  @override
  String get translationErrorKey => 'Проверьте ключ Gemini в настройках.';

  @override
  String get translationErrorPayment =>
      'На счёте Gemini закончились средства. Пополните баланс и повторите.';

  @override
  String get translationErrorNetwork =>
      'Ошибка соединения. Проверьте сеть и повторите попытку.';

  @override
  String get translationErrorValidation =>
      'Не удалось проверить перевод этого фрагмента. Попробуйте ещё раз.';

  @override
  String get translationErrorRequest =>
      'Сервис перевода отклонил запрос. Попробуйте позже.';

  @override
  String translationErrorBlocked(String message) {
    return 'Google заблокировал перевод: «$message»';
  }

  @override
  String get translationErrorGeneric =>
      'Не удалось выполнить перевод. Попробуйте ещё раз.';

  @override
  String get recapTruncatedNotice =>
      'Показаны последние главы, чтобы пересказ собрался быстрее.';
}
