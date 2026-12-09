import 'package:audiobook_reader/book/bidi.dart';
import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/reader/book_page.dart';
import 'package:audiobook_reader/reader/page_style.dart';
import 'package:audiobook_reader/reader/pagination.dart';
import 'package:audiobook_reader/screens/l10n/app_localizations.dart';
import 'package:audiobook_reader/screens/quote_builder_screen.dart';
import 'package:audiobook_reader/screens/reader_screen.dart';
import 'package:audiobook_reader/screens/services.dart';
import 'package:audiobook_reader/translation/coordinator.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/quotes.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:audiobook_reader/tts/sentences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/harness.dart';
import 'support/playback_harness.dart';

void main() {
  group('Spec 006 Stage 3', () {
    test('R14b: UAX #9 paragraph direction, neutral inheritance, and grapheme boundary safety', () {
      expect(detectFirstStrongDirection('1950! — ...'), isNull);
      expect(detectTextDirection('1950! مرحبا بالعالم'), BookTextDirection.rtl);
      expect(detectTextDirection('\u200FJohn'), BookTextDirection.rtl);
      expect(detectTextDirection('\u200Eمرحبا'), BookTextDirection.ltr);
      // Hebrew + Presentation Forms + Supplemental Adlam (U+1E900)
      expect(detectTextDirection('שלום עולם'), BookTextDirection.rtl);
      expect(detectTextDirection('\uFE8D\uFEDF\uFEAE'), BookTextDirection.rtl);
      expect(detectTextDirection('𞤀𞤁𞤂'), BookTextDirection.rtl);

      // Neutral-only paragraph inherits dominant/neighbor RTL direction instead of defaulting LTR.
      final dirs = resolveParagraphDirections(const [
        '1950.',
        'مرحبا بكم في هذا الفصل الطويل جدا.',
        '2026!',
        'هذا النص عربي بالكامل.',
      ]);
      expect(dirs, const [
        BookTextDirection.rtl,
        BookTextDirection.rtl,
        BookTextDirection.rtl,
        BookTextDirection.rtl,
      ]);

      // Combining acute & ZWJ emoji & surrogate pairs are never split.
      const nfd = 'caf\u0065\u0301'; // e at 3, \u0301 at 4
      expect(clampToGraphemeBoundary(nfd, 4, roundDown: true), 3);
      expect(clampToGraphemeBoundary(nfd, 4, roundDown: false), 5);

      const zwjEmoji = 'A👨\u200D👩\u200D👧Z';
      final inner = zwjEmoji.indexOf('\u200D');
      expect(clampToGraphemeBoundary(zwjEmoji, inner, roundDown: true), 1);
      expect(clampToGraphemeBoundary(zwjEmoji, inner, roundDown: false), zwjEmoji.length - 1);
    });

    test('R14b: universal sentence boundaries and script-class word segmentation across scripts', () {
      // Japanese no-space 。！？
      const ja = '今日は晴れ。明日は雨！それで「大丈夫？」次へ進む。';
      final jaStarts = sentenceStarts(ja);
      expect(jaStarts, hasLength(4));
      expect(ja.substring(jaStarts[1], jaStarts[2]), '明日は雨！');
      expect(sentenceRangeAt(ja, jaStarts[1] + 1).start, jaStarts[1]);

      // Arabic ؟ (with & without space) and Devanagari ।॥
      const ar = 'هل أنت بخير؟نعم أنا بخير.';
      expect(sentenceStarts(ar).length, 2);
      const hi = 'यह पहला वाक्य है।दूसरा वाक्य यहाँ है॥तीसरा।';
      expect(sentenceStarts(hi).length, 3);

      // Preserve Russian initials & dialogue rules.
      const ru = 'В г. Москве жил А. С. Пушкин. «— Стой! — крикнул он».';
      expect(sentenceStarts(ru), [0, ru.indexOf('«')]);

      // Script-class wordRangeAt: long spaced words stay whole; spaceless runs segment cleanly without whole-sentence grabs.
      const de = 'Eine Wahrscheinlichkeit bleibt.';
      final deWord = wordRangeAt(de, de.indexOf('schein'));
      expect(de.substring(deWord.start, deWord.end), 'Wahrscheinlichkeit');

      const jaLine = '今日は天気です';
      final w0 = wordRangeAt(jaLine, 1); // inside 今日 (Han)
      expect(jaLine.substring(w0.start, w0.end), '今日');
      final w1 = wordRangeAt(jaLine, 3); // inside 天気 (Han)
      expect(jaLine.substring(w1.start, w1.end), '天気');

      const longHan = '東京都千代田区千代田一丁目';
      final wHan = wordRangeAt(longHan, 5);
      expect(wHan.end - wHan.start, lessThan(longHan.length));
      expect(wHan.end - wHan.start, 3);
    });

    test('R14 & R14b: Bilingual side-qualified pagination and paragraph-level RTL continuation', () async {
      final style = PageStyle(fontSize: 16, lineHeight: 24, textScaler: TextScaler.noScaling);
      const column = Size(240, 260);
      final origLong = '${'Original English sentence that spans multiple lines cleanly. ' * 16}TAIL.';
      final transShort = 'Краткий перевод.';
      final book = Book(
        id: 'bidi-bilingual',
        title: 'Title',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 2)],
        blocks: [
          Block(index: 0, kind: BlockKind.paragraph, text: origLong),
          const Block(
            index: 1,
            kind: BlockKind.paragraph,
            text: 'كانت السماء صافية جداً في تلك الليلة الطويلة والنجوم تتلألأ فوق المدينة القديمة. '
                'John أجاب بهدوء ثم واصل السير في الطريق الطويل نحو النهر الكبير دون أن يلتفت إلى الوراء أبداً.',
          ),
        ],
        notes: const {},
      );
      final translated = {
        0: Block(index: 0, kind: BlockKind.paragraph, text: transShort),
        1: book.blocks[1],
      };

      final pagination = ChapterPagination();
      pagination.start(
        book: book,
        style: style,
        column: column,
        block: 0,
        offset: 0,
        translatedBlocks: translated,
        bilingual: true,
      );
      while (!pagination.isComplete) {
        pagination.advancePage();
      }
      expect(pagination.pages.length, greaterThanOrEqualTo(3));

      // Voice following Original (secondary: true) must track Page 0 -> Page 1+ across long secondary block.
      final tailOffset = origLong.length - 5;
      final pageOfOrigTail = pagination.findPage(0, tailOffset, secondary: true);
      final pageOfTrans = pagination.findPage(0, 0, secondary: false);
      expect(pageOfOrigTail, isNotNull);
      expect(pageOfTrans, isNotNull);
      expect(pageOfOrigTail!, greaterThan(0));
      expect(pageOfTrans!, greaterThanOrEqualTo(pageOfOrigTail));

      // Block 1 RTL paragraph continues across line wrap/pages keeping TextDirection.rtl even on fragments with "John".
      final block1Frags = [
        for (final p in pagination.pages)
          for (final f in p.fragments)
            if (f.block == 1 && !f.secondary) f,
      ];
      expect(block1Frags, isNotEmpty);
      expect(block1Frags.every((f) => f.textDirection == TextDirection.rtl), isTrue);
      pagination.dispose();
    });

    test('R15: BookPage hitTestPage and textOffsetAt distinguish secondary (Original) from primary (Translation)', () {
      final style = PageStyle(fontSize: 16, lineHeight: 24, textScaler: TextScaler.noScaling);
      const column = Size(260, 420);
      final book = Book(
        id: 'hit-bilingual',
        title: 'Title',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: const [
          Block(index: 0, kind: BlockKind.paragraph, text: 'Original source paragraph with clickable words.'),
        ],
        notes: const {},
      );
      final translated = {
        0: const Block(index: 0, kind: BlockKind.paragraph, text: 'Переведённый абзац на другой стороне.'),
      };
      final pagination = ChapterPagination();
      pagination.start(
        book: book,
        style: style,
        column: column,
        block: 0,
        offset: 0,
        translatedBlocks: translated,
        bilingual: true,
      );
      while (!pagination.isComplete) {
        pagination.advancePage();
      }
      final page = pagination.pages.single;
      final secFrag = page.fragments.firstWhere((f) => f.secondary);
      final primFrag = page.fragments.firstWhere((f) => !f.secondary);

      final secPoint = Offset(40, secFrag.top + secFrag.height / 2);
      final primPoint = Offset(40, primFrag.top + primFrag.height / 2);

      final hitSec = hitTestPage(
        book: book,
        page: page,
        style: style,
        columnWidth: column.width,
        p: secPoint,
        translatedBlocks: translated,
      );
      final hitPrim = hitTestPage(
        book: book,
        page: page,
        style: style,
        columnWidth: column.width,
        p: primPoint,
        translatedBlocks: translated,
      );
      expect(hitSec.secondary, isTrue);
      expect(hitPrim.secondary, isFalse);

      final offSec = textOffsetAt(
        book: book,
        page: page,
        style: style,
        columnWidth: column.width,
        p: secPoint,
        translatedBlocks: translated,
        preferSecondary: true,
      );
      expect(offSec, isNotNull);
      expect(offSec!.secondary, isTrue);
      expect(offSec.block, 0);

      final anchors = selectionHandleAnchors(
        book: book,
        page: page,
        style: style,
        columnWidth: column.width,
        selection: (startBlock: 0, startOffset: 0, endBlock: 0, endOffset: 8, secondary: true),
        translatedBlocks: translated,
      );
      expect(anchors, isNotNull);
      expect(anchors!.startTop.dy, lessThan(primFrag.top));
      pagination.dispose();
    });

    testWidgets('R14 & R15: ReaderScreen symmetric Translation <-> Original anchor clamping without block+1 overshoot', (
      tester,
    ) async {
      final p = await pumpPrototype(tester, size: phone412, textScale: 1.0, locale: 'en');
      final longOrig = 'Original sentence one is quite detailed. ' * 90;
      final shortTrans = 'Краткий абзац.';
      final book = Book(
        id: 'kapitanskaya',
        title: 'Title',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 2)],
        blocks: [
          Block(index: 0, kind: BlockKind.paragraph, text: longOrig),
          const Block(index: 1, kind: BlockKind.paragraph, text: 'Second paragraph should NOT be jumped to.'),
        ],
        notes: const {},
      );
      final store = MemoryTranslationStore();
      await store.commitWindow(
        bookId: book.id,
        chapterIndex: 0,
        parserVersion: book.parserVersion,
        targetLang: 'ru',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: {
          0: TranslatedBlock(index: 0, displayText: shortTrans, speechText: shortTrans),
          1: const TranslatedBlock(
            index: 1,
            displayText: 'Второй абзац.',
            speechText: 'Второй абзац.',
          ),
        },
        memory: p.services.translator != null
            ? (await store.loadMemory(book.id, targetLang: 'ru', parserVersion: book.parserVersion))
            : throw StateError('unexpected'),
      );
      final translator = TranslationCoordinator(engine: FakeTranslationEngine(), store: store);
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
        translationLanguage: () => 'ru',
      );
      services.settings.language = 'en';
      services.settings.translationLanguage = 'ru';
      services.library.savePosition(book.id, const ReadingPosition(0, 0));
      services.library.setBookViewMode(book.id, ViewMode.original);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: ReaderScreen(services: services, book: book),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final state = tester.state<ReaderScreenState>(find.byType(ReaderScreen));
      // Jump deep inside block 0 (Page 1+ in Original, offset > shortTrans.length).
      state.goToPosition(const ReadingPosition(0, 2000), user: false);
      for (var i = 0; i < 40 && state.layout.pages[state.page].firstOffset == 0; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(state.layout.pages[state.page].firstBlock, 0);
      expect(state.layout.pages[state.page].firstOffset, greaterThan(0));

      // Switch Original -> Translation: must clamp cleanly to (0, 0), NOT skip to block 1!
      services.library.setBookViewMode(book.id, ViewMode.translation);
      await tester.pump();
      await tester.runAsync(ioSettled);
      await tester.pump(const Duration(milliseconds: 50));
      expect(state.layout.pages[state.page].firstBlock, 0);
      expect(state.layout.pages[state.page].firstOffset, 0);
    });

    testWidgets('R16 & R14b: QuoteBuilderScreen decouples card mode from audio source and renders RTL cleanly', (
      tester,
    ) async {
      final p = await pumpPrototype(tester, size: phone412, textScale: 1.0, locale: 'en');
      final store = MemoryTranslationStore();
      final translator = TranslationCoordinator(engine: FakeTranslationEngine(), store: store);
      addTearDown(translator.dispose);
      final book = Book(
        id: 'kapitanskaya',
        title: 'Title',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: const [
          Block(index: 0, kind: BlockKind.paragraph, text: 'First original. Second original.'),
        ],
        notes: const {},
      );
      await store.commitWindow(
        bookId: book.id,
        chapterIndex: 0,
        parserVersion: book.parserVersion,
        targetLang: 'ar',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {
          0: TranslatedBlock(
            index: 0,
            displayText: 'الجملة الأولى فقط مع ترجمة عربية طويلة جدا.',
            speechText: 'الجملة الأولى فقط مع ترجمة عربية طويلة جدا.',
          ),
        },
        memory: await store.loadMemory(book.id, targetLang: 'ar', parserVersion: book.parserVersion),
      );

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
        quoteAudio: p.quoteAudio,
        quoteExporter: p.services.quoteExporter,
        translationLanguage: () => 'ar',
      );
      services.library.setBookViewMode(book.id, ViewMode.original);
      // Audio source = translation, Card visual mode = original (decoupled R16!)
      services.library.setBookNarrationSource(book.id, NarrationSource.translation);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: QuoteBuilderScreen(
            services: services,
            book: book,
            initialSpan: const QuoteSpan(startBlock: 0, startOffset: 0, endBlock: 0, endOffset: 15),
            targetLang: 'ar',
            spanIsTranslated: false,
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(ioSettled);
      await tester.pump();

      // Visual card stays Original even though audio source is Translation!
      expect(find.text('First original.'), findsOneWidget);
      expect(find.text('الجملة الأولى فقط مع ترجمة عربية طويلة جدا.'), findsNothing);

      // Enable Bilingual in Style sheet -> symmetric whole-block fallback appears with RTL direction!
      await tester.tap(find.byKey(const Key('quote-open-style')));
      await tester.pump(const Duration(milliseconds: 350));
      await settle(tester, animations: false);
      await tester.tap(find.byKey(const Key('quote-bilingual-switch')));
      await tester.pump(const Duration(milliseconds: 350));
      await settle(tester, animations: false);
      await tester.tapAt(const Offset(20, 20));
      await tester.pump(const Duration(milliseconds: 350));
      await settle(tester, animations: false);

      final rtlText = tester.widget<Text>(find.text('الجملة الأولى فقط مع ترجمة عربية طويلة جدا.'));
      expect(rtlText.textDirection, TextDirection.rtl);
    });

    test('Gate 2 [P1/P2]: Hangul Jamo stays single grapheme, Arabic post-ZWJ splits letters, and Bilingual pageOf(secondary: null) + endsBook work', () {
      expect(graphemeClusterStarts('\u1100\u1161'), const [0]);
      expect(graphemeClusterStarts('\u0643\u200D\u0644'), const [0, 2]);

      final book = Book(
        id: 'bi-pageof',
        title: 'Title',
        author: 'A',
        language: 'en',
        chapters: const [Chapter(title: 'C1', level: 1, firstBlock: 0, blockCount: 1)],
        blocks: [
          Block(index: 0, kind: BlockKind.paragraph, text: 'Long original paragraph sentence. ' * 15),
        ],
        notes: const {},
      );
      final translations = {
        0: Block(index: 0, kind: BlockKind.paragraph, text: 'Длинный перевод абзаца книги. ' * 15),
      };
      final pag = ChapterPagination()
        ..start(
          book: book,
          style: PageStyle(fontSize: 16, lineHeight: 27, textScaler: TextScaler.noScaling),
          column: const Size(260, 140),
          block: 0,
          offset: 0,
          throughBook: true,
          translatedBlocks: translations,
          bilingual: true,
        );
      while (!pag.isComplete) {
        pag.advancePage();
      }
      expect(pag.pages.length, greaterThanOrEqualTo(3));
      // secondary: null resolves to the Original side start (Page 0), not jumping ahead to Translation!
      expect(pag.findPage(0, 0, secondary: null), 0);
      // endsBook must be false on intermediate pages where Original half ended on that page.
      expect(pag.endsBook(pag.pages.first), isFalse);
      expect(pag.endsBook(pag.pages.last), isTrue);
    });
  });
}
