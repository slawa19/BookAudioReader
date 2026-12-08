import 'dart:io';
import 'dart:typed_data';

import 'package:audiobook_reader/audio/file_audio_store.dart';
import 'package:audiobook_reader/audio/wav_audio_encoder.dart';
import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/file_library.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/library/settings.dart';
import 'package:audiobook_reader/playback/file_quote_audio.dart';
import 'package:audiobook_reader/playback/quote_audio.dart';
import 'package:audiobook_reader/screens/l10n/app_localizations.dart';
import 'package:audiobook_reader/screens/quote_builder_screen.dart';
import 'package:audiobook_reader/screens/services.dart';
import 'package:audiobook_reader/translation/coordinator.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/quotes.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:audiobook_reader/tts/fake_engine.dart';
import 'package:audiobook_reader/tts/fingerprint.dart';
import 'package:audiobook_reader/tts/voices.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/flows.dart';
import 'support/harness.dart';

class _RecordingQuoteAudioResolver implements QuoteAudioResolver {
  _RecordingQuoteAudioResolver(this.inner);
  final QuoteAudioResolver inner;
  final List<String> resolvedTexts = [];

  @override
  bool hasCachedAudio({required String bookId, required String speechText, required VoiceProfile profile}) =>
      inner.hasCachedAudio(bookId: bookId, speechText: speechText, profile: profile);

  @override
  Future<QuoteAudioClip> resolveQuoteAudio({
    required Book book,
    required String speechText,
    required VoiceProfile profile,
  }) {
    resolvedTexts.add(speechText);
    return inner.resolveQuoteAudio(book: book, speechText: speechText, profile: profile);
  }

  @override
  void removeBookCache(String bookId) => inner.removeBookCache(bookId);

  @override
  void clearAllCache() => inner.clearAllCache();
}

void main() {
  group('Spec 004 Stage 3 pure-Dart quote logic (FR-7, FR-8)', () {
    test('extractQuoteText clamps custom ranges to 1,000 chars and identifies whole vs custom blocks', () {
      final longText = 'Alpha beta gamma delta. ' * 60; // > 1400 chars
      final book = Book(
        id: 'q-book',
        title: 'Book Title',
        author: 'Jane Doe',
        language: 'en',
        chapters: const [Chapter(title: 'Chapter One', level: 1, firstBlock: 0, blockCount: 2)],
        blocks: [
          const Block(index: 0, kind: BlockKind.paragraph, text: 'Short first sentence. Second sentence.'),
          Block(index: 1, kind: BlockKind.paragraph, text: longText),
        ],
        notes: const {},
      );

      final whole = extractQuoteText(
        book,
        QuoteSpan(startBlock: 0, startOffset: 0, endBlock: 0, endOffset: book.blocks[0].text.length),
      );
      expect(whole.isWholeSingleBlock, isTrue);
      expect(whole.wasClamped, isFalse);
      expect(whole.displayText, 'Short first sentence. Second sentence.');

      final custom = extractQuoteText(
        book,
        const QuoteSpan(startBlock: 0, startOffset: 0, endBlock: 0, endOffset: 21),
      );
      expect(custom.isWholeSingleBlock, isFalse);
      expect(custom.displayText, 'Short first sentence.');

      final clamped = extractQuoteText(
        book,
        QuoteSpan(startBlock: 1, startOffset: 0, endBlock: 1, endOffset: longText.length),
      );
      expect(clamped.wasClamped, isTrue);
      expect(clamped.displayText.length, lessThanOrEqualTo(maxQuoteChars));
      expect(clamped.clampedSpan.endOffset, lessThanOrEqualTo(maxQuoteChars));
    });

    test('pairBilingualQuote aligns matching sentences and falls back to full block on mismatch', () {
      final matched = pairBilingualQuote(
        primaryBlockText: 'Первое предложение. Второе важное предложение!',
        startOffset: 22,
        endOffset: 44,
        secondaryBlockText: 'First sentence. Second important sentence!',
      );
      expect(matched.sentenceMatched, isTrue);
      expect(
        'First sentence. Second important sentence!'.substring(matched.start, matched.end),
        'Second important sentence!',
      );

      final mismatched = pairBilingualQuote(
        primaryBlockText: 'Первое. Второе. Третье.',
        startOffset: 8,
        endOffset: 15,
        secondaryBlockText: 'Merged single translated sentence.',
      );
      expect(mismatched.sentenceMatched, isFalse);
      expect(mismatched.start, 0);
      expect(mismatched.end, 'Merged single translated sentence.'.length);
    });

    test('formatQuoteMarkdown produces Obsidian/Telegram-ready Markdown', () {
      final md = formatQuoteMarkdown(
        primaryText: 'Time waits for no one.',
        secondaryText: 'Время никого не ждёт.',
        bookTitle: 'Novel',
        author: 'A. Author',
        chapterTitle: 'Chapter 3',
      );
      expect(md, contains('> Time waits for no one.'));
      expect(md, contains('> *Время никого не ждёт.*'));
      expect(md, contains('— *A. Author*, **Novel**, (Chapter 3)'));
    });
  });

  group('FileQuoteAudioResolver & LRU quotes_cache (SC-5)', () {
    test('reuses AudioStore for cached whole blocks at 0 cost and synthesizes custom sub-spans once into quotes_cache/', () async {
      final root = Directory.systemTemp.createTempSync('quote-audio-');
      addTearDown(() => root.deleteSync(recursive: true));
      final libDir = Directory('${root.path}/lib');
      final bookFile = File('${root.path}/b.txt')..writeAsStringSync('Whole cached paragraph.\n\nSecond paragraph.');
      final settings = AppSettings(voice: defaultVoiceName, modelId: TtsModel.flash.id);
      final library = FileLibrary(libDir, settings: settings, clock: () => DateTime(2026, 12, 8, 12));
      await library.ready;
      final entry = await library.addFile(bookFile.path, 'b.txt');
      final book = await library.loadBook(entry!.id);
      addTearDown(library.dispose);

      final audio = FileAudioStore(libDir, encoder: WavAudioEncoder());
      const profile = VoiceProfile(voiceId: defaultVoiceName, model: 'gemini-3.8-flash-tts', style: 'Read cleanly');
      final wholeFp = fingerprint('Whole cached paragraph.', profile, audio.formatId);
      await audio.put(wholeFp, Uint8List(400), 24000, bookId: book.id);

      final engine = FakeTtsEngine();
      final resolver = FileQuoteAudioResolver(
        root: libDir,
        audio: audio,
        encoder: audio.encoder,
        engine: engine,
        library: library,
        maxCachedClipsPerBook: 2,
      );

      // 1. Whole cached block hits AudioStore at 0 TTS calls.
      final reused = await resolver.resolveQuoteAudio(
        book: book,
        speechText: 'Whole cached paragraph.',
        profile: profile,
      );
      expect(reused.reusedBookAudio, isTrue);
      expect(reused.cacheHit, isTrue);
      expect(engine.calls, isEmpty);

      // 2. Custom sub-block synthesizes once into quotes_cache/ and hits cache on repeat exports.
      final custom1 = await resolver.resolveQuoteAudio(
        book: book,
        speechText: 'Whole cached',
        profile: profile,
      );
      expect(custom1.reusedBookAudio, isFalse);
      expect(custom1.cacheHit, isFalse);
      expect(custom1.filePath, contains('quotes_cache'));
      expect(engine.calls.length, 1);

      final custom2 = await resolver.resolveQuoteAudio(
        book: book,
        speechText: 'Whole cached',
        profile: profile,
      );
      expect(custom2.cacheHit, isTrue);
      expect(engine.calls.length, 1); // 0 re-synthesis on format/theme switch

      // 3. Clearing audio removes quotes_cache too.
      audio.removeBook(book.id);
      expect(resolver.hasCachedAudio(bookId: book.id, speechText: 'Whole cached', profile: profile), isFalse);

      // 4. Late quote synthesis after removeBookCache does not recreate deleted quotes_cache/.
      final delayedEngine = FakeTtsEngine(manual: true);
      final delayedResolver = FileQuoteAudioResolver(
        root: libDir,
        audio: audio,
        encoder: audio.encoder,
        engine: delayedEngine,
        library: library,
      );
      final lateWrite = delayedResolver.resolveQuoteAudio(
        book: book,
        speechText: 'Delayed quote.',
        profile: profile,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(delayedEngine.calls.length, 1);
      delayedResolver.removeBookCache(book.id);
      delayedEngine.calls.single.release();
      await expectLater(lateWrite, throwsA(isA<StateError>()));
      expect(Directory('${libDir.path}/books/${book.id}/quotes_cache').existsSync(), isFalse);
    });
  });

  group('Stage 3 widget integration (320dp + 1.5x font scale)', () {
    testWidgets('Reader long-press shows Audio quote & handles, QuoteBuilder exports MP4, Ogg, and Markdown with watermark', (tester) async {
      final p = await pumpPrototype(tester, size: phone320, textScale: 1.5, locale: 'en');
      await openKapitanskaya(tester, p, at: const ReadingPosition(0, 0));

      // Long press on visible paragraph to trigger custom selection handles + pill.
      await tester.longPressAt(const Offset(160, 260));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      expect(find.byKey(const Key('read-from-here')), findsOneWidget);
      expect(find.byKey(const Key('audio-quote-btn')), findsOneWidget);
      expect(find.byKey(const Key('quote-handle-start')), findsOneWidget);
      expect(find.byKey(const Key('quote-handle-end')), findsOneWidget);

      // Open QuoteBuilderScreen.
      await tester.tap(find.byKey(const Key('audio-quote-btn')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      expect(find.byKey(const Key('quote-watermark')), findsOneWidget);
      expect(find.text('Created with Book AudioReader'), findsOneWidget);

      // Switch theme & aspect ratio, copy Markdown, export Ogg & MP4 cleanly.
      final indigoChip = find.byKey(const Key('quote-theme-indigo'));
      await tester.ensureVisible(indigoChip);
      await settle(tester);
      await tester.tap(indigoChip);
      final aspectChip = find.byKey(const Key('quote-aspect-1x1'));
      await tester.ensureVisible(aspectChip);
      await settle(tester);
      await tester.tap(aspectChip);
      await settle(tester);

      final mdBtn = find.byKey(const Key('quote-export-md'));
      await tester.ensureVisible(mdBtn);
      await settle(tester);
      await tester.tap(mdBtn);
      await settle(tester);

      final oggBtn = find.byKey(const Key('quote-export-ogg'));
      await tester.ensureVisible(oggBtn);
      await settle(tester);
      await tester.tap(oggBtn);
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      final mp4Btn = find.byKey(const Key('quote-export-mp4'));
      await tester.ensureVisible(mp4Btn);
      await settle(tester);
      await tester.tap(mp4Btn);
      await tester.pump();
      await tester.runAsync(() async {
        for (var i = 0; i < 20 && p.quoteExporter.mp4Calls.isEmpty; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
        }
      });
      await settle(tester);

      expect(p.quoteExporter.oggCalls.length, 1);
      expect(p.quoteExporter.mp4Calls.length, 1);
      expect(p.quoteExporter.mp4Calls.single.width, 1080);
      expect(p.quoteExporter.mp4Calls.single.height, 1080);
      expect(p.quoteExporter.sharedFiles.length, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('QuoteBuilder honors custom selection offsets in Original mode and blocks Translation export while translation loads', (tester) async {
      final p = await pumpPrototype(tester, size: phone412, textScale: 1.0, locale: 'en');
      final trEngine = FakeTranslationEngine(manual: true);
      final translator = TranslationCoordinator(engine: trEngine, store: MemoryTranslationStore());
      addTearDown(translator.dispose);
      final recorder = _RecordingQuoteAudioResolver(p.quoteAudio);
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
        quoteAudio: recorder,
        quoteExporter: p.services.quoteExporter,
        translationLanguage: () => 'ru',
      );
      final book = Book(
        id: 'kapitanskaya',
        title: 'Title',
        author: 'Author',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: const [
          Block(index: 0, kind: BlockKind.paragraph, text: 'Alpha beta first sentence. Second sentence ignored.'),
        ],
        notes: const {},
      );
      services.library.setBookViewMode(book.id, ViewMode.original);
      services.library.setBookNarrationSource(book.id, NarrationSource.original);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: QuoteBuilderScreen(
            services: services,
            book: book,
            initialSpan: const QuoteSpan(startBlock: 0, startOffset: 11, endBlock: 0, endOffset: 26),
          ),
        ),
      );
      await settle(tester);

      // Export Ogg in Original mode -> must pass exact custom trimmed substring ('first sentence.'), NOT full paragraph.
      final oggBtn = find.byKey(const Key('quote-export-ogg'));
      await tester.ensureVisible(oggBtn);
      await settle(tester);
      await tester.tap(oggBtn);
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(recorder.resolvedTexts.single, 'first sentence.');

      // Switch audio source to Translation -> export buttons disabled while translation is pending!
      final trChip = find.byKey(const Key('quote-audio-translation'));
      await tester.ensureVisible(trChip);
      await settle(tester);
      await tester.tap(trChip);
      await tester.pump();

      expect(tester.widget<FilledButton>(find.byKey(const Key('quote-export-mp4'))).onPressed, isNull);
      expect(tester.widget<FilledButton>(oggBtn).onPressed, isNull);

      // Complete pending translation -> export re-enables with translated speech text.
      expect(trEngine.calls.length, 1);
      trEngine.calls.single.release();
      await settle(tester);
      expect(tester.widget<FilledButton>(oggBtn).onPressed, isNotNull);
    });
  });
}
