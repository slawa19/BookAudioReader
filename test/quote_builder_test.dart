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
import 'package:audiobook_reader/reader/page_style.dart' show bookFontFamily;
import 'package:audiobook_reader/screens/common.dart' show uiFontFamily;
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
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'gesture_support.dart';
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
  group('Quote logic', () {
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

      // Whitespace-only slice returns normalized non-inverted clampedSpan.
      final wsBook = Book(
        id: 'ws',
        title: 'T',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'C', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: '     ')],
        notes: const {},
      );
      final emptySlice = extractQuoteText(wsBook, const QuoteSpan(startBlock: 0, startOffset: 2, endBlock: 0, endOffset: 5));
      expect(emptySlice.displayText, isEmpty);
      expect(emptySlice.clampedSpan.endOffset, greaterThanOrEqualTo(emptySlice.clampedSpan.startOffset));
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

    test('sentenceRangeAt, wordRangeAt, and snapWordOffset handle sentences, whitespace gaps, and bounds cleanly', () {
      const text = 'First quiet line. Second longer line here! Third line?';
      // Offset inside second sentence returns only second sentence.
      final s2 = sentenceRangeAt(text, 25);
      expect(text.substring(s2.start, s2.end), 'Second longer line here!');

      // Whitespace between sentences snaps cleanly rather than returning empty.
      final gap = sentenceRangeAt(text, 17);
      expect(text.substring(gap.start, gap.end), isNotEmpty);

      // Word extraction & snapping at start vs end boundaries.
      final w = wordRangeAt(text, 27); // inside 'longer'
      expect(text.substring(w.start, w.end), 'longer');
      expect(snapWordOffset(text, 27, isStart: true), 25);
      expect(snapWordOffset(text, 27, isStart: false), 31);

      // Punctuationless single long block clamps cleanly at maxChars and windows around offset on page 2.
      final noPunct = 'word ' * 300;
      final clamped = sentenceRangeAt(noPunct, 10, maxChars: 100);
      expect(clamped.end - clamped.start, lessThanOrEqualTo(100));
      expect(clamped.end, greaterThan(clamped.start));

      final page2 = sentenceRangeAt(noPunct, 1250, maxChars: 1000);
      expect(page2.start, greaterThan(0));
      expect(page2.end, greaterThanOrEqualTo(1250));
      expect(page2.end - page2.start, lessThanOrEqualTo(1000));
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

  group('Stage 3 & Quote UX 2.0 widget integration (320dp + 1.5x font scale)', () {
    testWidgets('Reader long-press selects a sentence, drags teardrop handle without turning page, and preserves selection on round-trip', (tester) async {
      final p = await pumpPrototype(tester, size: phone320, textScale: 1.5, locale: 'en');
      await openKapitanskaya(tester, p, at: const ReadingPosition(0, 0));

      // Long press on visible paragraph to trigger sentence selection + handles + primary/secondary pills.
      await tester.longPressAt(const Offset(160, 260));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      expect(find.byKey(const Key('read-from-here')), findsOneWidget);
      expect(find.byKey(const Key('audio-quote-btn')), findsOneWidget);
      expect(find.byKey(const Key('quote-handle-start')), findsOneWidget);
      expect(find.byKey(const Key('quote-handle-end')), findsOneWidget);

      final st = reader(tester);
      final pageBefore = st.page;
      final selBefore = st.quoteSelection;
      expect(selBefore, isNotNull);

      // Drag the end handle rightward/downward — page must NOT turn and selection bounds move cleanly.
      final endCenter = tester.getCenter(find.byKey(const Key('quote-handle-end')));
      final finger = await Finger.down(tester, endCenter);
      await finger.move(const Offset(48, 22), ms: 180);
      await finger.up();
      await settle(tester);
      expect(st.page, pageBefore);
      expect(st.quoteSelection, isNot(equals(selBefore)));

      // Open QuoteBuilderScreen -> calm 4-element layout (no RangeSlider), return via Back -> selection preserved!
      await tester.tap(find.byKey(const Key('audio-quote-btn')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      expect(find.byKey(const Key('quote-watermark')), findsOneWidget);
      expect(find.text('Created with Book AudioReader'), findsOneWidget);
      expect(find.byType(RangeSlider), findsNothing);
      expect(find.byKey(const Key('quote-open-fragment')), findsOneWidget);
      expect(find.byKey(const Key('quote-open-style')), findsOneWidget);
      expect(find.byKey(const Key('quote-open-share')), findsOneWidget);

      // Navigate back -> selection remains active with both handles visible!
      await tester.tap(find.byTooltip('Back'));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(find.byKey(const Key('quote-handle-start')), findsOneWidget);
      expect(find.byKey(const Key('quote-handle-end')), findsOneWidget);
      expect(find.byKey(const Key('audio-quote-btn')), findsOneWidget);

      // Re-open QuoteBuilder -> test Aa Font sheet, Share PNG/MD/OGG/MP4 & audio preview.
      await tester.tap(find.byKey(const Key('audio-quote-btn')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      await tester.tap(find.byKey(const Key('quote-open-style')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      await tester.tap(find.byKey(const Key('quote-theme-dark')));
      await tester.tap(find.byKey(const Key('quote-aspect-1x1')));
      await settle(tester);
      final slider = tester.widget<Slider>(find.byKey(const Key('quote-font-slider')));
      if (slider.max > slider.min && slider.onChanged != null) {
        slider.onChanged!(slider.min);
        await settle(tester);
      }

      // The style sheet can fill the screen at large text sizes.
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      // Open Share sheet -> copy Markdown, export PNG (0 audio calls!), OGG, MP4.
      Future<void> openShareAndSelect(String formatKey) async {
        await tester.tap(find.byKey(const Key('quote-open-share')));
        await tester.pump(const Duration(milliseconds: 400));
        await settle(tester);
        await tester.tap(find.byKey(Key(formatKey)));
        await settle(tester);
      }

      await openShareAndSelect('quote-format-md');
      await tester.tap(find.byKey(const Key('quote-share-confirm')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await settle(tester);
      expect(find.text('Text copied'), findsOneWidget);

      await openShareAndSelect('quote-format-png');
      // Audio preview box must be hidden for free PNG export.
      expect(find.byKey(const Key('quote-audio-preview')), findsNothing);
      await tester.tap(find.byKey(const Key('quote-share-confirm')));
      await tester.runAsync(() async {
        for (var i = 0; i < 20 && p.quoteExporter.pngCalls.isEmpty; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
        }
      });
      await settle(tester);

      await openShareAndSelect('quote-format-ogg');
      expect(find.byKey(const Key('quote-audio-preview')), findsOneWidget);
      await tester.tap(find.byKey(const Key('quote-share-confirm')));
      await tester.runAsync(() async {
        for (var i = 0; i < 20 && p.quoteExporter.oggCalls.isEmpty; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
        }
      });
      await settle(tester);

      await openShareAndSelect('quote-format-mp4');
      await tester.tap(find.byKey(const Key('quote-share-confirm')));
      await tester.runAsync(() async {
        for (var i = 0; i < 20 && p.quoteExporter.mp4Calls.isEmpty; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
        }
      });
      await settle(tester);

      expect(p.quoteExporter.pngCalls.length, 1);
      expect(p.quoteExporter.oggCalls.length, 1);
      expect(p.quoteExporter.mp4Calls.length, 1);
      expect(p.quoteExporter.mp4Calls.single.width, 1080);
      expect(p.quoteExporter.mp4Calls.single.height, 1080);
      expect(p.quoteExporter.sharedFiles.length, 3);
      expect(p.quoteExporter.sharedFiles.first.mimeType, 'image/png');
      expect(tester.takeException(), isNull);
    });

    testWidgets('QuoteBuilder honors custom selection, Fragment Picker word tap, Translation load gate, and audio preview', (tester) async {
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
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 2)],
        blocks: const [
          Block(index: 0, kind: BlockKind.paragraph, text: 'Alpha beta first sentence. Second sentence ignored.'),
          Block(index: 1, kind: BlockKind.paragraph, text: 'Another following paragraph for context.'),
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

      // 1. Open Fragment Picker first -> smart tap on earlier word ('Alpha') expands start backward, then Done.
      await tester.tap(find.byKey(const Key('quote-open-fragment')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      final countBefore = tester.widget<Text>(find.byKey(const Key('quote-char-count'))).data;
      expect(countBefore, '15 / 1000 chars');
      expect(find.byKey(const Key('fragment-handle-start')), findsOneWidget);
      expect(find.byKey(const Key('fragment-handle-end')), findsOneWidget);

      final startHandleBox = tester.getRect(find.byKey(const Key('fragment-handle-start')));
      await tester.tapAt(Offset(32, startHandleBox.top - 10));
      await settle(tester);
      final countAfter = tester.widget<Text>(find.byKey(const Key('quote-char-count'))).data;
      expect(countAfter, isNot(equals(countBefore)));

      await tester.tap(find.byKey(const Key('quote-fragment-done')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      // 2. Open Share -> select OGG -> preview audio passes expanded custom span ('Alpha beta first sentence.').
      await tester.tap(find.byKey(const Key('quote-open-share')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      await tester.tap(find.byKey(const Key('quote-format-ogg')));
      await settle(tester);

      await tester.tap(find.byKey(const Key('quote-audio-preview')));
      await tester.pump(const Duration(milliseconds: 350));
      await settle(tester);
      expect(recorder.resolvedTexts.single, 'Alpha beta first sentence.');
      // Stop preview cleanly so no pending simulation timer remains open.
      await tester.tap(find.byKey(const Key('quote-audio-preview')));
      await settle(tester);

      // 3. Switch audio source to Translation -> Confirm CTA blocked while translation loads!
      await tester.tap(find.byKey(const Key('quote-audio-translation')));
      await tester.pump();
      expect(tester.widget<FilledButton>(find.byKey(const Key('quote-share-confirm'))).onPressed, isNull);

      // Complete pending translation -> Confirm re-enables!
      expect(trEngine.calls.length, 1);
      trEngine.calls.single.release();
      await settle(tester);
      expect(tester.widget<FilledButton>(find.byKey(const Key('quote-share-confirm'))).onPressed, isNotNull);

      // Switching back to Original preserves our earlier Fragment Picker edit ('Alpha beta first sentence.').
      await tester.tap(find.byKey(const Key('quote-audio-original')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('quote-audio-preview')));
      await tester.pump(const Duration(milliseconds: 350));
      await settle(tester);
      expect(recorder.resolvedTexts.last, 'Alpha beta first sentence.');
      await tester.tap(find.byKey(const Key('quote-audio-preview')));
      await settle(tester);

      // Close Share sheet -> enable Bilingual -> verify Fragment Picker renders both language chips cleanly.
      await tester.tapAt(const Offset(200, 60));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      await tester.tap(find.byKey(const Key('quote-open-style')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      await tester.tap(find.byKey(const Key('quote-bilingual-switch')));
      await settle(tester);
      await tester.tapAt(const Offset(200, 60));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      await tester.tap(find.byKey(const Key('quote-open-fragment')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(find.byKey(const Key('fragment-lang-translation')), findsOneWidget);
      expect(find.byKey(const Key('fragment-lang-original')), findsOneWidget);
      await tester.tap(find.byKey(const Key('fragment-lang-original')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('quote-fragment-done')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Overflow in 1:1 blocks MP4 & PNG exports while keeping OGG & Markdown enabled', (tester) async {
      final p = await pumpPrototype(tester, size: phone412, textScale: 1.0, locale: 'en');
      final longSentence = '${'A long memorable clause ' * 35}ending here.';
      final longText = longSentence.substring(0, 820);
      final book = Book(
        id: 'kapitanskaya',
        title: 'Very Long Novel Title',
        author: 'Some Author',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: [Block(index: 0, kind: BlockKind.paragraph, text: longText)],
        notes: const {},
      );
      p.services.library.setBookViewMode(book.id, ViewMode.original);
      p.services.library.setBookNarrationSource(book.id, NarrationSource.original);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: QuoteBuilderScreen(
            services: p.services,
            book: book,
            initialSpan: QuoteSpan(startBlock: 0, startOffset: 0, endBlock: 0, endOffset: longText.length),
          ),
        ),
      );
      await settle(tester);

      // Force 1:1 Square where 820 chars overflows even at 12 pt -> calm overflow banner appears!
      await tester.tap(find.byKey(const Key('quote-open-style')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      await tester.tap(find.byKey(const Key('quote-aspect-1x1')));
      await settle(tester);
      await tester.tapAt(const Offset(200, 80));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      expect(find.byKey(const Key('quote-overflow-fix')), findsOneWidget);

      await tester.tap(find.byKey(const Key('quote-open-share')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      // MP4 and PNG disabled when overflowing, OGG and Markdown stay enabled.
      expect(tester.widget<FilledButton>(find.byKey(const Key('quote-share-confirm'))).onPressed, isNull);
      await tester.tap(find.byKey(const Key('quote-format-png')));
      await settle(tester);
      expect(tester.widget<FilledButton>(find.byKey(const Key('quote-share-confirm'))).onPressed, isNull);
      await tester.tap(find.byKey(const Key('quote-format-ogg')));
      await settle(tester);
      expect(tester.widget<FilledButton>(find.byKey(const Key('quote-share-confirm'))).onPressed, isNotNull);
      await tester.tap(find.byKey(const Key('quote-format-md')));
      await settle(tester);
      expect(tester.widget<FilledButton>(find.byKey(const Key('quote-share-confirm'))).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    });
  });

  group('Quote card typography', () {
    testWidgets('every text of the exported card uses the interface font; the body keeps the book font and no inherited spacing', (tester) async {
      final p = await pumpPrototype(tester, size: phone412, textScale: 1.0, locale: 'en');
      final longText = '${'A long memorable clause ' * 35}ending here.'.substring(0, 820);
      final book = Book(
        id: 'kapitanskaya',
        title: 'Very Long Novel Title',
        author: 'Some Author',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: [Block(index: 0, kind: BlockKind.paragraph, text: longText)],
        notes: const {},
      );
      p.services.library.setBookViewMode(book.id, ViewMode.original);
      p.services.library.setBookNarrationSource(book.id, NarrationSource.original);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: QuoteBuilderScreen(
            services: p.services,
            book: book,
            initialSpan: QuoteSpan(startBlock: 0, startOffset: 0, endBlock: 0, endOffset: longText.length),
          ),
        ),
      );
      await settle(tester);

      // The square card overflows with this text, so the overflow badge is shown as well.
      await tester.tap(find.byKey(const Key('quote-open-style')));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      await tester.tap(find.byKey(const Key('quote-aspect-1x1')));
      await settle(tester);
      await tester.tapAt(const Offset(200, 80));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(find.byKey(const Key('quote-overflow-fix')), findsOneWidget);

      final card = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_QuoteCardPreview');
      expect(card, findsOneWidget);
      RenderParagraph paragraph(Finder text) => tester.renderObject<RenderParagraph>(
            find.descendant(of: card, matching: find.descendant(of: text, matching: find.byType(RichText))).first,
          );
      final attribution = paragraph(find.text('Some Author · Very Long Novel Title'));
      final watermark = paragraph(find.byKey(const Key('quote-watermark')));
      final badge = paragraph(find.textContaining(' clipped'));
      final body = paragraph(find.text(longText));

      for (final entry in {'attribution': attribution, 'watermark': watermark, 'overflow badge': badge}.entries) {
        expect(entry.value.text.style?.fontFamily, uiFontFamily, reason: entry.key);
      }
      expect(body.text.style?.fontFamily, bookFontFamily);
      // The card resets the inherited Material text style: the body gets no letter spacing from the theme.
      expect(body.text.style?.letterSpacing, isNull);
      expect(tester.takeException(), isNull);
    });

    test('the interface font draws real glyphs where the missing family falls back to the test font', () {
      double width(String? family) {
        final tp = TextPainter(
          text: TextSpan(text: 'iiii · iiii', style: TextStyle(fontFamily: family, fontSize: 12)),
          textDirection: TextDirection.ltr,
        )..layout();
        final w = tp.width;
        tp.dispose();
        return w;
      }

      final fallback = width(null);
      expect(fallback, closeTo('iiii · iiii'.length * 12, 0.5), reason: 'no family means the Ahem test font');
      expect(width(uiFontFamily), lessThan(fallback * 0.6));
    });

    test('stripNoteRefs removes footnote markers and cleans only removal boundaries', () {
      // No noteRef: intentional double spaces, [sic], stress mark, and blank lines stay untouched.
      const untouched = 'Word  [sic]  a\u0301.\n\nNext line.';
      expect(stripNoteRefs(untouched, const []), untouched);
      expect(
        stripNoteRefs(
          untouched,
          const [TextSpanRange(start: 6, end: 11, style: SpanStyle.italic)],
        ),
        untouched,
      );

      // Trailing note on its own line (QA F5: "Кларе.\n[1]").
      expect(
        stripNoteRefs(
          'Кларе.\n[1]',
          const [TextSpanRange(start: 7, end: 10, style: SpanStyle.noteRef, noteId: 'n1')],
        ),
        'Кларе.',
      );

      // Standalone note line between two lines leaves no phantom blank line.
      expect(
        stripNoteRefs(
          'Кларе.\n[1]\nПоезд',
          const [TextSpanRange(start: 7, end: 10, style: SpanStyle.noteRef, noteId: 'n1')],
        ),
        'Кларе.\nПоезд',
      );

      // NBSP + closing guillemet / colon / semicolon.
      expect(
        stripNoteRefs(
          'слово\u00A0[1]\u00A0»',
          const [TextSpanRange(start: 6, end: 9, style: SpanStyle.noteRef, noteId: 'n1')],
        ),
        'слово»',
      );
      expect(
        stripNoteRefs(
          'слово [1]: дальше',
          const [TextSpanRange(start: 6, end: 9, style: SpanStyle.noteRef, noteId: 'n1')],
        ),
        'слово: дальше',
      );
      expect(
        stripNoteRefs(
          'слово\u00A0[1]; дальше',
          const [TextSpanRange(start: 6, end: 9, style: SpanStyle.noteRef, noteId: 'n1')],
        ),
        'слово; дальше',
      );

      // Unsorted and overlapping noteRef spans produce no RangeError or duplicates.
      expect(
        stripNoteRefs(
          'Alpha [12]  beta.',
          const [
            TextSpanRange(start: 7, end: 10, style: SpanStyle.noteRef, noteId: 'n2'),
            TextSpanRange(start: 6, end: 9, style: SpanStyle.noteRef, noteId: 'n1'),
            TextSpanRange(start: -5, end: 0, style: SpanStyle.noteRef, noteId: 'bad'),
          ],
        ),
        'Alpha beta.',
      );
    });

    test('extractQuoteText strips noteRefs with rebased subSpans and keeps clampedSpan in Block.text offsets', () {
      const text = 'Intro Кларе.\n[1]\nПоезд ушёл.';
      final noteStart = text.indexOf('[1]');
      final sliceStart = text.indexOf('Кларе.');
      final book = Book(
        id: 'note-book',
        title: 'Book',
        author: 'A',
        language: 'ru',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: [
          Block(
            index: 0,
            kind: BlockKind.paragraph,
            text: text,
            spans: [TextSpanRange(start: noteStart, end: noteStart + 3, style: SpanStyle.noteRef, noteId: 'n1')],
          ),
        ],
        notes: const {},
      );

      final extracted = extractQuoteText(
        book,
        QuoteSpan(startBlock: 0, startOffset: sliceStart, endBlock: 0, endOffset: text.length),
      );
      expect(extracted.displayText, 'Кларе.\nПоезд ушёл.');
      expect(extracted.clampedSpan.startOffset, sliceStart);
      expect(extracted.clampedSpan.endOffset, text.length);

      // Selecting only a noteRef returns empty displayText and valid non-inverted clampedSpan.
      final onlyNote = extractQuoteText(
        book,
        QuoteSpan(startBlock: 0, startOffset: noteStart, endBlock: 0, endOffset: noteStart + 3),
      );
      expect(onlyNote.displayText, isEmpty);
      expect(onlyNote.clampedSpan.endOffset, greaterThanOrEqualTo(onlyNote.clampedSpan.startOffset));
    });
  });
}
