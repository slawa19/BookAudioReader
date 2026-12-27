import 'dart:io';
import 'dart:typed_data';

import 'package:audiobook_reader/app/app.dart';
import 'package:audiobook_reader/app/notification_artwork.dart';
import 'package:audiobook_reader/app/theme.dart';
import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/library/settings.dart';
import 'package:audiobook_reader/reader/book_page.dart';
import 'package:audiobook_reader/reader/page_style.dart';
import 'package:audiobook_reader/reader/pagination.dart';
import 'package:audiobook_reader/screens/common.dart';
import 'package:audiobook_reader/screens/l10n/app_localizations.dart';
import 'package:audiobook_reader/screens/quote_fragment_picker.dart';
import 'package:audiobook_reader/screens/reader_screen.dart';
import 'package:audiobook_reader/screens/reader_sheets.dart';
import 'package:audiobook_reader/screens/services.dart';
import 'package:audiobook_reader/screens/toc_screen.dart';
import 'package:audiobook_reader/translation/coordinator.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/quotes.dart';
import 'package:audiobook_reader/translation/recap.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/flows.dart';
import 'support/harness.dart';

AppServices _services(
  Prototype p, {
  TranslationCoordinator? translator,
  RecapCoordinator? recap,
}) => AppServices(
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
  translator: translator,
  recap: recap,
);

Future<void> _show(WidgetTester tester, Widget screen, {String locale = 'en'}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(locale),
      localizationsDelegates: [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: AppLocalizations.supportedLocales,
      home: screen,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  final deadline = tester.binding.clock.now().add(const Duration(seconds: 5));
  while (!ready()) {
    if (tester.binding.clock.now().isAfter(deadline)) fail('Timed out waiting for condition');
    await tester.pump(const Duration(milliseconds: 20));
  }
}

class _FailingTranslationEngine implements TranslationEngine {
  int calls = 0;
  bool shouldFail = true;

  @override
  Future<TranslationResponse> translateWindow(TranslationWindowRequest request, {Duration? timeout}) async {
    calls++;
    if (shouldFail) {
      throw const TranslationError('offline', reason: TranslationErrorReason.network);
    }
    return TranslationResponse(
      blocks: {
        for (final b in request.blocks) b.id: 'TR: ${b.text}',
      },
    );
  }
}

void main() {
  testWidgets('F1: ReaderScreen passes uiLang to Recap in Original mode and sheet shows language caption', (
    tester,
  ) async {
    final p = await pumpPrototype(tester, locale: 'ru');
    p.settings.translationLanguage = 'en';
    final engine = FakeRecapEngine(
      onSummarize: (req) => RecapResponse(
        summary: 'Summary in ${req.targetLang}',
        title: req.isPartialPrefix ? '' : 'Localized ${req.chapterTitle}',
      ),
    );
    final recap = RecapCoordinator(engine: engine, store: MemoryRecapStore(), supportsLocalizedTitle: true);
    final book = Book(
      id: 'f1-book',
      title: 'Тестовая книга',
      author: 'Автор',
      language: 'ru',
      chapters: const [
        Chapter(title: 'Глава 1', level: 1, firstBlock: 0, blockCount: 2),
        Chapter(title: 'Глава 2', level: 1, firstBlock: 2, blockCount: 2),
      ],
      blocks: const [
        Block(index: 0, kind: BlockKind.heading, text: 'Глава 1'),
        Block(index: 1, kind: BlockKind.paragraph, text: 'Первый абзац.'),
        Block(index: 2, kind: BlockKind.heading, text: 'Глава 2'),
        Block(index: 3, kind: BlockKind.paragraph, text: 'Второй абзац.'),
      ],
      notes: const {},
    );
    p.library.savePosition(book.id, const ReadingPosition(2, 0));
    p.library.setBookViewMode(book.id, ViewMode.original);
    await _show(tester, ReaderScreen(services: _services(p, recap: recap), book: book), locale: 'ru');
    await tester.pump(layerSettleTime);
    await tapCenter(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.toc_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('toc-recap-btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('recap-sheet')), findsOneWidget);
    expect(engine.calls, isNotEmpty);
    expect(engine.calls.every((c) => c.request.targetLang == 'ru'), isTrue);
    expect(find.byKey(const Key('recap-language-caption')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('recap-language-caption'))).data, 'Русский');
    expect(find.text('Localized Глава 1'), findsOneWidget);
    expect(find.text('Текущая глава (до места чтения)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('F2: notificationArtwork falls back to placeholder when cover.jpg is missing on disk', () async {
    final root = Directory.systemTemp.createTempSync('artwork-f2-');
    addTearDown(() => root.deleteSync(recursive: true));
    final entry = ShelfEntry(
      id: 'missing-cover-book',
      title: 'Missing Cover',
      author: 'A',
      addedAt: DateTime(2026, 12, 27),
      bookBytes: 0,
      cover: MemoryImage(_emptyBytes),
    );
    final uri = await notificationArtwork(root, entry, lightPalette);
    expect(uri.path, contains('tmp/media-covers/missing-cover-book-light.png'));
    expect(File.fromUri(uri).existsSync(), isTrue);

    final coverFile = File('${root.path}/books/${entry.id}/cover.jpg')
      ..createSync(recursive: true)
      ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xD9]);
    final realUri = await notificationArtwork(root, entry, lightPalette);
    expect(realUri, coverFile.uri);
  });

  testWidgets('F3: TocScreen auto-scrolls to current chapter in a 320-chapter book with wrapped titles', (
    tester,
  ) async {
    final chapters = [
      for (var i = 0; i < 320; i++)
        Chapter(
          title: i % 3 == 0
              ? 'Chapter $i: A deliberately long wrapping heading title that spans multiple lines on narrow screens'
              : 'Chapter $i',
          level: i % 10 == 0 ? 1 : 2,
          firstBlock: i,
          blockCount: 1,
        ),
    ];
    final blocks = [
      for (var i = 0; i < 320; i++) Block(index: i, kind: BlockKind.paragraph, text: 'Body $i.'),
    ];
    final longBook = Book(
      id: 'long-toc',
      title: 'Long Book',
      author: 'A',
      language: 'en',
      chapters: chapters,
      blocks: blocks,
      notes: const {},
    );

    for (final current in [165, 310]) {
      final p = await pumpPrototype(tester, size: phone320, textScale: 1.3, locale: 'en');
      final recap = RecapCoordinator(engine: FakeRecapEngine(), store: MemoryRecapStore());
      await _show(tester, TocScreen(services: _services(p, recap: recap), book: longBook, current: current));
      await tester.pumpAndSettle();

      final target = find.textContaining('Chapter $current');
      expect(target, findsOneWidget, reason: 'chapter $current should be built and scrolled into view');
      final tileBox = tester.getRect(target);
      expect(tileBox.bottom, greaterThan(0), reason: 'chapter $current should not be above viewport');
      expect(tileBox.top, lessThan(640), reason: 'chapter $current should not be below viewport');
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('F4: translation error pill anchors at bottom, wraps fully at 320x640@1.3x, dismisses and retries', (
    tester,
  ) async {
    final p = await pumpPrototype(tester, size: phone320, textScale: 1.3, locale: 'ru');
    final engine = _FailingTranslationEngine();
    final translator = TranslationCoordinator(engine: engine, store: MemoryTranslationStore());
    addTearDown(translator.dispose);
    final book = Book(
      id: 'f4-book',
      title: 'Книга',
      author: 'Автор',
      language: 'en',
      chapters: const [Chapter(title: 'Глава 1. Утренний поезд', level: 1, firstBlock: 0, blockCount: 1)],
      blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Hello world from the morning train.')],
      notes: const {},
    );
    p.settings.translationLanguage = 'ru';
    p.library.setBookViewMode(book.id, ViewMode.translation);
    await _show(tester, ReaderScreen(services: _services(p, translator: translator), book: book), locale: 'ru');

    final pill = find.byKey(const Key('translation-status-pill'));
    final dismiss = find.byKey(const Key('translation-pill-dismiss'));
    await _until(tester, () => pill.evaluate().isNotEmpty && dismiss.evaluate().isNotEmpty);

    // Anchored at the bottom, wraps without ellipsis.
    final pillRectHidden = tester.getRect(pill);
    expect(pillRectHidden.top, greaterThan(320));
    final textWidget = tester.widget<Text>(
      find.descendant(of: pill, matching: find.byType(Text)).first,
    );
    expect(textWidget.maxLines, isNull);
    expect(textWidget.softWrap, isTrue);
    expect(textWidget.overflow, TextOverflow.visible);
    expect(textWidget.data, contains('повторите попытку'));

    // With panels visible, pill sits above the bottom bar.
    await tester.pump(layerSettleTime);
    await tapCenter(tester);
    await tester.pumpAndSettle();
    final pillRectPanels = tester.getRect(pill);
    expect(pillRectPanels.bottom, lessThan(pillRectHidden.bottom));
    expect(tester.takeException(), isNull);

    // Dismiss hides pill without triggering retry.
    final callsBeforeDismiss = engine.calls;
    await tester.tap(dismiss);
    await tester.pumpAndSettle();
    expect(pill, findsNothing);
    expect(engine.calls, callsBeforeDismiss);

    // Switching view mode away and back clears dismissed state and surfaces a fresh error.
    p.library.setBookViewMode(book.id, ViewMode.original);
    await tester.pumpAndSettle();
    p.library.setBookViewMode(book.id, ViewMode.translation);
    await _until(tester, () => pill.evaluate().isNotEmpty && dismiss.evaluate().isNotEmpty);

    // Tapping pill retries and clears pill on success.
    engine.shouldFail = false;
    await tester.tap(find.descendant(of: pill, matching: find.byIcon(Icons.refresh_rounded)));
    await _until(tester, () => pill.evaluate().isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('F4: dismiss button is hidden while translation is in progress', (tester) async {
    final p = await pumpPrototype(tester, size: phone320, textScale: 1.3, locale: 'en');
    final engine = FakeTranslationEngine(manual: true);
    final translator = TranslationCoordinator(engine: engine, store: MemoryTranslationStore());
    addTearDown(translator.dispose);
    final book = Book(
      id: 'f4-loading',
      title: 'Book',
      author: 'A',
      language: 'en',
      chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
      blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Some paragraph text.')],
      notes: const {},
    );
    p.settings.translationLanguage = 'de';
    p.library.setBookViewMode(book.id, ViewMode.translation);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
        supportedLocales: AppLocalizations.supportedLocales,
        home: ReaderScreen(services: _services(p, translator: translator), book: book),
      ),
    );
    await tester.pump();
    final pill = find.byKey(const Key('translation-status-pill'));
    await _until(tester, () => engine.calls.isNotEmpty && pill.evaluate().isNotEmpty);
    expect(find.byKey(const Key('translation-pill-dismiss')), findsNothing);
    engine.calls.single.release();
    await _until(tester, () => pill.evaluate().isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('F6a: BookPage highlightSecondary filters bilingual highlight to active narration side', (tester) async {
    final book = Book(
      id: 'f6a',
      title: 'B',
      author: 'A',
      language: 'en',
      chapters: const [Chapter(title: 'C', level: 1, firstBlock: 0, blockCount: 1)],
      blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Original line')],
      notes: const {},
    );
    const page = BookPageLayout(
      chapter: 0,
      fragments: [
        PageFragment(block: 0, start: 0, end: 13, top: 0, height: 24, secondary: false),
        PageFragment(block: 0, start: 0, end: 13, top: 30, height: 24, secondary: true),
      ],
    );
    const colors = PageColors(
      ink: Colors.black,
      ink2: Colors.grey,
      accent: Colors.blue,
      highlight: Colors.amber,
      rule: Colors.black12,
    );
    Widget wrap(bool? secondary) => Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        width: 300,
        height: 200,
        child: BookPage(
          book: book,
          page: page,
          style: PageStyle(fontSize: 16, lineHeight: 24, textScaler: TextScaler.noScaling),
          colors: colors,
          imageFor: (_) => MemoryImage(_emptyBytes),
          highlightBlocks: const {0},
          highlightSecondary: secondary,
          translatedBlocks: {0: const Block(index: 0, kind: BlockKind.paragraph, text: 'Перевод строки')},
        ),
      ),
    );

    await tester.pumpWidget(wrap(false));
    expect(find.byKey(const ValueKey('hl-0-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('hl-0-0-s')), findsNothing);

    await tester.pumpWidget(wrap(true));
    expect(find.byKey(const ValueKey('hl-0-0')), findsNothing);
    expect(find.byKey(const ValueKey('hl-0-0-s')), findsOneWidget);

    await tester.pumpWidget(wrap(null));
    expect(find.byKey(const ValueKey('hl-0-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('hl-0-0-s')), findsOneWidget);

    // When narration is Original (highlightSecondary: true) and no translation exists for the block,
    // keep the lone original fragment (secondary: false) highlighted instead of hiding it.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 300,
          height: 200,
          child: BookPage(
            book: book,
            page: const BookPageLayout(
              chapter: 0,
              fragments: [PageFragment(block: 0, start: 0, end: 13, top: 0, height: 24, secondary: false)],
            ),
            style: PageStyle(fontSize: 16, lineHeight: 24, textScaler: TextScaler.noScaling),
            colors: colors,
            imageFor: (_) => MemoryImage(_emptyBytes),
            highlightBlocks: const {0},
            highlightSecondary: true,
            translatedBlocks: const {},
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('hl-0-0')), findsOneWidget);
  });

  testWidgets('F6b: translation-target-language ListTile keeps identical height across all 9 target languages and 5 UI locales at 320x640@1.3x', (
    tester,
  ) async {
    final book = Book(
      id: 'f6b',
      title: 'Book',
      author: 'A',
      language: 'en',
      chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
      blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Text')],
      notes: const {},
    );
    for (final uiLocale in ['en', 'ru', 'pl', 'de', 'uk']) {
      double? expectedHeight;
      double? expectedSheetHeight;
      for (final targetLang in ['ru', 'en', 'pl', 'de', 'uk', 'es', 'fr', 'it', 'pt']) {
        final p = await pumpPrototype(tester, size: phone320, textScale: 1.3, locale: uiLocale);
        p.settings.translationLanguage = targetLang;
        await _show(
          tester,
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open-tr'),
                  onPressed: () => showTranslationSheet(
                    context,
                    book: book,
                    chapterIndex: 0,
                    library: p.library,
                    settings: p.settings,
                    resolveTargetLang: (code) => resolveTranslationLanguage(p.settings.translationLanguage, code),
                    translator: p.translator,
                    onNarrationSourceChanged: () {},
                    onTargetLanguageChanged: () {},
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
          locale: uiLocale,
        );
        await tester.tap(find.byKey(const Key('open-tr')));
        await tester.pumpAndSettle();
        final tile = find.byKey(const Key('translation-target-language'));
        final sheet = find.byKey(const Key('translation-sheet'));
        final h = tester.getSize(tile).height;
        final sh = tester.getSize(sheet).height;
        expectedHeight ??= h;
        expectedSheetHeight ??= sh;
        expect(h, equals(expectedHeight), reason: 'tile ui=$uiLocale target=$targetLang');
        expect(sh, equals(expectedSheetHeight), reason: 'sheet ui=$uiLocale target=$targetLang');
        expect(tester.takeException(), isNull, reason: 'ui=$uiLocale target=$targetLang');
        Navigator.of(tester.element(tile)).pop();
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('F6c: QuoteFragmentPickerScreen wraps scroll area with ShaderMask safely at short height', (
    tester,
  ) async {
    final book = Book(
      id: 'f6c',
      title: 'Book',
      author: 'A',
      language: 'en',
      chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
      blocks: const [
        Block(index: 0, kind: BlockKind.paragraph, text: 'First sentence. Second sentence. Third sentence.'),
      ],
      notes: const {},
    );
    await tester.binding.setSurfaceSize(const Size(320, 300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _show(
      tester,
      QuoteFragmentPickerScreen(
        book: book,
        initialPrimarySpan: const QuoteSpan(startBlock: 0, startOffset: 0, endBlock: 0, endOffset: 15),
      ),
    );
    expect(find.byKey(const Key('quote-fragment-scroll-fade')), findsOneWidget);
    expect(tester.widget(find.byKey(const Key('quote-fragment-scroll-fade'))), isA<ShaderMask>());
    expect(tester.takeException(), isNull);
  });
}

// 1x1 transparent PNG bytes.
final Uint8List _emptyBytes = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);
