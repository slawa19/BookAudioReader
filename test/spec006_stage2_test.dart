import 'dart:async';
import 'dart:io';

import 'package:audiobook_reader/audio/file_audio_store.dart';
import 'package:audiobook_reader/audio/wav_audio_encoder.dart';
import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/fake_library.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/playback/chapter_download.dart';
import 'package:audiobook_reader/playback/controller.dart';
import 'package:audiobook_reader/playback/fake_player.dart';
import 'package:audiobook_reader/playback/file_chapter_download.dart';
import 'package:audiobook_reader/playback/file_quote_audio.dart';
import 'package:audiobook_reader/playback/file_voice_sample.dart';
import 'package:audiobook_reader/playback/narration.dart';
import 'package:audiobook_reader/playback/tariffs.dart';
import 'package:audiobook_reader/screens/l10n/app_localizations.dart';
import 'package:audiobook_reader/screens/reader_screen.dart';
import 'package:audiobook_reader/screens/services.dart';
import 'package:audiobook_reader/translation/coordinator.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/file_store.dart';
import 'package:audiobook_reader/translation/memory.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:audiobook_reader/tts/engine.dart';
import 'package:audiobook_reader/tts/fake_engine.dart';
import 'package:audiobook_reader/tts/fingerprint.dart';
import 'package:audiobook_reader/tts/segments.dart';
import 'package:audiobook_reader/tts/voices.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/download_harness.dart';
import 'support/harness.dart';
import 'support/playback_harness.dart';

class _ThrowOnLoadStore extends FileTranslationStore {
  _ThrowOnLoadStore(super.root);

  @override
  Future<ChapterTranslation?> loadChapter(
    String bookId,
    int chapterIndex, {
    required String targetLang,
    required int parserVersion,
  }) async {
    throw const FileSystemException('Disk read failed');
  }
}

void main() {
  group('Spec 006 Stage 2', () {
    test('R7: canonical chapter-origin segmentation holds back open short-block group and preserves offset', () async {
      // Chapter 0 has:
      // - block 0: long enough (>= 200 chars) to flush cleanly into segment 0
      // - block 1: short (< 200 chars), sits at end of cached blocks 0..1 while block 2 is missing!
      // - block 2: short (< 200 chars), in window 1
      final sourceBook = Book(
        id: 'canon-book',
        title: 'Canon',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 3)],
        blocks: [
          Block(index: 0, kind: BlockKind.paragraph, text: 'First original sentence is a bit longer. ${'Word ' * 50}'),
          const Block(index: 1, kind: BlockKind.paragraph, text: 'Short one.'),
          const Block(index: 2, kind: BlockKind.paragraph, text: 'Short two.'),
        ],
        notes: const {},
      );
      final h = await PlaybackHarness.create(sourceBook);
      final book = h.book;
      addTearDown(() {
        h.audio.clearAll();
      });
      h.settings.language = 'en';
      h.settings.translationLanguage = 'ru';
      h.library.setBookViewMode(book.id, ViewMode.translation);

      final store = FileTranslationStore(h.root);
      // Pre-populate ONLY blocks 0 and 1 in cache; block 2 is still uncached!
      await store.commitWindow(
        bookId: book.id,
        chapterIndex: 0,
        parserVersion: book.parserVersion,
        targetLang: 'ru',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: {
          0: TranslatedBlock(index: 0, displayText: 'Длинный первый абзац. ${'Слово ' * 40}', speechText: 'Длинный первый абзац. ${'Слово ' * 40}'),
          1: const TranslatedBlock(index: 1, displayText: 'Короткий один.', speechText: 'Короткий один.'),
        },
        memory: TranslationMemory(),
      );

      final trEngine = FakeTranslationEngine(
        manual: true,
        onTranslate: (req) => TranslationResponse(
          blocks: {for (final b in req.blocks) b.id: 'Короткий два.'},
        ),
      );
      final translator = TranslationCoordinator(engine: trEngine, store: store);
      final c = FileNarrationController(
        library: h.library,
        settings: h.settings,
        queue: h.queue,
        player: h.player,
        sampler: FileVoiceSampler(queue: h.queue, player: FakePlayer(clock: h.clock)),
        clock: h.clock,
        translator: translator,
        translationLanguage: () => 'ru',
      );
      addTearDown(() {
        c.dispose();
        translator.dispose();
      });

      // Start playback at block 0: must immediately emit segment 0 WITHOUT flushing open block 1 yet!
      c.readFrom(book, 0);
      await until(() => h.engine.calls.isNotEmpty, 'first canonical segment plays immediately');
      expect(h.engine.calls.first.text, startsWith('Длинный первый абзац.'));
      expect(h.engine.calls.first.text, isNot(contains('Короткий один.')));

      // Release block 0 TTS so controller advances and asks for block 1 -> fetches block 2 and merges 1 + 2!
      await h.release(0);
      await until(() => trEngine.calls.isNotEmpty, 'controller fetches block 2 before emitting open block 1');
      trEngine.calls.first.release();
      await until(
        () => h.engine.calls.any((call) => call.text.contains('Короткий один.')),
        'merged canonical segment synthesized',
      );
      final mergedCall = h.engine.calls.firstWhere((call) => call.text.contains('Короткий один.'));

      // Canonical full chapter segment matches FileChapterDownloads!
      final fullCached = (await store.loadChapter(book.id, 0, targetLang: 'ru', parserVersion: book.parserVersion))!;
      final canonical = chapterSegments([
        for (var i = 0; i < 3; i++) Block(index: i, kind: BlockKind.paragraph, text: fullCached.blocks[i]!.speechText),
      ]);
      expect(canonical.length, 2);
      expect(mergedCall.text, canonical[1].text);
      expect(fingerprint(mergedCall.text, c.profileFor(book), h.audio.formatId),
          fingerprint(canonical[1].text, c.profileFor(book), h.audio.formatId));

      // Verify mid-block offset preservation on _begin: starting at second sentence skips first sentence.
      c.pause();
      for (final call in h.engine.calls.toList()) {
        call.release();
      }
      await until(() => h.queue.inFlight == 0, 'queue drains before second begin');
      await store.commitWindow(
        bookId: book.id,
        chapterIndex: 0,
        parserVersion: book.parserVersion,
        targetLang: 'ru',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {
          0: TranslatedBlock(
            index: 0,
            displayText: 'First translated sentence. Second translated sentence.',
            speechText: 'First translated sentence. Second translated sentence.',
          ),
        },
        memory: TranslationMemory(),
      );
      final callsBeforeOffset = h.engine.calls.length;
      const offsetInSecondSentence = 45;
      c.listen(
        book,
        const PageRange(
          ReadingPosition(0, offsetInSecondSentence),
          ReadingPosition(0, offsetInSecondSentence),
          offsetInTranslation: true,
        ),
      );
      await until(() => h.engine.calls.length > callsBeforeOffset, 'mid-block offset starts from second sentence');
      expect(h.engine.calls[callsBeforeOffset].text, startsWith('Second translated sentence.'));
      c.close();
    });

    test('R8: restartSession jumps from _position.block and _refreshingSession survives rapid session switch', () async {
      final sourceBook = playbackBook([
        [
          'Block zero sentence.',
          'Block one sentence.',
        ],
      ], kind: BlockKind.paragraph);
      final h = await PlaybackHarness.create(sourceBook);
      final book = h.book;
      h.settings.language = 'en';
      h.settings.translationLanguage = 'ru';
      h.library.setBookViewMode(book.id, ViewMode.original);

      final trEngine = FakeTranslationEngine(
        manual: true,
        onTranslate: (req) => TranslationResponse(
          blocks: {for (final b in req.blocks) b.id: 'Перевод ${b.id}.'},
        ),
      );
      final translator = TranslationCoordinator(engine: trEngine, store: FileTranslationStore(h.root));
      final c = FileNarrationController(
        library: h.library,
        settings: h.settings,
        queue: h.queue,
        player: h.player,
        sampler: FileVoiceSampler(queue: h.queue, player: FakePlayer(clock: h.clock)),
        clock: h.clock,
        translator: translator,
        translationLanguage: () => h.settings.effectiveTranslationLanguage('en'),
      );
      addTearDown(() {
        c.dispose();
        translator.dispose();
      });

      // Start in Original mode at block 0; two short blocks merge into one segment [0, 1].
      c.readFrom(book, 0);
      await h.calls(1);
      await h.release(0);
      await until(() => c.state == NarrationState.playing);
      // Advance clock (harness uses 0.1s per char) so _position reaches block 1 while _start is still block 0!
      h.clock.advance(Duration(milliseconds: ('Block zero sentence.\nBlock one'.length * 100)));
      await until(() => c.block == 1, 'position advances into block 1');

      // Switch to Translation + restartSession -> must jump from _position.block (1), NOT _start.block (0)!
      h.library.setBookViewMode(book.id, ViewMode.translation);
      c.restartSession();
      expect(c.block, 1);
      await until(() => trEngine.calls.isNotEmpty, 'translation requested for block 1');
      // Immediately switch target language again while translation is in flight -> _refreshingSession must restart cleanly!
      h.settings.translationLanguage = 'de';
      c.restartSession();
      trEngine.calls.first.release();
      await until(() => trEngine.calls.length >= 2, 'second session starts cleanly');
      trEngine.calls[1].release();
      await until(() => h.engine.calls.any((call) => call.text.contains('Перевод 1.')), 'synthesizes restarted session');
      c.close();
    });

    test('R9: retranslateChapter purges chapter provenance, emits invalidated, and unblocks interactive reads between windows', () async {
      final book = Book(
        id: 'retrans-book',
        title: 'Book',
        author: 'A',
        language: 'en',
        chapters: const [
          Chapter(title: 'Ch 0', level: 1, firstBlock: 0, blockCount: 1),
          Chapter(title: 'Ch 1', level: 1, firstBlock: 1, blockCount: 2),
        ],
        blocks: [
          const Block(index: 0, kind: BlockKind.paragraph, text: 'Hero Alpha entered.'),
          Block(index: 1, kind: BlockKind.paragraph, text: 'Beta sailed away. ${'Wave ' * 600}'),
          Block(index: 2, kind: BlockKind.paragraph, text: 'Gamma returned later. ${'Wind ' * 600}'),
        ],
        notes: const {},
      );
      final root = Directory.systemTemp.createTempSync('spec006-r9-');
      addTearDown(() => root.deleteSync(recursive: true));
      final store = FileTranslationStore(root);

      var ch1Pass = 0;
      final engine = FakeTranslationEngine(
        manual: true,
        onTranslate: (req) {
          final id = req.blocks.first.id;
          if (id == 1) ch1Pass++;
          return TranslationResponse(
            blocks: {for (final b in req.blocks) b.id: 'TR($id): ${b.text}'},
            memoryDelta: id == 0
                ? const TranslationMemoryDelta(
                    entities: [
                      EntityEntry(
                        source: 'Alpha',
                        target: 'Альфа',
                        aliases: ['А'],
                        aliasBlocks: {'А': 0},
                        firstSeenBlock: 0,
                      ),
                    ],
                  )
                : ch1Pass > 1
                ? const TranslationMemoryDelta()
                : TranslationMemoryDelta(
                    entities: [
                      EntityEntry(
                        source: 'Alpha',
                        target: 'Альфа',
                        aliases: ['ВторойПсевдоним'],
                        aliasBlocks: {'ВторойПсевдоним': id},
                        firstSeenBlock: 0,
                      ),
                      EntityEntry(
                        source: 'Beta',
                        target: 'Бета',
                        firstSeenBlock: id,
                      ),
                    ],
                    terms: [
                      TermEntry(
                        source: 'Wave',
                        target: 'Волна',
                        contrastWith: ['Wind'],
                        contrastBlocks: {'Wind': id},
                        firstSeenBlock: id,
                      ),
                    ],
                  ),
          );
        },
      );
      final tr = TranslationCoordinator(engine: engine, store: store);
      addTearDown(tr.dispose);

      final events = <ChapterUpdateEvent>[];
      final sub = tr.onChapterUpdated.listen(events.add);
      addTearDown(sub.cancel);

      // Translate chapter 0, then translate chapter 1.
      final f0 = tr.ensureBlockTranslated(book, 0, targetLang: 'ru', prefetchNextWindow: false);
      await until(() => engine.calls.isNotEmpty);
      engine.calls.last.release();
      await f0;

      final f1 = tr.translateChapterAhead(book, 1, targetLang: 'ru');
      await until(() => engine.calls.length >= 2);
      engine.calls[1].release();
      await until(() => engine.calls.length >= 3);
      engine.calls[2].release();
      await f1;

      var mem = await store.loadMemory(book.id, targetLang: 'ru', parserVersion: book.parserVersion);
      expect(mem.entities.any((e) => e.source == 'Beta'), isTrue);
      expect(mem.entities.firstWhere((e) => e.source == 'Alpha').aliases, containsAll(['А', 'ВторойПсевдоним']));
      expect(mem.terms.firstWhere((t) => t.source == 'Wave').contrastWith, contains('Wind'));

      // Now call retranslateChapter(1): must emit invalidated: true before calling window 0!
      final genBefore = tr.chapterGenerationOf(book.id, 'ru', 1);
      final retransFuture = tr.retranslateChapter(book, 1, targetLang: 'ru');
      await until(() => events.any((e) => e.chapterIndex == 1 && e.invalidated), 'emits invalidated event');
      expect(tr.chapterGenerationOf(book.id, 'ru', 1), greaterThan(genBefore));
      // Before replacement commits, existing glossary canon is STILL preserved on disk (so cancel/failure never loses it).
      mem = await store.loadMemory(book.id, targetLang: 'ru', parserVersion: book.parserVersion);
      expect(mem.entities.any((e) => e.source == 'Beta'), isTrue);
      expect(mem.entities.firstWhere((e) => e.source == 'Alpha').aliases, containsAll(['А', 'ВторойПсевдоним']));
      expect(mem.terms.firstWhere((t) => t.source == 'Wave').contrastWith, contains('Wind'));

      // While window 0 of chapter 1 is running, enqueue an interactive read on ch 0:
      // once window 0 completes and releases _serialize, ch 0 read completes BEFORE window 1,
      // and stale chapter-1 canon is purged atomically on replacement commit!
      await until(() => engine.calls.length >= 4);
      final ch0Interactive = tr.ensureBlockTranslated(book, 0, targetLang: 'ru', prefetchNextWindow: false, interactive: true);
      engine.calls[3].release();
      await ch0Interactive;
      mem = await store.loadMemory(book.id, targetLang: 'ru', parserVersion: book.parserVersion);
      expect(mem.entities.any((e) => e.source == 'Beta'), isFalse);
      expect(mem.entities.firstWhere((e) => e.source == 'Alpha').aliases, ['А']);
      expect(mem.terms.any((t) => t.source == 'Wave'), isFalse);
      await until(() => engine.calls.length >= 5);
      engine.calls[4].release();
      await retransFuture;
      expect(events.where((e) => e.chapterIndex == 1 && e.invalidated), hasLength(1));
    });

    test('R11: FileChapterDownloads catches non-TranslationError, updates totalSeconds, and suspends/resumes cleanly', () async {
      final h = await PlaybackHarness.create(
        playbackBook([
          ['Short one.', 'Short two.', 'Short three.'],
        ]),
      );
      h.settings.language = 'en';
      h.settings.translationLanguage = 'ru';
      h.library.setBookViewMode(h.book.id, ViewMode.translation);

      // 1. Failing store throws FileSystemException inside _prepareAndRefresh -> caught cleanly, lock released.
      final awakeFail = FakeScreenAwake();
      final badTr = TranslationCoordinator(engine: FakeTranslationEngine(), store: _ThrowOnLoadStore(h.root));
      final dlFail = FileChapterDownloads(
        queue: h.queue,
        tariffs: Tariffs(today: h.clock.now),
        bookFor: (_) => h.book,
        screenAwake: awakeFail,
        translator: badTr,
        translationLanguage: () => 'ru',
      );
      addTearDown(() {
        dlFail.dispose();
        badTr.dispose();
      });

      dlFail.start(h.book, 0, h.profile);
      await until(() => dlFail.task?.status == DownloadStatus.failed, 'non-TranslationError marks download failed');
      expect(awakeFail.enabled, isFalse);

      // 2. Suspend on setForeground(false) & resume on setForeground(true) + totalSeconds updated from translation.
      final sourceBook2 = Book(
        id: 'dl-fg',
        title: 'DL',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 0', level: 1, firstBlock: 0, blockCount: 2)],
        blocks: [
          Block(index: 0, kind: BlockKind.paragraph, text: 'Window zero. ${'W ' * 1500}'),
          Block(index: 1, kind: BlockKind.paragraph, text: 'Window one. ${'W ' * 1500}'),
        ],
        notes: const {},
      );
      final h2 = await PlaybackHarness.create(sourceBook2);
      final book2 = h2.book;
      h2.settings.language = 'en';
      h2.settings.translationLanguage = 'ru';
      h2.library.setBookViewMode(book2.id, ViewMode.translation);
      final trEngine = FakeTranslationEngine(
        manual: true,
        onTranslate: (req) => TranslationResponse(
          blocks: {for (final b in req.blocks) b.id: 'Longer translated text for ${b.id} (${'x' * 50}).'},
        ),
      );
      final tr = TranslationCoordinator(engine: trEngine, store: FileTranslationStore(h2.root));
      final awake = FakeScreenAwake();
      final dl = FileChapterDownloads(
        queue: h2.queue,
        tariffs: Tariffs(today: h2.clock.now),
        bookFor: (_) => book2,
        screenAwake: awake,
        translator: tr,
        translationLanguage: () => 'ru',
      );
      addTearDown(() {
        dl.dispose();
        tr.dispose();
      });

      dl.start(book2, 0, h2.profile);
      final initialTotal = dl.task!.totalSeconds;
      await until(() => trEngine.calls.isNotEmpty);
      expect(awake.enabled, isTrue);

      // Background before window 0 resolves: wake lock drops, window 1 must not start in background.
      dl.setForeground(false);
      expect(awake.enabled, isFalse);
      trEngine.calls[0].release();
      await ioSettled();
      expect(trEngine.calls, hasLength(1));

      // Back to foreground: resumes window 1, acquires wake lock, updates totalSeconds after completion.
      dl.setForeground(true);
      expect(awake.enabled, isTrue);
      await until(() => trEngine.calls.length >= 2);
      trEngine.calls[1].release();
      await until(() => h2.engine.calls.isNotEmpty, 'synthesis begins after translation finishes');
      expect(dl.task!.totalSeconds, isNot(equals(initialTotal)));
      dl.stop();
      expect(awake.enabled, isFalse);
    });

    test('R12: FileQuoteAudioResolver retries TemporaryTtsError and cancels when cache invalidated mid-retry', () async {
      final root = Directory.systemTemp.createTempSync('spec006-quote-retry-');
      addTearDown(() => root.deleteSync(recursive: true));
      final encoder = WavAudioEncoder();
      final audio = FileAudioStore(root, encoder: encoder);
      final lib = FakeLibrary();
      final engine = FakeTtsEngine();
      final waited = <Duration>[];
      final resolver = FileQuoteAudioResolver(
        root: root,
        audio: audio,
        encoder: encoder,
        engine: engine,
        library: lib,
        wait: (d) async => waited.add(d),
      );
      final book = Book(
        id: 'qb-1',
        title: 'Title',
        author: 'Author',
        language: 'en',
        chapters: const [Chapter(title: 'C1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Quote sentence.')],
        notes: const {},
      );
      final profile = VoiceProfile(voiceId: defaultVoiceName, model: TtsModel.flash.id);

      engine.enqueue(error: const TemporaryTtsError('429', statusCode: 429));
      engine.enqueue(error: const TemporaryTtsError('503', statusCode: 503));
      final clip = await resolver.resolveQuoteAudio(book: book, speechText: 'Quote sentence.', profile: profile);
      expect(waited, const [Duration(seconds: 1), Duration(seconds: 2)]);
      expect(engine.calls, hasLength(3));
      expect(File(clip.filePath!).existsSync(), isTrue);

      // Invalidation during wait must throw StateError without extra synthesis calls.
      final cancelGate = Completer<void>();
      final resolverCancel = FileQuoteAudioResolver(
        root: root,
        audio: audio,
        encoder: encoder,
        engine: engine,
        library: lib,
        wait: (_) => cancelGate.future,
      );
      engine.enqueue(error: const TemporaryTtsError('429', statusCode: 429));
      final callsBefore = engine.calls.length;
      final future = resolverCancel.resolveQuoteAudio(book: book, speechText: 'Another sentence.', profile: profile);
      await until(() => engine.calls.length > callsBefore);
      resolverCancel.removeBookCache(book.id);
      cancelGate.complete();
      await expectLater(future, throwsStateError);
      expect(engine.calls.length, callsBefore + 1);
    });

    test('R13: UsageTokens migration, FileLibrary.recordUsage, and spentByMonth price text models', () async {
      // Legacy usage.json without outputTokens / cachedInputTokens parses cleanly.
      final legacy = UsageTokens.fromJson({'audioTokens': 100, 'inputTokens': 200});
      expect(legacy.audioTokens, 100);
      expect(legacy.inputTokens, 200);
      expect(legacy.outputTokens, 0);
      expect(legacy.cachedInputTokens, 0);

      final roundTrip = UsageTokens.fromJson(
        const UsageTokens(audioTokens: 0, inputTokens: 1000000, outputTokens: 500000, cachedInputTokens: 400000).toJson(),
      );
      expect(roundTrip.outputTokens, 500000);
      expect(roundTrip.cachedInputTokens, 400000);

      final lib = FakeLibrary(now: DateTime(2026, 12, 5));
      await lib.recordUsage(
        modelId: TtsModel.flash.id,
        audioTokens: 1000000,
        inputTokens: 0,
        at: DateTime(2026, 12, 5),
      );
      await lib.recordUsage(
        modelId: defaultTranslationModel,
        audioTokens: 0,
        inputTokens: 1000000,
        outputTokens: 1000000,
        cachedInputTokens: 0,
        at: DateTime(2026, 12, 5),
      );
      final expectedDollars = 9.0 + const TranslationUsage(inputTokens: 1000000, outputTokens: 1000000).estimatedDollars();
      expect(spentByMonth(lib, DateTime(2026, 12, 5)).first.dollars, closeTo(expectedDollars, 1e-9));
    });

    testWidgets('R10: ReaderScreen cancels translations silently on target language switch without showing error banner', (
      tester,
    ) async {
      final p = await pumpPrototype(tester, size: phone412, textScale: 1.0, locale: 'en');
      final trEngine = FakeTranslationEngine(
        manual: true,
        onTranslate: (req) => TranslationResponse(
          blocks: {for (final b in req.blocks) b.id: '[${req.targetLang}] ${b.text}'},
        ),
      );
      final translator = TranslationCoordinator(engine: trEngine, store: MemoryTranslationStore());
      addTearDown(translator.dispose);
      final services = AppServices(
        library: p.services.library,
        settings: p.services.settings,
        narration: p.services.narration,
        downloads: p.services.downloads,
        sampler: p.services.sampler,
        audio: p.services.audio,
        tariffs: p.services.tariffs,
        addBook: p.services.addBook,
        openUrl: p.services.openUrl,
        spentByMonth: p.services.spentByMonth,
        themePreviews: p.services.themePreviews,
        translator: translator,
        recap: p.services.recap,
        quoteAudio: p.services.quoteAudio,
        quoteExporter: p.services.quoteExporter,
        translationLanguage: () => p.settings.effectiveTranslationLanguage('en'),
      );
      final book = Book(
        id: 'kapitanskaya',
        title: 'Title',
        author: 'Author',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Original visible paragraph.')],
        notes: const {},
      );
      services.settings.language = 'en';
      services.settings.translationLanguage = 'ru';
      services.library.setBookViewMode(book.id, ViewMode.translation);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: ReaderScreen(services: services, book: book),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => until(() => trEngine.calls.isNotEmpty, 'ReaderScreen initiates ru translation'));
      expect(trEngine.calls.first.request.targetLang, 'ru');

      // Switch global target language + cancelAll while 'ru' call is still in-flight!
      services.settings.translationLanguage = 'de';
      translator.cancelAll();
      trEngine.calls.first.release();
      await tester.pump();
      await tester.runAsync(() => until(() => trEngine.calls.length >= 2, 'ReaderScreen starts de translation'));
      expect(trEngine.calls[1].request.targetLang, 'de');

      // Resolve 'de' call -> must render [de] text cleanly with zero cancelled error banner.
      trEngine.calls[1].release();
      await tester.pump();
      await tester.runAsync(ioSettled);
      await tester.pump();
      expect(find.textContaining('Translation cancelled'), findsNothing);
      final rendered = find
          .byType(RichText)
          .evaluate()
          .map((e) => (e.widget as RichText).text.toPlainText())
          .join('\n');
      expect(rendered, contains('[de] Original visible paragraph.'));
    });

    test('Gate 2 [P0]: restartSession immediately after cancelBook does not coalesce onto dead flight', () async {
      final h = await PlaybackHarness.create(playbackBook([['First block sentence.']]));
      h.settings.language = 'en';
      h.settings.translationLanguage = 'ru';
      h.library.setBookViewMode(h.book.id, ViewMode.translation);

      final trEngine = FakeTranslationEngine(
        manual: true,
        onTranslate: (req) => TranslationResponse(blocks: {for (final b in req.blocks) b.id: 'Перевод.'}),
      );
      final translator = TranslationCoordinator(engine: trEngine, store: FileTranslationStore(h.root));
      final c = FileNarrationController(
        library: h.library,
        settings: h.settings,
        queue: h.queue,
        player: h.player,
        sampler: FileVoiceSampler(queue: h.queue, player: FakePlayer(clock: h.clock)),
        clock: h.clock,
        translator: translator,
        translationLanguage: () => 'ru',
      );
      addTearDown(() {
        c.dispose();
        translator.dispose();
      });

      c.readFrom(h.book, 0);
      await until(() => trEngine.calls.isNotEmpty);
      expect(c.state, NarrationState.preparing);

      // Change voice (same targetLang!) while translation is preparing -> restartSession calls cancelBook & ensures synchronously.
      h.settings.voice = allVoices.last.name;
      c.restartSession();
      await until(() => trEngine.calls.length >= 2, 'second translation call starts for new session');
      trEngine.calls[0].release();
      trEngine.calls[1].release();
      await until(() => h.engine.calls.isNotEmpty, 'TTS synthesis starts for restarted session');
      expect(h.engine.calls.single.text, 'Перевод.');
      c.close();
    });

    test('Gate 2 [P1]: next-window failure still flushes cached trailing short group and suspend exits retry loop cleanly', () async {
      // 1. Trailing short group fallback when next window fails safety.
      final h = await PlaybackHarness.create(
        playbackBook(
          [
            ['Short one.', 'Short two.', 'Next failing block.'],
          ],
          kind: BlockKind.paragraph,
        ),
      );
      h.settings.language = 'en';
      h.settings.translationLanguage = 'ru';
      h.library.setBookViewMode(h.book.id, ViewMode.translation);
      final store = FileTranslationStore(h.root);
      await store.commitWindow(
        bookId: h.book.id,
        chapterIndex: 0,
        parserVersion: h.book.parserVersion,
        targetLang: 'ru',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {
          0: TranslatedBlock(index: 0, displayText: 'Короткий 1.', speechText: 'Короткий 1.'),
          1: TranslatedBlock(index: 1, displayText: 'Короткий 2.', speechText: 'Короткий 2.'),
        },
        memory: TranslationMemory(),
      );
      final failTr = FakeTranslationEngine()
        ..enqueueError(const TranslationError('Blocked block 2', reason: TranslationErrorReason.safety))
        ..enqueueError(const TranslationError('Blocked block 2', reason: TranslationErrorReason.safety));
      final tr = TranslationCoordinator(engine: failTr, store: store, wait: (_) async {});
      final c = FileNarrationController(
        library: h.library,
        settings: h.settings,
        queue: h.queue,
        player: h.player,
        sampler: FileVoiceSampler(queue: h.queue, player: FakePlayer(clock: h.clock)),
        clock: h.clock,
        translator: tr,
        translationLanguage: () => 'ru',
      );
      addTearDown(() {
        c.dispose();
        tr.dispose();
      });
      c.readFrom(h.book, 0);
      await until(() => h.engine.calls.isNotEmpty, 'flushes cached trailing short group despite next-window failure');
      expect(h.engine.calls.single.text, contains('Короткий 1.'));
      await h.release(0);
      h.clock.advance(const Duration(seconds: 10));
      await until(() => c.state == NarrationState.stopped, 'stops at failed boundary only after tail plays');
      expect(c.stopReason, StopReason.error);
      expect(c.error?.translationReason, TranslationErrorReason.safety);

      // 2. Backgrounding FileChapterDownloads during backoff retry exits cleanly and yields _serialize immediately.
      final bigPara = 'Sentence. ' * 250;
      final dlBookSrc = playbackBook([[bigPara, bigPara]], kind: BlockKind.paragraph);
      final h2 = await PlaybackHarness.create(dlBookSrc);
      final dlTrEngine = FakeTranslationEngine(manual: true)
        ..enqueueError(const TemporaryTranslationError('429', statusCode: 429));
      final dlTr = TranslationCoordinator(
        engine: dlTrEngine,
        store: FileTranslationStore(h2.root),
        wait: (_) => Future<void>.delayed(const Duration(seconds: 30)),
      );
      addTearDown(dlTr.dispose);
      final dl = FileChapterDownloads(
        queue: h2.queue,
        tariffs: Tariffs(today: h2.clock.now),
        bookFor: (_) => h2.book,
        screenAwake: FakeScreenAwake(),
        translator: dlTr,
        translationLanguage: () => 'ru',
      );
      addTearDown(dl.dispose);
      h2.library.setBookViewMode(h2.book.id, ViewMode.translation);
      h2.settings.translationLanguage = 'ru';
      dl.start(h2.book, 0, h2.profile);
      await until(() => dlTrEngine.calls.isNotEmpty);
      dlTrEngine.calls[0].release();
      await ioSettled();

      // Background during retry wait: must release _serialize immediately for interactive translation!
      dl.setForeground(false);
      final fgInteractive = dlTr.ensureBlockTranslated(h2.book, 1, targetLang: 'ru', prefetchNextWindow: false, interactive: true);
      await until(() => dlTrEngine.calls.length >= 2);
      dlTrEngine.calls[1].release();
      await fgInteractive;
      expect(dl.task?.status, DownloadStatus.running);
      dl.stop();
    });

    test('Gate 2 [P1/P2]: cross-representation listenStart uses (block, 0), translated listenStart matches long offset, and dispose rejects post-dispose retries', () async {
      final source = Book(
        id: 'listen-xrepr',
        title: 'Title',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'C1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Tiny orig.')],
        notes: const {},
      );
      final h = await PlaybackHarness.create(source);
      h.settings.language = 'en';
      h.settings.translationLanguage = 'ru';
      h.library.setBookViewMode(h.book.id, ViewMode.translation);
      final store = FileTranslationStore(h.root);
      await store.commitWindow(
        bookId: h.book.id,
        chapterIndex: 0,
        parserVersion: h.book.parserVersion,
        targetLang: 'ru',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {
          0: TranslatedBlock(
            index: 0,
            displayText: 'Первое длинное предложение перевода. Второе предложение перевода.',
            speechText: 'Первое длинное предложение перевода. Второе предложение перевода.',
          ),
        },
        memory: TranslationMemory(),
      );
      final trEngine = FakeTranslationEngine();
      final tr = TranslationCoordinator(engine: trEngine, store: store);
      final c = FileNarrationController(
        library: h.library,
        settings: h.settings,
        queue: h.queue,
        player: h.player,
        sampler: FileVoiceSampler(queue: h.queue, player: FakePlayer(clock: h.clock)),
        clock: h.clock,
        translator: tr,
        translationLanguage: () => 'ru',
      );
      addTearDown(c.dispose);

      // 1. Cross-representation (offsetInTranslation: false) resets offset cleanly to (0, 0).
      c.listen(h.book, const PageRange(ReadingPosition(0, 6), ReadingPosition(0, 10), offsetInTranslation: false));
      await until(() => h.engine.calls.isNotEmpty);
      expect(h.engine.calls.last.text, startsWith('Первое длинное'));
      await h.release(0);
      c.close();

      // 2. Translated Page 2 (offsetInTranslation: true, offset > origLen=10) aligns cleanly to second translated sentence!
      final callsBefore = h.engine.calls.length;
      c.listen(h.book, const PageRange(ReadingPosition(0, 35), ReadingPosition(0, 60), offsetInTranslation: true));
      await until(() => h.engine.calls.length > callsBefore);
      expect(h.engine.calls.last.text, 'Второе предложение перевода.');
      c.close();

      // 3. TranslationCoordinator.dispose rejects queued backoff retry cleanly without calling engine again.
      final retryEngine = FakeTranslationEngine(manual: true)
        ..enqueueError(const TemporaryTranslationError('503', statusCode: 503));
      final disposedTr = TranslationCoordinator(
        engine: retryEngine,
        store: MemoryTranslationStore(),
        wait: (_) => Future<void>.delayed(const Duration(seconds: 30)),
      );
      final fut = disposedTr.ensureBlockTranslated(h.book, 0, targetLang: 'de', prefetchNextWindow: false);
      await until(() => retryEngine.calls.isNotEmpty);
      retryEngine.calls[0].release();
      await ioSettled();
      disposedTr.dispose();
      await expectLater(
        fut,
        throwsA(isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.cancelled)),
      );
      expect(retryEngine.calls, hasLength(1));
      tr.dispose();
    });
  });
}
