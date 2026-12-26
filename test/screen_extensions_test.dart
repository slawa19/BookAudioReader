import 'dart:async';

import 'package:audiobook_reader/app/app.dart';
import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/playback/chapter_download.dart';
import 'package:audiobook_reader/playback/narration.dart';
import 'package:audiobook_reader/playback/voice_sample.dart';
import 'package:audiobook_reader/reader/page_style.dart';
import 'package:audiobook_reader/screens/l10n/app_localizations.dart';
import 'package:audiobook_reader/screens/player_panel.dart';
import 'package:audiobook_reader/screens/reader_screen.dart';
import 'package:audiobook_reader/screens/reader_sheets.dart';
import 'package:audiobook_reader/screens/screen_extensions.dart';
import 'package:audiobook_reader/screens/services.dart';
import 'package:audiobook_reader/screens/settings_screen.dart';
import 'package:audiobook_reader/screens/toc_screen.dart';
import 'package:audiobook_reader/screens/voice_screen.dart';
import 'package:audiobook_reader/translation/coordinator.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/recap.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:audiobook_reader/tts/voices.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/harness.dart';

class _DefaultExtensions extends ScreenExtensions {
  const _DefaultExtensions();
}

class _FakeExtensions extends ScreenExtensions {
  _FakeExtensions({this.notifier});

  final ChangeNotifier? notifier;
  bool bypassKeyGate = false;
  bool autoSaveBlur = true;
  bool trimOnSave = false;
  bool validateKeyResult = true;
  bool showKeySection = true;
  bool showSpent = true;
  bool? personalKeyOverride;
  bool compactAppBar = false;
  bool compactProbe = false;
  bool topStripEnabled = false;
  bool cancelRecap = false;
  bool deferRecap = false;
  bool popRecapCancelled = false;
  bool allowDownload = true;

  Future<bool> Function(ServiceAction action, Object origin)? onAuthorize;
  Future<bool> Function(BuildContext context, Object origin)? onAuthorizeDownload;
  void Function(Object origin)? onLeave;
  VoidCallback? onCancelPending;
  VoidCallback? onKeySaved;
  VoidCallback? onTopUp;
  Widget? settingsTop;
  Widget? settingsBottom;
  Widget? translationFooter;
  Widget? recapFooter;
  Widget? topStripWidget;
  Widget? Function(BuildContext context, VoidCallback? onListenNow)? tocGuardBuilder;
  String? modelSubtitle;
  String? downloadEstimate;
  String? downloadError;
  VoiceErrorDisplay? voiceError;
  String? translationError;
  bool Function(NarrationError? error)? cancelledPlaybackCheck;

  final List<String> validatedKeys = [];
  final List<bool> openSettingsCalls = [];
  final List<ServiceAction> authorizedActions = [];
  final List<Object> authorizedOrigins = [];
  final List<Object> leftOrigins = [];
  final List<VoidCallback?> seenGuardListenNow = [];
  int cancelPendingCalls = 0;
  int keySavedCalls = 0;

  @override
  Listenable? get listenable => notifier;

  @override
  bool get bypassesPersonalKeyGate => bypassKeyGate;

  @override
  Future<bool> authorize(ServiceAction action, Object origin) async {
    authorizedActions.add(action);
    authorizedOrigins.add(origin);
    return onAuthorize != null ? onAuthorize!(action, origin) : true;
  }

  @override
  void leave(Object origin) {
    leftOrigins.add(origin);
    onLeave?.call(origin);
  }

  @override
  void cancelPending() {
    cancelPendingCalls++;
    onCancelPending?.call();
  }

  @override
  bool get useCompactSettingsAppBar => compactAppBar;

  @override
  void onOpenSettings({required bool focusKey}) => openSettingsCalls.add(focusKey);

  @override
  bool get showPersonalKeySection => showKeySection;

  @override
  bool get showSpentSection => showSpent;

  @override
  bool? get hasPersonalKeyOverride => personalKeyOverride;

  @override
  bool get autoSaveKeyOnBlur => autoSaveBlur;

  @override
  bool get trimKeyOnSave => trimOnSave;

  @override
  bool validatePersonalKey(BuildContext context, String trimmedKey) {
    validatedKeys.add(trimmedKey);
    return validateKeyResult;
  }

  @override
  void onPersonalKeySaved() {
    keySavedCalls++;
    onKeySaved?.call();
  }

  @override
  Widget? buildSettingsTop(BuildContext context) => settingsTop;

  @override
  Widget? buildSettingsBottom(BuildContext context) => settingsBottom;

  @override
  Widget? buildKeyFieldSaveAction(BuildContext context, VoidCallback onSave) => null;

  @override
  String? formatModelSubtitle(BuildContext context, TtsModel model) => modelSubtitle;

  @override
  Widget? buildModelSheet(BuildContext context, TtsModel current) => null;

  @override
  Widget? buildVoiceTopNotice(BuildContext context) => null;

  @override
  bool get compactProbePhrase => compactProbe;

  @override
  VoiceErrorDisplay? formatVoiceError(BuildContext context, String? rawError) => voiceError;

  @override
  bool get hasPlayerTopStrip => topStripEnabled;

  @override
  Widget? buildPlayerTopStrip(BuildContext context, VoidCallback onTopUp) =>
      topStripWidget ??
      Container(
        key: const Key('ext-top-strip'),
        height: 52,
        alignment: Alignment.center,
        child: TextButton(
          onPressed: onTopUp,
          child: const Text('Top up strip'),
        ),
      );

  @override
  bool isCancelledPlaybackError(NarrationError? error) => cancelledPlaybackCheck?.call(error) ?? false;

  @override
  void onPlayerTopUp(BuildContext context, VoidCallback fallbackAction) {
    if (onTopUp != null) {
      onTopUp!();
    } else {
      fallbackAction();
    }
  }

  @override
  Widget? buildTocDownloadGuard(BuildContext context, {VoidCallback? onListenNow}) {
    seenGuardListenNow.add(onListenNow);
    return tocGuardBuilder?.call(context, onListenNow);
  }

  @override
  Future<bool> authorizeChapterDownload(BuildContext context, Object origin) async {
    authorizedOrigins.add(origin);
    if (onAuthorizeDownload != null) return onAuthorizeDownload!(context, origin);
    return allowDownload;
  }

  @override
  String? formatDownloadEstimate(BuildContext context, int minutes) => downloadEstimate;

  @override
  String? formatDownloadError(BuildContext context, String? rawMessage) => downloadError;

  @override
  String? formatTranslationError(BuildContext context, Object error) => translationError;

  @override
  Widget? buildTranslationFooter(BuildContext context) => translationFooter;

  @override
  Widget? buildRecapFooter(BuildContext context) => recapFooter;

  @override
  bool get deferRecapLoad => deferRecap;

  @override
  bool get cancelRecapOnDispose => cancelRecap;

  @override
  bool get popRecapOnCancelled => popRecapCancelled;
}

class _TestRecapEngine implements RecapEngine {
  _TestRecapEngine({this.error, this.summary = 'Chapter summary.'});
  Object? error;
  String summary;
  @override
  Future<RecapResponse> summarize(RecapRequest request, {Duration? timeout}) async {
    if (error != null) throw error!;
    return RecapResponse(summary: summary);
  }
}

Book _sampleBook({int paragraphs = 40}) => Book(
      id: 'ext-book',
      title: 'Test Book',
      author: 'Author',
      language: 'en',
      chapters: [
        Chapter(title: 'Chapter One', level: 1, firstBlock: 0, blockCount: paragraphs),
        Chapter(
          title: 'Very Long Nested Chapter Title In Polish Localization',
          level: 2,
          firstBlock: 0,
          blockCount: 1,
        ),
      ],
      blocks: [
        for (var i = 0; i < paragraphs; i++)
          Block(
            index: i,
            kind: BlockKind.paragraph,
            text:
                'Paragraph $i carries enough prose words to fill multiple lines on a phone screen while testing bottom reservation geometry carefully.',
          ),
      ],
      notes: const {
        'n1': Note(id: 'n1', blocks: [Block(index: 0, kind: BlockKind.paragraph, text: 'Footnote text.')]),
      },
    );

AppServices _wrapServices(
  Prototype p, {
  ScreenExtensions? extensions,
  TranslationCoordinator? translator,
  RecapCoordinator? recap,
}) =>
    AppServices(
      library: p.library,
      settings: p.settings,
      narration: p.narration,
      downloads: p.downloads,
      sampler: p.sampler,
      audio: p.audio,
      tariffs: p.services.tariffs,
      addBook: p.services.addBook,
      openUrl: p.services.openUrl,
      spentByMonth: p.services.spentByMonth,
      themePreviews: p.services.themePreviews,
      extensions: extensions,
      translator: translator ?? p.translator,
      recap: recap ?? p.recap,
      quoteAudio: p.services.quoteAudio,
      quoteExporter: p.services.quoteExporter,
      quotePreviewPlayer: p.services.quotePreviewPlayer,
      translationLanguage: p.services.translationLanguage,
      fakeTts: p.services.fakeTts,
    );

Future<void> _showApp(
  WidgetTester tester,
  Widget home, {
  String locale = 'en',
  Size size = phone412,
  double textScale = 1.0,
}) async {
  tester.view.devicePixelRatio = 2.0;
  tester.view.physicalSize = size * 2.0;
  tester.view.padding = const FakeViewPadding(top: 32 * 2, bottom: 20 * 2);
  tester.view.viewPadding = const FakeViewPadding(top: 32 * 2, bottom: 20 * 2);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  tester.platformDispatcher.localesTestValue = [Locale(locale)];
  tester.platformDispatcher.localeTestValue = Locale(locale);
  addTearDown(() {
    tester.view.reset();
    tester.platformDispatcher.clearAllTestValues();
  });
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(locale),
      localizationsDelegates: [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('extensions == null matches const _DefaultExtensions() across all 6 screens', (tester) async {
    final p = await pumpPrototype(tester, locale: 'en');
    final book = _sampleBook();
    final nullSvc = _wrapServices(p);
    final defSvc = _wrapServices(p, extensions: const _DefaultExtensions());

    for (final (name, builder) in <(String, Widget Function(AppServices))>[
      ('SettingsScreen', (s) => SettingsScreen(services: s)),
      ('VoiceScreen', (s) => VoiceScreen(services: s, book: book)),
      ('TocScreen', (s) => TocScreen(services: s, book: book, current: 0)),
      ('ReaderScreen', (s) => ReaderScreen(services: s, book: book)),
      (
        'PlayerPanel',
        (s) => Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: PlayerPanel(
                  narration: s.narration,
                  settings: s.settings,
                  voiceName: s.settings.voice,
                  following: true,
                  onBackToReading: () {},
                  onClose: () {},
                  onVoice: () {},
                  onSpeed: () {},
                  onSleep: () {},
                  onTopUp: () {},
                  onChooseModel: () {},
                  onChangeKey: () {},
                  onPlay: () {},
                  onPrevious: () {},
                  onNext: () {},
                  extensions: s.extensions,
                  bottomInset: 0,
                ),
              ),
            ),
      ),
    ]) {
      await _showApp(tester, builder(nullSvc));
      final textsNull = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList();
      final keysNull = tester.allWidgets.where((w) => w.key is ValueKey<String>).map((w) => w.key).toList();

      await _showApp(tester, builder(defSvc));
      final textsDef = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList();
      final keysDef = tester.allWidgets.where((w) => w.key is ValueKey<String>).map((w) => w.key).toList();

      expect(textsDef, textsNull, reason: '$name text list differs');
      expect(keysDef, keysNull, reason: '$name key list differs');
      expect(tester.takeException(), isNull, reason: '$name threw');
    }

    // Also verify ReaderSheets (translation, recap, note).
    final recapCoord = RecapCoordinator(engine: _TestRecapEngine(), store: MemoryRecapStore());
    final trCoord = TranslationCoordinator(engine: FakeTranslationEngine(), store: MemoryTranslationStore());
    addTearDown(trCoord.dispose);
    for (final (sheetName, open) in <(String, Future<void> Function(BuildContext, ScreenExtensions?))>[
      (
        'TranslationSheet',
        (ctx, ext) => showTranslationSheet(
              ctx,
              extensions: ext,
              book: book,
              chapterIndex: 0,
              library: p.library,
              settings: p.settings,
              resolveTargetLang: p.services.effectiveTranslationLanguage,
              translator: trCoord,
              onNarrationSourceChanged: () {},
              onTargetLanguageChanged: () {},
            ),
      ),
      (
        'RecapSheet',
        (ctx, ext) => showRecapSheet(
              ctx,
              extensions: ext,
              book: book,
              currentBlock: 0,
              targetLang: 'en',
              preferTranslation: false,
              recap: recapCoord,
            ),
      ),
      (
        'NoteSheet',
        (ctx, ext) => showNoteSheet(
              ctx,
              extensions: ext,
              book: book,
              noteId: 'n1',
              style: PageStyle(fontSize: 18, lineHeight: 28, textScaler: TextScaler.noScaling),
            ),
      ),
    ]) {
      late BuildContext hostContext;
      await _showApp(
        tester,
        Scaffold(
          body: Builder(builder: (ctx) {
            hostContext = ctx;
            return const SizedBox.shrink();
          }),
        ),
      );
      unawaited(open(hostContext, null));
      await tester.pumpAndSettle();
      final textsNull = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList();
      Navigator.of(hostContext).pop();
      await tester.pumpAndSettle();

      unawaited(open(hostContext, const _DefaultExtensions()));
      await tester.pumpAndSettle();
      final textsDef = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList();
      Navigator.of(hostContext).pop();
      await tester.pumpAndSettle();

      expect(textsDef, textsNull, reason: '$sheetName text list differs');
    }
  });

  testWidgets('SettingsScreen._saveKey validates, trims, skips empty/rejected, and respects autoSaveKeyOnBlur',
      (tester) async {
    final p = await pumpPrototype(tester, locale: 'en');
    p.settings.apiKey = null;
    final ext = _FakeExtensions()
      ..autoSaveBlur = false
      ..trimOnSave = true;
    await _showApp(tester, SettingsScreen(services: _wrapServices(p, extensions: ext), focusKey: true));
    expect(ext.openSettingsCalls, [true]);

    final field = find.byKey(const Key('key-field'));
    // Empty submit does not write or call onPersonalKeySaved.
    await tester.showKeyboard(field);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(p.settings.hasApiKey, isFalse);
    expect(ext.keySavedCalls, 0);

    // Re-open editing mode.
    await _showApp(tester, SettingsScreen(services: _wrapServices(p, extensions: ext), focusKey: true));
    // Whitespace-only input does not write or call onPersonalKeySaved.
    await tester.enterText(field, '   ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(p.settings.hasApiKey, isFalse);
    expect(ext.keySavedCalls, 0);

    // Rejected validation keeps field open and never writes.
    await _showApp(tester, SettingsScreen(services: _wrapServices(p, extensions: ext), focusKey: true));
    ext.validateKeyResult = false;
    await tester.enterText(field, '  bad-key  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(ext.validatedKeys.last, 'bad-key');
    expect(p.settings.hasApiKey, isFalse);
    expect(ext.keySavedCalls, 0);
    expect(find.byKey(const Key('key-field')), findsOneWidget);

    // autoSaveKeyOnBlur == false: unfocusing does not save.
    ext.validateKeyResult = true;
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(p.settings.hasApiKey, isFalse);
    expect(ext.keySavedCalls, 0);

    // autoSaveKeyOnBlur == true (default): blur still respects validatePersonalKey, trimKeyOnSave, and onPersonalKeySaved.
    ext.autoSaveBlur = true;
    ext.validateKeyResult = false;
    await _showApp(tester, SettingsScreen(services: _wrapServices(p, extensions: ext), focusKey: true));
    await tester.enterText(field, '  bad-blur  ');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(p.settings.hasApiKey, isFalse);
    expect(ext.keySavedCalls, 0);

    ext.validateKeyResult = true;
    await tester.enterText(field, '  AIzaBlurValid123  ');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(p.settings.apiKey, 'AIzaBlurValid123');
    expect(ext.keySavedCalls, 1);

    // Clear and test autoSaveKeyOnBlur == false.
    p.settings.apiKey = null;
    ext.autoSaveBlur = false;
    ext.keySavedCalls = 0;

    // Valid non-empty key trims, writes, and fires onPersonalKeySaved once.
    await _showApp(tester, SettingsScreen(services: _wrapServices(p, extensions: ext), focusKey: true));
    await tester.enterText(field, '  AIzaValidKey123  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(p.settings.apiKey, 'AIzaValidKey123');
    expect(ext.keySavedCalls, 1);
  });

  testWidgets('origin ownership: leave(state) and cancelPending() fire on dispose; denial aborts cleanly',
      (tester) async {
    final p = await pumpPrototype(tester, locale: 'en');
    final book = _sampleBook();
    final pendingAuth = Completer<bool>();
    final ext = _FakeExtensions()
      ..onAuthorize = ((action, origin) => pendingAuth.future)
      ..onAuthorizeDownload = ((ctx, origin) => pendingAuth.future);

    // VoiceScreen
    late BuildContext navCtx;
    await _showApp(
      tester,
      Scaffold(
        body: Builder(builder: (ctx) {
          navCtx = ctx;
          return const SizedBox.shrink();
        }),
      ),
    );
    final svc = _wrapServices(p, extensions: ext);
    unawaited(Navigator.of(navCtx).push(MaterialPageRoute<void>(builder: (_) => VoiceScreen(services: svc))));
    await tester.pumpAndSettle();
    final voiceState = tester.state(find.byType(VoiceScreen));
    await tester.tap(find.byKey(const Key('probe-Achernar')));
    await tester.pump();
    expect(ext.authorizedActions.last, ServiceAction.voiceSample);
    expect(identical(ext.authorizedOrigins.last, voiceState), isTrue);
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();
    expect(ext.leftOrigins.any((o) => identical(o, voiceState)), isTrue);
    expect(p.sampler.state, SampleState.idle);

    // TocScreen
    final tocPending = Completer<bool>();
    ext.onAuthorizeDownload = (ctx, origin) => tocPending.future;
    unawaited(
      Navigator.of(navCtx).push(
        MaterialPageRoute<void>(builder: (_) => TocScreen(services: svc, book: book, current: 0)),
      ),
    );
    await tester.pumpAndSettle();
    final tocState = tester.state(find.byType(TocScreen));
    await tester.tap(find.byKey(const Key('download-start')));
    await tester.pump();
    expect(identical(ext.authorizedOrigins.last, tocState), isTrue);
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();
    expect(ext.leftOrigins.any((o) => identical(o, tocState)), isTrue);
    tocPending.complete(false);
    await tester.pump();
    expect(p.downloads.task, isNull);

    // ReaderScreen cancelPending() on dispose
    final readerPending = Completer<bool>();
    ext.onAuthorize = (action, origin) => readerPending.future;
    unawaited(
      Navigator.of(navCtx).push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(services: svc, book: book))),
    );
    await tester.pumpAndSettle();
    final rState = tester.state<ReaderScreenState>(find.byType(ReaderScreen));
    rState.listen();
    await tester.pump();
    expect(identical(ext.authorizedOrigins.last, rState), isTrue);
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();
    expect(ext.cancelPendingCalls, 1);
    readerPending.complete(false);
    await tester.pump();
    expect(p.narration.state, NarrationState.idle);

    // Translation sheet leave(origin) & denial does not mutate viewMode
    final trPending = Completer<bool>();
    ext.onAuthorize = (action, origin) => trPending.future;
    p.library.setBookViewMode(book.id, ViewMode.original);
    final trCoord = TranslationCoordinator(engine: FakeTranslationEngine(), store: MemoryTranslationStore());
    addTearDown(trCoord.dispose);
    unawaited(
      showTranslationSheet(
        navCtx,
        extensions: ext,
        book: book,
        chapterIndex: 0,
        library: p.library,
        settings: p.settings,
        resolveTargetLang: p.services.effectiveTranslationLanguage,
        translator: trCoord,
        onNarrationSourceChanged: () {},
        onTargetLanguageChanged: () {},
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('view-mode-translation')));
    await tester.pump();
    final trOrigin = ext.authorizedOrigins.last;
    expect(ext.authorizedActions.last, ServiceAction.translation);
    trPending.complete(false);
    await tester.pump();
    expect(p.library.bookViewMode(book.id), ViewMode.original);
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();
    expect(ext.leftOrigins.any((o) => identical(o, trOrigin)), isTrue);

    // Switching narration source to translation also awaits authorize(ServiceAction.translation, this).
    final narSrcPending = Completer<bool>();
    ext.onAuthorize = (action, origin) => narSrcPending.future;
    p.library.setBookNarrationSource(book.id, NarrationSource.original);
    unawaited(
      showTranslationSheet(
        navCtx,
        extensions: ext,
        book: book,
        chapterIndex: 0,
        library: p.library,
        settings: p.settings,
        resolveTargetLang: p.services.effectiveTranslationLanguage,
        translator: trCoord,
        onNarrationSourceChanged: () {},
        onTargetLanguageChanged: () {},
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('narration-source-translation')));
    await tester.pump();
    narSrcPending.complete(false);
    await tester.pump();
    expect(p.library.bookNarrationSource(book.id), NarrationSource.original);
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();
  });

  testWidgets('RecapSheet route-safe dismissal keeps top modal and handles dispose while authorize pending',
      (tester) async {
    final book = _sampleBook();
    final recapCoord = RecapCoordinator(engine: _TestRecapEngine(), store: MemoryRecapStore());
    late BuildContext navCtx;
    await _showApp(
      tester,
      Scaffold(
        body: Builder(builder: (ctx) {
          navCtx = ctx;
          return const SizedBox.shrink();
        }),
      ),
    );

    // (a) Denial while another modal sits above the recap sheet removes ONLY the recap route.
    final authGate = Completer<bool>();
    final ext = _FakeExtensions()
      ..onAuthorize = ((action, origin) => authGate.future)
      ..cancelRecap = true
      ..popRecapCancelled = true;
    var recapFutureDone = false;
    final recapFuture = showRecapSheet(
      navCtx,
      extensions: ext,
      book: book,
      currentBlock: 0,
      targetLang: 'en',
      preferTranslation: false,
      recap: recapCoord,
    ).then((_) => recapFutureDone = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('recap-sheet')), findsOneWidget);
    unawaited(
      showDialog<void>(
        context: navCtx,
        builder: (_) => const AlertDialog(key: Key('top-modal'), title: Text('Consent modal')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('top-modal')), findsOneWidget);

    authGate.complete(false);
    await tester.pumpAndSettle();
    await recapFuture;
    expect(recapFutureDone, isTrue);
    expect(find.byKey(const Key('recap-sheet')), findsNothing);
    expect(find.byKey(const Key('top-modal')), findsOneWidget);
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();

    // (b) Disposing recap sheet while authorize is pending, then completing throws zero errors.
    final authGate2 = Completer<bool>();
    ext.onAuthorize = (action, origin) => authGate2.future;
    unawaited(
      showRecapSheet(
        navCtx,
        extensions: ext,
        book: book,
        currentBlock: 0,
        targetLang: 'en',
        preferTranslation: false,
        recap: recapCoord,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final recapOrigin = ext.authorizedOrigins.last;
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();
    expect(ext.leftOrigins.any((o) => identical(o, recapOrigin)), isTrue);
    authGate2.complete(false);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // (c) popRecapOnCancelled removes ONLY the recap route while a top modal sits above it.
    final cancelGate = Completer<RecapResponse>();
    final cancelRecapCoord = RecapCoordinator(
      engine: _CompleterRecapEngine(cancelGate.future),
      store: MemoryRecapStore(),
    );
    ext.onAuthorize = null;
    unawaited(
      showRecapSheet(
        navCtx,
        extensions: ext,
        book: book,
        currentBlock: 0,
        targetLang: 'en',
        preferTranslation: false,
        recap: cancelRecapCoord,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('recap-sheet')), findsOneWidget);
    unawaited(
      showDialog<void>(
        context: navCtx,
        builder: (_) => const AlertDialog(key: Key('top-modal-cancel'), title: Text('Alert')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    cancelGate.completeError(const TranslationError('cancelled', reason: TranslationErrorReason.cancelled));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recap-sheet')), findsNothing);
    expect(find.byKey(const Key('top-modal-cancel')), findsOneWidget);
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();
  });

  testWidgets('Recap and Translation footers respect placement rules', (tester) async {
    final p = await pumpPrototype(tester, locale: 'en');
    final book = _sampleBook();
    final trCoord = TranslationCoordinator(engine: FakeTranslationEngine(), store: MemoryTranslationStore());
    addTearDown(trCoord.dispose);
    final ext = _FakeExtensions()
      ..translationFooter = const Text('TR_FOOTER', key: Key('tr-footer'))
      ..recapFooter = const Text('RECAP_FOOTER', key: Key('recap-footer'));
    late BuildContext navCtx;
    await _showApp(
      tester,
      Scaffold(
        body: Builder(builder: (ctx) {
          navCtx = ctx;
          return const SizedBox.shrink();
        }),
      ),
    );

    // Translation footer sits below target language tile.
    unawaited(
      showTranslationSheet(
        navCtx,
        extensions: ext,
        book: book,
        chapterIndex: 0,
        library: p.library,
        settings: p.settings,
        resolveTargetLang: p.services.effectiveTranslationLanguage,
        translator: trCoord,
        onNarrationSourceChanged: () {},
        onTargetLanguageChanged: () {},
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byKey(const Key('tr-footer'))).dy,
      greaterThan(tester.getBottomLeft(find.byKey(const Key('translation-target-language'))).dy),
    );
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();

    // Recap footer hidden while loading, on error, and on empty; shown when non-empty.
    final loadingEngine = _TestRecapEngine(summary: 'Actual recap text.');
    final recapCoord = RecapCoordinator(engine: loadingEngine, store: MemoryRecapStore());
    final gate = Completer<bool>();
    ext.onAuthorize = (action, origin) => gate.future;
    unawaited(
      showRecapSheet(
        navCtx,
        extensions: ext,
        book: book,
        currentBlock: 0,
        targetLang: 'en',
        preferTranslation: false,
        recap: recapCoord,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('recap-footer')), findsNothing);
    gate.complete(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recap-footer')), findsOneWidget);
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();

    // Empty recap (currentBlock: 0, no content up to boundary) hides footer.
    final emptyCoord = RecapCoordinator(engine: _TestRecapEngine(summary: ''), store: MemoryRecapStore());
    ext.onAuthorize = null;
    unawaited(
      showRecapSheet(
        navCtx,
        extensions: ext,
        book: Book(
          id: 'empty-book',
          title: 'Empty',
          author: 'A',
          language: 'en',
          chapters: const [Chapter(title: 'Ch1', level: 1, firstBlock: 0, blockCount: 1)],
          blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: '   ')],
          notes: const {},
        ),
        currentBlock: 0,
        targetLang: 'en',
        preferTranslation: false,
        recap: emptyCoord,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recap-footer')), findsNothing);
    Navigator.of(navCtx).pop();
    await tester.pumpAndSettle();

    // Error recap hides footer.
    final errCoord = RecapCoordinator(
      engine: _TestRecapEngine(error: const TranslationError('offline', reason: TranslationErrorReason.network)),
      store: MemoryRecapStore(),
    );
    unawaited(
      showRecapSheet(
        navCtx,
        extensions: ext,
        book: book,
        currentBlock: 0,
        targetLang: 'en',
        preferTranslation: false,
        recap: errCoord,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recap-footer')), findsNothing);
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('PlayerPanel + ReaderScreen reserve height on first frame and settled at ${scale}x', (tester) async {
      final p = await pumpPrototype(tester, locale: 'en', size: phone393, textScale: scale);
      final book = _sampleBook(paragraphs: 60);
      final notifier = _TestNotifier();
      addTearDown(notifier.dispose);
      final ext = _FakeExtensions(notifier: notifier)..topStripEnabled = false;
      final svc = _wrapServices(p, extensions: ext);
      await _showApp(tester, ReaderScreen(services: svc, book: book), size: phone393, textScale: scale);
      p.narration.demoShow('playing', book: book, fromBlock: 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Flip hasPlayerTopStrip -> true and check the VERY FIRST rendered frame before MeasureSize fires.
      ext.topStripEnabled = true;
      notifier.ping();
      await tester.pump();
      final rState = tester.state<ReaderScreenState>(find.byType(ReaderScreen));
      expect(
        rState.pagePadding.bottom,
        greaterThanOrEqualTo(PlayerPanel.controlsHeight + PlayerPanel.topStripFallbackHeight * scale + 20 + 16),
      );

      // After MeasureSize settles, panel top stays below bottom of reserved page area.
      await tester.pumpAndSettle();
      final panelTop = tester.getTopLeft(find.byKey(const Key('player-panel'))).dy;
      final pageBottom = 852.0 - rState.pagePadding.bottom;
      expect(pageBottom, lessThanOrEqualTo(panelTop));

      // Combine with active download strip.
      p.downloads.demoShow(book, 0, failed: false);
      await tester.pump();
      expect(
        rState.pagePadding.bottom,
        greaterThanOrEqualTo(
          PlayerPanel.controlsHeight +
              PlayerPanel.topStripFallbackHeight * scale +
              PlayerPanel.downloadLineFallbackHeight * scale +
              20 +
              16,
        ),
      );
      await tester.pumpAndSettle();
      final panelTopBoth = tester.getTopLeft(find.byKey(const Key('player-panel'))).dy;
      final pageBottomBoth = 852.0 - rState.pagePadding.bottom;
      expect(pageBottomBoth, lessThanOrEqualTo(panelTopBoth));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('TocScreen passes non-null or null onListenNow into buildTocDownloadGuard', (tester) async {
    final p = await pumpPrototype(tester, locale: 'en');
    final book = _sampleBook();
    final ext = _FakeExtensions()
      ..tocGuardBuilder = (ctx, onListenNow) => Column(
            children: [
              const Text('Guard card', key: Key('toc-guard')),
              if (onListenNow != null)
                TextButton(
                  key: const Key('guard-listen-now'),
                  onPressed: onListenNow,
                  child: const Text('Listen now'),
                ),
            ],
          );
    final svc = _wrapServices(p, extensions: ext);

    // Without onListenNow: guard receives null.
    await _showApp(tester, TocScreen(services: svc, book: book, current: 0));
    expect(find.byKey(const Key('toc-guard')), findsOneWidget);
    expect(find.byKey(const Key('guard-listen-now')), findsNothing);
    expect(ext.seenGuardListenNow.last, isNull);

    // With onListenNow: guard callback invokes it and pops TocScreen.
    var listened = false;
    late BuildContext navCtx;
    await _showApp(
      tester,
      Scaffold(
        body: Builder(builder: (ctx) {
          navCtx = ctx;
          return const SizedBox.shrink();
        }),
      ),
    );
    unawaited(
      Navigator.of(navCtx).push(
        MaterialPageRoute<void>(
          builder: (_) => TocScreen(services: svc, book: book, current: 0, onListenNow: () => listened = true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('guard-listen-now')), findsOneWidget);
    await tester.tap(find.byKey(const Key('guard-listen-now')));
    await tester.pumpAndSettle();
    expect(listened, isTrue);
    expect(find.byType(TocScreen), findsNothing);
  });

  testWidgets('320x640 @ 1.3x zero-overflow for PlayerPanel, TocScreen (pl), SettingsScreen (de)', (tester) async {
    final p = await pumpPrototype(tester, size: phone320, textScale: 1.3, locale: 'pl');
    final book = _sampleBook();
    final profile = p.downloads.profileFor(book.id);
    // Mark chapter 1 voiced via a fake ChapterDownloads wrapper so voiced-mark renders in subtitle at 320 @ 1.3x.
    final voicedDownloads = _VoicedChapterDownloads(p.downloads, voicedChapters: {(book.id, 1)});
    final tocServices = AppServices(
      library: p.library,
      settings: p.settings,
      narration: p.narration,
      downloads: voicedDownloads,
      sampler: p.sampler,
      audio: p.audio,
      tariffs: p.services.tariffs,
      addBook: p.services.addBook,
      openUrl: p.services.openUrl,
      spentByMonth: p.services.spentByMonth,
      themePreviews: p.services.themePreviews,
    );

    await _showApp(
      tester,
      TocScreen(services: tocServices, book: book, current: 0),
      size: phone320,
      textScale: 1.3,
      locale: 'pl',
    );
    expect(find.byKey(const Key('voiced-mark')), findsOneWidget);
    final chapterTile = tester.widget<ListTile>(find.ancestor(
      of: find.byKey(const Key('voiced-mark')),
      matching: find.byType(ListTile),
    ));
    expect(chapterTile.subtitle, isNotNull);
    expect(chapterTile.trailing, isNull);
    expect(tester.takeException(), isNull);
    expect(profile.voiceId, isNotEmpty);

    // SettingsScreen (de) hides prefixIcon on narrow field and colors key-delete with scheme.error.
    await _showApp(
      tester,
      SettingsScreen(services: _wrapServices(p)),
      size: phone320,
      textScale: 1.3,
      locale: 'de',
    );
    final deleteBtn = tester.widget<IconButton>(find.byKey(const Key('key-delete')));
    final scheme = Theme.of(tester.element(find.byKey(const Key('key-delete')))).colorScheme;
    expect((deleteBtn.icon as Icon).color, scheme.error);
    expect(tester.takeException(), isNull);

    p.settings.apiKey = null;
    await _showApp(
      tester,
      SettingsScreen(services: _wrapServices(p), focusKey: true),
      size: phone320,
      textScale: 1.3,
      locale: 'de',
    );
    final keyField = tester.widget<TextField>(find.byKey(const Key('key-field')));
    expect(keyField.decoration?.prefixIcon, isNull);
    expect(tester.takeException(), isNull);

    // PlayerPanel compact transport row + divider.
    p.narration.demoShow('playing', book: book, fromBlock: 0);
    await _showApp(
      tester,
      Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: PlayerPanel(
            narration: p.narration,
            settings: p.settings,
            voiceName: 'Aoede',
            following: true,
            onBackToReading: () {},
            onClose: () {},
            onVoice: () {},
            onSpeed: () {},
            onSleep: () {},
            onTopUp: () {},
            onChooseModel: () {},
            onChangeKey: () {},
            onPlay: () {},
            onPrevious: () {},
            onNext: () {},
            onQuote: () {},
            bottomInset: 0,
          ),
        ),
      ),
      size: phone320,
      textScale: 1.3,
      locale: 'de',
    );
    expect(tester.getSize(find.byKey(const Key('play-pause'))), const Size(64, 64));
    expect(tester.takeException(), isNull);
  });
}

class _TestNotifier extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _CompleterRecapEngine implements RecapEngine {
  _CompleterRecapEngine(this.future);
  final Future<RecapResponse> future;
  @override
  Future<RecapResponse> summarize(RecapRequest request, {Duration? timeout}) => future;
}

class _VoicedChapterDownloads extends ChapterDownloads {
  _VoicedChapterDownloads(this.inner, {required this.voicedChapters});

  final ChapterDownloads inner;
  final Set<(String, int)> voicedChapters;

  @override
  ChapterDownloadTask? get task => inner.task;

  @override
  VoiceProfile profileFor(String bookId) => inner.profileFor(bookId);

  @override
  bool isVoiced(String bookId, int chapter, VoiceProfile profile) =>
      voicedChapters.contains((bookId, chapter)) || inner.isVoiced(bookId, chapter, profile);

  @override
  DownloadEstimate estimate(Book book, int chapter, VoiceProfile profile) => inner.estimate(book, chapter, profile);

  @override
  void start(Book book, int chapter, VoiceProfile profile) => inner.start(book, chapter, profile);

  @override
  void stop() => inner.stop();

  @override
  void forget({String? bookId}) => inner.forget(bookId: bookId);
}
