import 'dart:io';

import 'package:audiobook_reader/audio/file_audio_store.dart';
import 'package:audiobook_reader/audio/wav_audio_encoder.dart';
import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/file_library.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/library/settings.dart';
import 'package:audiobook_reader/playback/clock.dart';
import 'package:audiobook_reader/playback/controller.dart';
import 'package:audiobook_reader/playback/fake_player.dart';
import 'package:audiobook_reader/playback/file_voice_sample.dart';
import 'package:audiobook_reader/playback/narration.dart';
import 'package:audiobook_reader/playback/synthesis_queue.dart';
import 'package:audiobook_reader/reader/page_style.dart';
import 'package:audiobook_reader/reader/pagination.dart';
import 'package:audiobook_reader/translation/coordinator.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/file_store.dart';
import 'package:audiobook_reader/tts/book_language.dart';
import 'package:audiobook_reader/tts/fake_engine.dart';
import 'package:audiobook_reader/tts/voices.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/harness.dart';
import 'support/playback_harness.dart';

void main() {
  group('Translation unit tests', () {
    test('AppSettings.translationLanguage resolves Same as interface by default and persists override', () {
      final settings = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id);
      expect(settings.translationLanguage, isNull);
      expect(settings.effectiveTranslationLanguage('uk'), 'uk');

      settings.translationLanguage = 'de';
      final encoded = settings.toJson();
      final restored = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id)..restore(encoded);
      expect(restored.translationLanguage, 'de');
      expect(restored.effectiveTranslationLanguage('uk'), 'de');

      restored.translationLanguage = '';
      expect(restored.translationLanguage, isNull);
    });

    test('FileLibrary persists ViewMode and NarrationSource smart default + override across reloads', () async {
      final root = Directory.systemTemp.createTempSync('stage2-lib-');
      addTearDown(() => root.deleteSync(recursive: true));
      final srcFile = File('${root.path}/sample.txt')..writeAsStringSync('First paragraph.\n\nSecond paragraph.');

      final settings1 = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id);
      final lib1 = FileLibrary(
        Directory('${root.path}/lib'),
        settings: settings1,
      );
      await lib1.ready;
      final added = await lib1.addFile(srcFile.path, 'sample.txt');
      expect(added, isNotNull);
      final id = added!.id;

      // Default is Original / Original.
      expect(lib1.bookViewMode(id), ViewMode.original);
      expect(lib1.bookNarrationSource(id), NarrationSource.original);

      // Bilingual view defaults NarrationSource to Translation unless overridden.
      lib1.setBookViewMode(id, ViewMode.bilingual);
      expect(lib1.bookNarrationSource(id), NarrationSource.translation);

      // Explicit override to Original stays pinned in Bilingual view.
      lib1.setBookNarrationSource(id, NarrationSource.original);
      expect(lib1.bookNarrationSource(id), NarrationSource.original);
      await lib1.flush();
      lib1.dispose();

      // Reload from disk and verify persistence.
      final settings2 = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id);
      final lib2 = FileLibrary(Directory('${root.path}/lib'), settings: settings2);
      await lib2.ready;
      expect(lib2.bookViewMode(id), ViewMode.bilingual);
      expect(lib2.bookNarrationSource(id), NarrationSource.original);
      lib2.dispose();
    });

    test('Bilingual and Translation ChapterPagination render paired fragments without altering original mode', () {
      final book = Book(
        id: 'pag-book',
        title: 'Title',
        author: 'Author',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 2)],
        blocks: const [
          Block(index: 0, kind: BlockKind.paragraph, text: 'Hello world from London.'),
          Block(index: 1, kind: BlockKind.paragraph, text: 'Goodbye friend.'),
        ],
        notes: const {},
      );
      final style = PageStyle(fontSize: 16, lineHeight: 27, textScaler: TextScaler.noScaling);
      const column = Size(320, 600);

      final origPag = ChapterPagination()
        ..start(book: book, style: style, column: column, block: 0, offset: 0, throughBook: true);
      while (!origPag.isComplete) {
        origPag.advancePage();
      }
      expect(origPag.pages.single.fragments.where((f) => f.secondary), isEmpty);

      final biPag = ChapterPagination()
        ..start(
          book: book,
          style: style,
          column: column,
          block: 0,
          offset: 0,
          throughBook: true,
          bilingual: true,
          translatedBlocks: const {
            0: Block(index: 0, kind: BlockKind.paragraph, text: 'Привет мир из Лондона.'),
            1: Block(index: 1, kind: BlockKind.paragraph, text: 'Прощай, друг.'),
          },
        );
      while (!biPag.isComplete) {
        biPag.advancePage();
      }
      final frags = biPag.pages.single.fragments;
      expect(frags.where((f) => f.block == 0 && f.secondary).length, 1);
      expect(frags.where((f) => f.block == 0 && !f.secondary).length, 1);
      origPag.dispose();
      biPag.dispose();
    });

    test('FileNarrationController narrates translation with target readingStyle, switches cleanly back to original, and stops on TranslationError', () async {
      final root = Directory.systemTemp.createTempSync('stage2-narration-');
      addTearDown(() => root.deleteSync(recursive: true));
      final libDir = Directory('${root.path}/lib');
      final bookFile = File('${root.path}/book.txt')..writeAsStringSync('Original paragraph one.\n\nOriginal paragraph two.');

      const clock = SystemPlaybackClock();
      final settings = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id, apiKey: 'secret-key-xyz')
        ..language = 'en'
        ..translationLanguage = 'ru';
      final library = FileLibrary(libDir, settings: settings, clock: () => DateTime(2026, 12, 8, 12));
      await library.ready;
      final entry = await library.addFile(bookFile.path, 'book.txt');
      final book = await library.loadBook(entry!.id);

      final audio = FileAudioStore(libDir, encoder: WavAudioEncoder());
      final tts = FakeTtsEngine();
      final queue = SynthesisQueue(engine: tts, audio: audio, library: library, settings: settings, clock: clock);
      final player = FakePlayer(clock: clock);
      final trEngine = FakeTranslationEngine(
        onTranslate: (req) => TranslationResponse(
          blocks: {for (final b in req.blocks) b.id: 'Русский блок ${b.id}.'},
        ),
      );
      final trStore = FileTranslationStore(libDir);
      final translator = TranslationCoordinator(
        engine: trEngine,
        store: trStore,
        redactSecret: (m) => m.replaceAll('secret-key-xyz', '[REDACTED]'),
      );

      final controller = FileNarrationController(
        library: library,
        settings: settings,
        queue: queue,
        player: player,
        sampler: FileVoiceSampler(queue: queue, player: FakePlayer(clock: clock)),
        clock: clock,
        translator: translator,
        translationLanguage: () => settings.effectiveTranslationLanguage('en'),
      );
      addTearDown(() async {
        controller.dispose();
        translator.dispose();
        queue.dispose();
        await queue.drain();
        await translator.waitForPrefetches();
        await library.flush();
        library.dispose();
      });

      // Set view mode to translation (auto-selects NarrationSource.translation).
      library.setBookViewMode(book.id, ViewMode.translation);
      expect(library.bookNarrationSource(book.id), NarrationSource.translation);

      controller.listen(book, const PageRange(ReadingPosition(0, 0), ReadingPosition(0, 10)));
      await until(() => tts.calls.isNotEmpty, 'translation TTS synthesis call');

      // Synthesizes translated speechText with target language reading style (`ru`).
      expect(tts.calls.first.text, contains('Русский блок'));
      expect(tts.calls.first.profile.style, readingStyleFor('ru'));
      expect(trEngine.calls.length, 1);

      // Toggle NarrationSource to original and call restartSession().
      library.setBookNarrationSource(book.id, NarrationSource.original);
      controller.restartSession();
      await until(() => tts.calls.any((c) => c.text.contains('Original paragraph')), 'original TTS call after toggle');

      final origCall = tts.calls.lastWhere((c) => c.text.contains('Original paragraph'));
      expect(origCall.profile.style, readingStyleFor('en'));

      // Permanent TranslationError stops narration cleanly with sanitized message.
      controller.close();
      final failingBook = Book(
        id: 'fail-tr-book',
        title: 'Fail',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Needs translation.')],
        notes: const {},
      );
      // Save view mode via an existing library entry ID OR point trEngine error on current book after deleting cache:
      await trStore.deleteBook(book.id);
      library.setBookNarrationSource(book.id, NarrationSource.translation);
      trEngine.enqueueError(const TranslationError('Rejected secret-key-xyz', reason: TranslationErrorReason.invalidKey));
      controller.listen(book, const PageRange(ReadingPosition(0, 0), ReadingPosition(0, 5)));
      await until(() => controller.state == NarrationState.stopped, 'narration stopped on TranslationError');
      expect(controller.stopReason, StopReason.error);
      expect(controller.error?.kind, NarrationErrorKind.badKey);
      expect(controller.error?.googleMessage, isNot(contains('secret-key-xyz')));
      expect(controller.error?.googleMessage, contains('[REDACTED]'));
      expect(failingBook.id, 'fail-tr-book');
    });
  });

  group('Translation widget tests (narrow 320dp + 1.5x font scale)', () {
    testWidgets('Settings Translation language sheet, Reader 文A sheet, and Recap sheet fit cleanly', (tester) async {
      final p = await pumpPrototype(tester, size: phone320, textScale: 1.5, locale: 'en');
      expect(tester.takeException(), isNull);

      // Open SettingsScreen via shelf Settings button.
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await settle(tester);
      final trRow = find.byKey(const Key('settings-translation-language'));
      expect(trRow, findsOneWidget);

      await tester.ensureVisible(trRow);
      await settle(tester);
      await tester.tap(trRow);
      await settle(tester);
      final plTile = find.byKey(const Key('translation-language-pl'));
      await tester.ensureVisible(plTile);
      await settle(tester);
      await tester.tap(plTile);
      await settle(tester);
      expect(p.settings.translationLanguage, 'pl');
      expect(tester.takeException(), isNull);

      // Back to shelf & open book.
      await tester.pageBack();
      await settle(tester);
      await openBook(tester, 'Капитанская дочка');

      // Show panels to access reading mode and Contents (wait past FreshLayerGuard 350ms).
      await tester.tapAt(const Offset(160, 320));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(find.byKey(const Key('reader-translation-btn')), findsOneWidget);

      // Open 文A sheet and switch to Bilingual.
      await tester.tap(find.byKey(const Key('reader-translation-btn')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      await tester.tap(find.byKey(const Key('view-mode-bilingual')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(p.library.bookViewMode('kapitanskaya'), ViewMode.bilingual);
      expect(p.library.bookNarrationSource('kapitanskaya'), NarrationSource.translation);
      expect(tester.takeException(), isNull);

      // Dismiss sheet cleanly and wait past ReaderScreen _guardLayer (350ms), then open Recap sheet.
      Navigator.of(tester.element(find.byKey(const Key('translation-sheet')))).pop();
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.toc_rounded));
      await settle(tester);
      final recap = find.byKey(const Key('toc-recap-btn'));
      await tester.ensureVisible(recap);
      await tester.tap(recap);
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(find.byKey(const Key('recap-sheet')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Translation regression tests', () {
    test('Bilingual ChapterPagination preserves block anchor when original offset exceeds translation length and backfills without extra gap', () async {
      final book = Book(
        id: 'bi-anchor',
        title: 'Title',
        author: 'Author',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 2)],
        blocks: [
          Block(index: 0, kind: BlockKind.paragraph, text: 'Long original paragraph. ' * 12),
          const Block(index: 1, kind: BlockKind.paragraph, text: 'Second paragraph.'),
        ],
        notes: const {},
      );
      final style = PageStyle(fontSize: 16, lineHeight: 27, textScaler: TextScaler.noScaling);
      const column = Size(320, 420);
      const translations = {
        0: Block(index: 0, kind: BlockKind.paragraph, text: 'Короткий перевод.'),
        1: Block(index: 1, kind: BlockKind.paragraph, text: 'Второй абзац.'),
      };

      // Reflow from offset 200 in original block 0 (> translated length 17) must stay on block 0, not skip to block 1.
      final pag = ChapterPagination()
        ..start(
          book: book,
          style: style,
          column: column,
          block: 0,
          offset: 200,
          throughBook: true,
          bilingual: true,
          translatedBlocks: translations,
        );
      while (!pag.isComplete) {
        pag.advancePage();
      }
      expect(pag.pages.first.firstBlock, 0);
      expect(pag.pages.first.fragments.any((f) => f.block == 0 && f.secondary), isTrue);
      pag.dispose();

      // Backfill pagination from block 1 via loadPrevious() must not insert an extra vertical gap inside paired block 0.
      final backPag = ChapterPagination()
        ..start(
          book: book,
          style: style,
          column: const Size(320, 600),
          block: 1,
          offset: 0,
          throughBook: false,
          bilingual: true,
          translatedBlocks: translations,
        );
      final count = await backPag.loadPrevious();
      expect(count, greaterThanOrEqualTo(1));
      final prevPage = backPag.pages.first;
      final sec0 = prevPage.fragments.lastWhere((f) => f.block == 0 && f.secondary);
      final pri0 = prevPage.fragments.firstWhere((f) => f.block == 0 && !f.secondary);
      final expectedGap = 27.0 * 0.2;
      expect((pri0.top - (sec0.top + sec0.height)).abs(), closeTo(expectedGap, 0.5));
      backPag.dispose();
    });

    test('FileNarrationController skips leading non-translatable blocks, handles session switch during translation, and guards endOfChapter sleep', () async {
      final root = Directory.systemTemp.createTempSync('stage2-gate2-ctrl-');
      addTearDown(() => root.deleteSync(recursive: true));
      final libDir = Directory('${root.path}/lib');
      final bookFile = File('${root.path}/b.txt')..writeAsStringSync('***\n\nFirst spoken line.');

      final clock = ManualPlaybackClock();
      final settings = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id, apiKey: 'k')
        ..language = 'en'
        ..translationLanguage = 'ru';
      final library = FileLibrary(libDir, settings: settings, clock: () => DateTime(2026, 12, 8, 12));
      await library.ready;
      final added = await library.addFile(bookFile.path, 'b.txt');
      final parsed = await library.loadBook(added!.id);
      // Book with leading separator + uncaptioned image + spoken block in both ch 0 and ch 1.
      final book = Book(
        id: parsed.id,
        title: parsed.title,
        author: parsed.author,
        language: 'en',
        chapters: const [
          Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 3),
          Chapter(title: 'Ch 2', level: 1, firstBlock: 3, blockCount: 2),
        ],
        blocks: const [
          Block(index: 0, kind: BlockKind.separator, text: '***'),
          Block(index: 1, kind: BlockKind.image, text: '', imageId: 'img-1'),
          Block(index: 2, kind: BlockKind.paragraph, text: 'First spoken sentence.'),
          Block(index: 3, kind: BlockKind.separator, text: '***'),
          Block(index: 4, kind: BlockKind.paragraph, text: 'Second chapter sentence.'),
        ],
        notes: const {},
      );
      library.setBookViewMode(book.id, ViewMode.translation);

      final audio = FileAudioStore(libDir, encoder: WavAudioEncoder());
      final tts = FakeTtsEngine();
      final queue = SynthesisQueue(engine: tts, audio: audio, library: library, settings: settings, clock: clock);
      final player = FakePlayer(clock: clock);
      final trEngine = FakeTranslationEngine(
        manual: true,
        onTranslate: (req) => TranslationResponse(blocks: {for (final b in req.blocks) b.id: 'Перевод ${b.id}.'}),
      );
      final translator = TranslationCoordinator(engine: trEngine, store: FileTranslationStore(libDir));
      final controller = FileNarrationController(
        library: library,
        settings: settings,
        queue: queue,
        player: player,
        sampler: FileVoiceSampler(queue: queue, player: FakePlayer(clock: clock)),
        clock: clock,
        translator: translator,
        translationLanguage: () => 'ru',
      );
      addTearDown(() async {
        controller.dispose();
        translator.dispose();
        queue.dispose();
        await queue.drain();
        await translator.waitForPrefetches();
        await library.flush();
        library.dispose();
      });

      // 1. Start from leading separator at chapter 0 -> translates block 2 and starts playing without blocking on ch 1.
      controller.listen(book, const PageRange(ReadingPosition(0, 0), ReadingPosition(0, 0)));
      await until(() => trEngine.calls.isNotEmpty, 'first translation call');
      trEngine.calls.first.release();
      await until(() => controller.state == NarrationState.playing, 'reaches playing despite leading separator');
      expect(tts.calls.first.text, contains('Перевод 2.'));
      // Wait for non-blocking lookahead for ch 1 (skipping separator at block 3!) and release it cleanly.
      await until(() => trEngine.calls.length >= 2, 'lookahead translates ch 1 skipping separator');
      trEngine.calls[1].release();
      await until(() => controller.state == NarrationState.playing);

      // 2. Session switch while a translation call is pending: reset store cleanly, readFrom block 4, then switch to block 2.
      controller.pause();
      translator.cancelBook(book.id);
      await translator.store.deleteBook(book.id);
      final callCountBeforeSwitch = trEngine.calls.length;
      controller.readFrom(book, 4);
      await until(() => trEngine.calls.length > callCountBeforeSwitch, 'second session translation starts');
      // Switch session to block 2 before call finishes -> release old call -> new session must not starve!
      controller.readFrom(book, 2);
      controller.resume();
      trEngine.calls[callCountBeforeSwitch].release();
      await until(() => trEngine.calls.length > callCountBeforeSwitch + 1, 'third session translation runs without starving');
      trEngine.calls[callCountBeforeSwitch + 1].release();
      await until(() => controller.state == NarrationState.playing, 'new session reaches playing');

      // 3. End-of-chapter sleep when next chapter translation is pending must NOT throw RangeError on exhaustion.
      translator.cancelBook(book.id);
      await translator.store.deleteChapter(book.id, 1, targetLang: 'ru');
      controller.pause();
      controller.readFrom(book, 2);
      controller.resume();
      controller.setSleepTimer(SleepTimer.endOfChapter(clock.now()));
      await until(() => controller.state == NarrationState.playing, 'playing ch0 before finish');
      clock.advance(const Duration(seconds: 30));
      for (final c in trEngine.calls) {
        c.release();
      }
      await ioSettled();
    });
  });
}
