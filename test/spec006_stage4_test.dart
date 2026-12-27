import 'dart:async';
import 'dart:io';

import 'package:audiobook_reader/audio/audio_store.dart';
import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/fake_library.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/library/settings.dart';
import 'package:audiobook_reader/playback/chapter_download.dart';
import 'package:audiobook_reader/playback/fake_narration.dart';
import 'package:audiobook_reader/playback/file_chapter_download.dart';
import 'package:audiobook_reader/playback/narration.dart';
import 'package:audiobook_reader/playback/tariffs.dart';
import 'package:audiobook_reader/playback/voice_sample.dart';
import 'package:audiobook_reader/reader/page_style.dart';
import 'package:audiobook_reader/screens/l10n/app_localizations.dart';
import 'package:audiobook_reader/screens/player_panel.dart';
import 'package:audiobook_reader/screens/reader_sheets.dart';
import 'package:audiobook_reader/screens/services.dart';
import 'package:audiobook_reader/screens/toc_screen.dart';
import 'package:audiobook_reader/screens/voice_screen.dart';
import 'package:audiobook_reader/translation/coordinator.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/file_store.dart';
import 'package:audiobook_reader/translation/memory.dart';
import 'package:audiobook_reader/translation/recap.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:audiobook_reader/tts/voices.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/download_harness.dart';
import 'support/harness.dart';
import 'support/playback_harness.dart';

Book _multiChapterBook({int chapters = 9}) {
  final chs = <Chapter>[
    for (var c = 0; c < chapters; c++)
      Chapter(
        title: 'Chapter ${c + 1}',
        level: 1,
        firstBlock: c * 2,
        blockCount: 2,
      ),
  ];
  final blocks = <Block>[
    for (var c = 0; c < chapters; c++) ...[
      Block(index: c * 2, kind: BlockKind.paragraph, text: 'Event A$c happened in room $c.'),
      Block(index: c * 2 + 1, kind: BlockKind.paragraph, text: 'Event B$c closed chapter ${c + 1}.'),
    ],
  ];
  return Book(
    id: 'multi-ch',
    title: 'Multi Chapter Book',
    author: 'Author',
    language: 'en',
    chapters: chs,
    blocks: blocks,
    notes: const {'n1': Note(id: 'n1', blocks: [Block(index: 0, kind: BlockKind.paragraph, text: 'Original footnote text.')])},
  );
}

final _testDate = DateTime(2026, 11, 14);

AppServices _minimalServices({
  required FakeLibrary library,
  required AppSettings settings,
  TranslationCoordinator? translator,
  RecapCoordinator? recap,
  ChapterDownloads? downloads,
  VoiceSampler? sampler,
}) {
  final tariffs = Tariffs(today: () => _testDate);
  final audio = FakeAudioStore({});
  final dl = downloads ?? FakeChapterDownloads(settings: settings, tariffs: tariffs);
  final vs = sampler ?? FakeVoiceSampler();
  final narr = FakeNarrationController(
    library: library,
    audio: audio,
    downloads: dl,
    sampler: vs,
    settings: settings,
  );
  return AppServices(
    library: library,
    settings: settings,
    narration: narr,
    downloads: dl,
    sampler: vs,
    audio: audio,
    tariffs: tariffs,
    addBook: (_) async {},
    openUrl: (_, _) {},
    spentByMonth: () => const [],
    themePreviews: const {},
    translator: translator,
    recap: recap,
  );
}

void main() {
  group('Spec 006 Stage 4: 文A sheet, localized errors & VoiceScreen (R17, R18, SC-7)', () {
    for (final locale in ['ru', 'en', 'pl', 'de', 'uk']) {
      testWidgets('R17 / SC-7 ($locale): 文A sheet renders single-row SegmentedButton at 320dp x 1.5x', (tester) async {
        await pumpPrototype(tester, size: phone320, textScale: 1.5, locale: locale);
        expect(tester.takeException(), isNull);

        await openBook(tester, 'Капитанская дочка');
        await tester.tapAt(const Offset(160, 320));
        await tester.pump(const Duration(milliseconds: 400));
        await settle(tester, animations: false);

        await tester.tap(find.byKey(const Key('reader-translation-btn')));
        await tester.pump(const Duration(milliseconds: 400));
        await settle(tester, animations: false);

        expect(find.byKey(const Key('view-mode-segmented')), findsOneWidget);
        final c1 = tester.getCenter(find.byKey(const Key('view-mode-original')));
        final c2 = tester.getCenter(find.byKey(const Key('view-mode-translation')));
        final c3 = tester.getCenter(find.byKey(const Key('view-mode-bilingual')));
        expect((c1.dy - c2.dy).abs(), lessThan(1.0));
        expect((c2.dy - c3.dy).abs(), lessThan(1.0));
        expect(c1.dx, lessThan(c2.dx));
        expect(c2.dx, lessThan(c3.dx));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('R17: no-op NarrationSource tap does not pin override and contextual actions track readiness', (tester) async {
      final book = _multiChapterBook(chapters: 2);
      final library = FakeLibrary();
      final settings = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id)..translationLanguage = 'pl';
      final store = MemoryTranslationStore();
      final engine = FakeTranslationEngine(manual: true);
      final translator = TranslationCoordinator(engine: engine, store: store);
      addTearDown(translator.dispose);

      Future<void> openSheet(WidgetTester tester, {VoidCallback? onLangChanged}) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    key: const Key('open-tr-sheet'),
                    onPressed: () {
                      unawaited(
                        showTranslationSheet(
                          ctx,
                          book: book,
                          chapterIndex: 0,
                          library: library,
                          settings: settings,
                          resolveTargetLang: settings.effectiveTranslationLanguage,
                          translator: translator,
                          onNarrationSourceChanged: () {},
                          onTargetLanguageChanged: onLangChanged ?? () {},
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open-tr-sheet')));
        await tester.pump(const Duration(milliseconds: 400));
        await settle(tester, animations: false);
      }

      // 1. Untranslated chapter 0 in 'pl': only Translate chapter shown.
      await openSheet(tester);
      expect(find.byKey(const Key('translate-chapter-ahead')), findsOneWidget);
      expect(find.text('Translate chapter'), findsOneWidget);
      expect(find.byKey(const Key('retranslate-chapter')), findsNothing);

      // Switch ViewMode to Bilingual -> default NarrationSource becomes translation.
      await tester.tap(find.byKey(const Key('view-mode-bilingual')));
      await tester.pump();
      expect(library.bookNarrationSource(book.id), NarrationSource.translation);

      // Tap already-selected Translation narration pill -> must NOT pin an explicit override!
      await tester.tap(find.byKey(const Key('narration-source-translation')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('view-mode-original')));
      await tester.pump();
      expect(library.bookNarrationSource(book.id), NarrationSource.original);

      // 2. Partial chapter 0 in 'pl': shows BOTH Continue chapter & Re-translate chapter.
      await store.commitWindow(
        bookId: book.id,
        chapterIndex: 0,
        parserVersion: book.parserVersion,
        targetLang: 'pl',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {
          0: TranslatedBlock(index: 0, displayText: 'T0', speechText: 'T0'),
        },
        memory: TranslationMemory(),
      );
      Navigator.of(tester.element(find.byKey(const Key('translation-sheet')))).pop();
      await settle(tester, animations: false);
      await tester.tap(find.byKey(const Key('open-tr-sheet')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester, animations: false);
      expect(find.text('Continue chapter'), findsOneWidget);
      expect(find.byKey(const Key('retranslate-chapter')), findsOneWidget);

      // 3. Complete chapter 0 in 'pl': shows ONLY Re-translate chapter.
      await store.commitWindow(
        bookId: book.id,
        chapterIndex: 0,
        parserVersion: book.parserVersion,
        targetLang: 'pl',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {
          0: TranslatedBlock(index: 0, displayText: 'T0', speechText: 'T0'),
          1: TranslatedBlock(index: 1, displayText: 'T1', speechText: 'T1'),
        },
        memory: TranslationMemory(),
      );
      Navigator.of(tester.element(find.byKey(const Key('translation-sheet')))).pop();
      await settle(tester, animations: false);
      await tester.tap(find.byKey(const Key('open-tr-sheet')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester, animations: false);
      expect(find.byKey(const Key('translate-chapter-ahead')), findsNothing);
      expect(find.byKey(const Key('retranslate-chapter')), findsOneWidget);

      // 4. D7 in-place global language picker: open directly from 文A sheet, pick 'de', verify live refresh!
      await tester.tap(find.byKey(const Key('translation-target-language')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester, animations: false);
      expect(find.text('Applies to all books'), findsAtLeastNWidgets(1));

      await tester.tap(find.byKey(const Key('translation-language-de')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester, animations: false);

      expect(settings.translationLanguage, 'de');
      expect(find.byKey(const Key('translation-sheet')), findsOneWidget);
      final targetTile = find.byKey(const Key('translation-target-language'));
      expect(find.descendant(of: targetTile, matching: find.text('Translation language')), findsOneWidget);
      expect(find.descendant(of: targetTile, matching: find.text('Deutsch')), findsOneWidget);
      expect(find.text('Translate chapter'), findsOneWidget);
      expect(find.byKey(const Key('retranslate-chapter')), findsNothing);
    });

    testWidgets('R17 / D6: typed localized translation errors across 文A, PlayerPanel, NoteSheet, and TocScreen', (tester) async {
      final book = _multiChapterBook(chapters: 1);
      final library = FakeLibrary();
      final settings = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id)..translationLanguage = 'pl';
      final store = MemoryTranslationStore();
      final engine = FakeTranslationEngine()
        ..enqueueError(const TranslationError('Block 333: numeric mismatch', reason: TranslationErrorReason.validationExhausted));
      final translator = TranslationCoordinator(
        engine: engine,
        store: store,
        wait: (_) async {},
      );
      addTearDown(translator.dispose);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton(
                      key: const Key('btn-tr'),
                      onPressed: () {
                        unawaited(
                          showTranslationSheet(
                            ctx,
                            book: book,
                            chapterIndex: 0,
                            library: library,
                            settings: settings,
                            resolveTargetLang: settings.effectiveTranslationLanguage,
                            translator: translator,
                            onNarrationSourceChanged: () {},
                            onTargetLanguageChanged: () {},
                          ),
                        );
                      },
                      child: const Text('Tr'),
                    ),
                    FilledButton(
                      key: const Key('btn-note'),
                      onPressed: () {
                        unawaited(
                          showNoteSheet(
                            ctx,
                            book: book,
                            noteId: 'n1',
                            style: PageStyle(fontSize: 16, lineHeight: 24, textScaler: TextScaler.noScaling),
                            translator: translator,
                            targetLang: 'pl',
                          ),
                        );
                      },
                      child: const Text('Note'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      // Trigger validationExhausted in 文A: raw 'Block 333: numeric mismatch' MUST NOT appear!
      await tester.tap(find.byKey(const Key('btn-tr')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester, animations: false);
      await tester.tap(find.byKey(const Key('translate-chapter-ahead')));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('translation-sheet-error')), findsOneWidget);
      expect(find.text('Couldn’t verify the translation of this passage. Try again.'), findsOneWidget);
      expect(find.textContaining('numeric mismatch'), findsNothing);
      expect(find.byKey(const Key('retranslate-chapter')), findsOneWidget);

      Navigator.of(tester.element(find.byKey(const Key('translation-sheet')))).pop();
      await settle(tester, animations: false);

      // Note sheet surfaces typed error cleanly while falling back to original note text; cancelled stays silent.
      engine.enqueueError(const TranslationError('Host unreachable', reason: TranslationErrorReason.network));
      await tester.tap(find.byKey(const Key('btn-note')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester, animations: false);
      expect(find.byKey(const Key('note-translation-error')), findsOneWidget);
      expect(find.text('Connection error. Check the network and try again.'), findsOneWidget);
      expect(find.text('Original footnote text.'), findsOneWidget);

      Navigator.of(tester.element(find.byKey(const Key('note-sheet')))).pop();
      await settle(tester, animations: false);

      engine.enqueueError(const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled));
      await tester.tap(find.byKey(const Key('btn-note')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester, animations: false);
      expect(find.byKey(const Key('note-translation-error')), findsNothing);
      Navigator.of(tester.element(find.byKey(const Key('note-sheet')))).pop();
      await settle(tester, animations: false);

      // PlayerPanel renders Translation error cleanly instead of "Google refused to narrate".
      final narr = _StubErrorNarrationController(
        const NarrationError(
          NarrationErrorKind.other,
          'Block 333: numeric mismatch',
          translationReason: TranslationErrorReason.validationExhausted,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PlayerPanel(
              narration: narr,
              settings: settings,
              voiceName: defaultVoiceName,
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
              bottomInset: 0,
            ),
          ),
        ),
      );
      expect(find.text('Translation failed'), findsOneWidget);
      expect(find.text('Couldn’t verify the translation of this passage. Try again.'), findsOneWidget);
      expect(find.text('Google refused to narrate'), findsNothing);
      expect(find.textContaining('numeric mismatch'), findsNothing);
    });

    test('R17: FileChapterDownloads records translationErrorReason for TocScreen on translation failure', () async {
      final source = _multiChapterBook(chapters: 1);
      final h = await PlaybackHarness.create(source);
      addTearDown(h.audio.clearAll);
      final book = h.book;
      h.library.setBookViewMode(book.id, ViewMode.translation);
      h.settings.translationLanguage = 'pl';

      final store = FileTranslationStore(h.root);
      final trEngine = FakeTranslationEngine()
        ..enqueueError(const TranslationError('Safety block raw', reason: TranslationErrorReason.safety));
      final translator = TranslationCoordinator(engine: trEngine, store: store, wait: (_) async {});
      addTearDown(translator.dispose);

      final dl = FileChapterDownloads(
        queue: h.queue,
        tariffs: Tariffs(today: () => _testDate),
        bookFor: (_) => book,
        screenAwake: FakeScreenAwake(),
        translator: translator,
        translationLanguage: () => 'pl',
      );
      addTearDown(dl.dispose);

      dl.start(book, 0, dl.profileFor(book.id));
      await until(() => dl.task?.status == DownloadStatus.failed);
      expect(dl.task?.translationErrorReason, TranslationErrorReason.safety);
    });

    testWidgets('R17 / TocScreen displays localized translationErrorReason on failed chapter download', (tester) async {
      final book = _multiChapterBook(chapters: 1);
      final library = FakeLibrary();
      final settings = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id);
      final dl = FakeChapterDownloads(settings: settings, tariffs: Tariffs(today: () => _testDate))
        ..demoShow(book, 0, failed: true);
      addTearDown(dl.dispose);
      dl.task!
        ..googleMessage = 'Blocked raw'
        ..translationErrorReason = TranslationErrorReason.safety;
      final services = _minimalServices(library: library, settings: settings, downloads: dl);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: TocScreen(services: services, book: book, current: 0),
        ),
      );
      await tester.pump();
      expect(find.text('Google blocked translation: “Blocked raw”'), findsOneWidget);
    });

    testWidgets('R18: VoiceScreen probes active effective narration language (translation vs original vs interface)', (tester) async {
      final book = Book(
        id: 'ru-book',
        title: 'Russian Book',
        author: 'Author',
        language: 'ru',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Текст.')],
        notes: const {},
      );
      final library = FakeLibrary();
      final settings = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id)..translationLanguage = 'pl';
      final recordedLangs = <String>[];
      final sampler = _RecordingVoiceSampler(recordedLangs);
      final services = _minimalServices(library: library, settings: settings, sampler: sampler);

      // 1. Bilingual mode defaults NarrationSource to translation ('pl').
      library.setBookViewMode(book.id, ViewMode.bilingual);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: VoiceScreen(services: services, book: book),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(Key('probe-$defaultVoiceName')));
      await tester.pump();
      expect(recordedLangs.last, 'pl');
      sampler.stop();
      await tester.pump();

      // 2. Explicit NarrationSource.original switches probe back to book.language ('ru').
      library.setBookNarrationSource(book.id, NarrationSource.original);
      await tester.pump();
      await tester.tap(find.byKey(Key('probe-$defaultVoiceName')));
      await tester.pump();
      expect(recordedLangs.last, 'ru');
      sampler.stop();
      await tester.pump();

      // 3. No book (Settings global voice): probes interface language ('en').
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: VoiceScreen(services: services, book: null),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(Key('probe-$defaultVoiceName')));
      await tester.pump();
      expect(recordedLangs.last, 'en');
      sampler.stop();
      await tester.pumpWidget(const SizedBox());
      sampler.dispose();
    });
  });

  group('Spec 006 Stage 4: Spoiler-safe & persistent AI Recap (R19, SC-6)', () {
    test('SC-6: cold-start range caching reuses batches cleanly on reopen, rejects on rewind, and honors generation', () async {
      final book = _multiChapterBook(chapters: 9);
      final root = Directory.systemTemp.createTempSync('spec006-recap-stage4-');
      addTearDown(() => root.deleteSync(recursive: true));
      final store = MemoryRecapStore();
      final engine = FakeRecapEngine();
      final coord = RecapCoordinator(engine: engine, store: store, batchCharTarget: 100);

      // Cold start from block 16 (chapter 8; completed chapters 0..7 -> 8 chapters > 6, coalesced into batches).
      final first = await coord.recapUpTo(
        book,
        currentBlock: 16,
        currentOffset: 0,
        targetLang: 'pl',
        preferTranslation: false,
      );
      final coldCallCount = engine.calls.length;
      expect(coldCallCount, greaterThanOrEqualTo(2));
      expect(first.sections, isNotEmpty);

      // Reopen at exact same place: 0 duplicate LLM calls for completed chapters!
      engine.calls.clear();
      final reopen = await coord.recapUpTo(
        book,
        currentBlock: 16,
        currentOffset: 0,
        targetLang: 'pl',
        preferTranslation: false,
      );
      expect(engine.calls, isEmpty);
      expect(reopen.sections.length, first.sections.length);

      // Rewind inside a multi-chapter batch (say chapter 1 at block 3): must NOT reuse batch ending after block 3!
      engine.calls.clear();
      final rewound = await coord.recapUpTo(
        book,
        currentBlock: 3,
        currentOffset: 10,
        targetLang: 'pl',
        preferTranslation: false,
      );
      expect(engine.calls, isNotEmpty);
      expect(rewound.sections.every((s) => s.chapterIndex <= 1), isTrue);
      for (final call in engine.calls) {
        expect(call.request.text, isNot(contains('Event A2')));
      }

      // Generation bump on chapter 0 invalidates batch covering chapter 0.
      engine.calls.clear();
      await coord.recapUpTo(
        book,
        currentBlock: 16,
        currentOffset: 0,
        targetLang: 'pl',
        preferTranslation: false,
        chapterGeneration: (c) => c == 0 ? 1 : 0,
      );
      expect(engine.calls, isNotEmpty);
    });

    test('R19: partial block Original slice hides unread tail and excludes same-block + later-block memory enrichments', () async {
      final book = Book(
        id: 'partial-recap',
        title: 'Title',
        author: 'Author',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 2)],
        blocks: const [
          Block(index: 0, kind: BlockKind.paragraph, text: 'Known intro before partial block.'),
          Block(index: 1, kind: BlockKind.paragraph, text: 'Visible half. SECRET_UNREAD_TAIL'),
        ],
        notes: const {},
      );
      final trStore = MemoryTranslationStore();
      await trStore.commitWindow(
        bookId: book.id,
        chapterIndex: 0,
        parserVersion: book.parserVersion,
        targetLang: 'pl',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {
          0: TranslatedBlock(index: 0, displayText: 'Znany wstęp.', speechText: 'Znany wstęp.'),
          1: TranslatedBlock(index: 1, displayText: 'Widoczna część. TAJEMNICA', speechText: 'Widoczna część. TAJEMNICA'),
        },
        memory: TranslationMemory(
          entities: const [
            EntityEntry(
              source: 'Alice',
              target: 'Alicja',
              aliases: ['Ali', 'FUTURE_ALIAS'],
              aliasBlocks: {'Ali': 0, 'FUTURE_ALIAS': 1},
              firstSeenBlock: 0,
            ),
            EntityEntry(source: 'PartialVillain', target: 'Złoczyńca', firstSeenBlock: 1),
          ],
          terms: const [
            TermEntry(
              source: 'Key',
              target: 'Klucz',
              contrastWith: ['OLD_CONTRAST', 'FUTURE_CONTRAST'],
              contrastBlocks: {'OLD_CONTRAST': 0, 'FUTURE_CONTRAST': 1},
              firstSeenBlock: 0,
            ),
          ],
        ),
      );
      final engine = FakeRecapEngine();
      final coord = RecapCoordinator(engine: engine, store: MemoryRecapStore());

      // Mid-block Original boundary at 'Visible half.'.length (13) inside block 1:
      final origRes = await coord.recapUpTo(
        book,
        currentBlock: 1,
        currentOffset: 13,
        boundaryInOriginal: true,
        targetLang: 'pl',
        preferTranslation: true,
        translationStore: trStore,
      );
      expect(engine.calls, hasLength(1));
      final req = engine.calls.single.request;
      expect(req.text, contains('Visible half.'));
      expect(req.text, isNot(contains('SECRET_UNREAD_TAIL')));
      expect(req.memorySubset.entities.map((e) => e.source), ['Alice']);
      expect(req.memorySubset.entities.single.aliases, ['Ali']);
      expect(req.memorySubset.terms.single.contrastWith, ['OLD_CONTRAST']);
      expect(origRes.knownCharacters.map((e) => e.source), ['Alice']);

      // Mid-block Translated boundary (`boundaryInOriginal: false`, offset < trLen): conservatively excludes block 1!
      engine.calls.clear();
      await coord.recapUpTo(
        book,
        currentBlock: 1,
        currentOffset: 10,
        boundaryInOriginal: false,
        targetLang: 'pl',
        preferTranslation: true,
        translationStore: trStore,
      );
      expect(engine.calls, hasLength(1));
      expect(engine.calls.single.request.text, contains('Znany wstęp.'));
      expect(engine.calls.single.request.text, isNot(contains('Widoczna część')));
      expect(engine.calls.single.request.text, isNot(contains('TAJEMNICA')));
    });

    testWidgets('R19 / showRecapSheet displays recapTruncatedNotice when truncatedOldChapters is true', (tester) async {
      final book = _multiChapterBook(chapters: 10);
      final recap = RecapCoordinator(
        engine: FakeRecapEngine(),
        store: MemoryRecapStore(),
        maxColdStartBatches: 2,
        batchCharTarget: 10,
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: FilledButton(
                  key: const Key('open-recap'),
                  onPressed: () {
                    unawaited(
                      showRecapSheet(
                        ctx,
                        book: book,
                        currentBlock: 18,
                        currentOffset: 0,
                        targetLang: 'pl',
                        preferTranslation: false,
                        recap: recap,
                      ),
                    );
                  },
                  child: const Text('Recap'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open-recap')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester, animations: false);
      expect(find.byKey(const Key('recap-truncated-notice')), findsOneWidget);
      expect(find.text('Showing the most recent chapters to keep the recap quick.'), findsOneWidget);
    });

    test('Gate 2 [P2]: Recap filters late genderNote, per-batch memory, and drops stale mid-flight generations', () async {
      final book = _multiChapterBook(chapters: 8);
      final trStore = MemoryTranslationStore();
      // Alice seen at block 0, genderNote discovered later at block 10 (Ch 5), Bob seen at block 12 (Ch 6).
      await trStore.commitWindow(
        bookId: book.id,
        chapterIndex: 0,
        parserVersion: book.parserVersion,
        targetLang: 'pl',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {0: TranslatedBlock(index: 0, displayText: 'T0', speechText: 'T0')},
        memory: TranslationMemory(
          entities: const [
            EntityEntry(
              source: 'Alice',
              target: 'Alicja',
              genderNote: 'SECRET_GENDER_REVEAL',
              genderBlock: 10,
              firstSeenBlock: 0,
            ),
            EntityEntry(source: 'FutureBob', target: 'Bob', firstSeenBlock: 12),
          ],
        ),
      );
      final store = MemoryRecapStore();
      final engine = FakeRecapEngine();
      final coord = RecapCoordinator(engine: engine, store: store, batchCharTarget: 10);

      // Rewound before block 10: Alice is known, SECRET_GENDER_REVEAL is filtered out!
      final rewound = await coord.recapUpTo(
        book,
        currentBlock: 4,
        currentOffset: 0,
        targetLang: 'pl',
        preferTranslation: true,
        translationStore: trStore,
      );
      expect(rewound.knownCharacters.single.genderNote, isEmpty);

      // Cold start at block 14 (Ch 7): earliest batch (Ch 0) must NOT receive FutureBob (block 12) in prompt subset!
      engine.calls.clear();
      await coord.recapUpTo(
        book,
        currentBlock: 14,
        currentOffset: 0,
        targetLang: 'pl',
        preferTranslation: true,
        translationStore: trStore,
      );
      expect(
        engine.calls.first.request.memorySubset.entities.any((e) => e.source == 'FutureBob'),
        isFalse,
      );

      // Generation change during engine.summarize must skip caching stale summary under new generation.
      var chGen = 0;
      final raceEngine = FakeRecapEngine(
        onSummarize: (req) {
          chGen = 1;
          return const RecapResponse(summary: 'Stale pre-retranslate summary');
        },
      );
      final raceStore = MemoryRecapStore();
      final raceCoord = RecapCoordinator(engine: raceEngine, store: raceStore);
      await raceCoord.recapUpTo(
        _multiChapterBook(chapters: 2),
        currentBlock: 2,
        currentOffset: 0,
        targetLang: 'pl',
        preferTranslation: false,
        chapterGeneration: (_) => chGen,
      );
      final persisted = await raceStore.loadRecap('multi-ch', targetLang: 'pl', parserVersion: 1);
      expect(persisted, isNull);
    });
  });
}

class _RecordingVoiceSampler extends FakeVoiceSampler {
  _RecordingVoiceSampler(this.recordedLanguages);

  final List<String> recordedLanguages;

  @override
  void play(VoiceProfile profile, {required String bookLanguage}) {
    recordedLanguages.add(bookLanguage);
    super.play(profile, bookLanguage: bookLanguage);
  }
}

class _StubErrorNarrationController extends NarrationController {
  _StubErrorNarrationController(this._err);

  final NarrationError _err;

  @override
  NarrationState get state => NarrationState.stopped;
  @override
  StopReason? get stopReason => StopReason.error;
  @override
  NarrationError? get error => _err;
  @override
  String? get bookId => 'b1';
  @override
  int? get block => 0;
  @override
  double get blockProgress => 0;
  @override
  ReadingPosition? get sounding => const ReadingPosition(0, 0);
  @override
  ReadingPosition? get unitStart => const ReadingPosition(0, 0);
  @override
  double get speed => 1;
  @override
  SleepTimer? get sleepTimer => null;
  @override
  DateTime now() => _testDate;
  @override
  int get commandRevision => 0;
  @override
  void listen(Book book, PageRange page) {}
  @override
  void resume() {}
  @override
  void pause() {}
  @override
  void readFrom(Book book, int block) {}
  @override
  void moveIfListening(Book book, int block) {}
  @override
  void next() {}
  @override
  void previous() {}
  @override
  void close({ReadingPosition? screenPosition}) {}
  @override
  void setSpeed(double speed) {}
  @override
  void setSleepTimer(SleepTimer? timer) {}
  @override
  void restartSession() {}
  @override
  void clearAllNarration() {}
  @override
  void deleteBookNarration(String bookId) {}
  @override
  void deleteBook(String bookId) {}
}
