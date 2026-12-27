import 'dart:convert';
import 'dart:io';

import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/file_recap_store.dart';
import 'package:audiobook_reader/translation/file_store.dart';
import 'package:audiobook_reader/translation/memory.dart';
import 'package:audiobook_reader/translation/recap.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Book _recapBook({int parserVersion = 1}) => Book(
  id: 'recap-book',
  title: 'Mystery Manor',
  author: 'Author',
  language: 'en',
  parserVersion: parserVersion,
  chapters: const [
    Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 2),
    Chapter(title: 'Ch 2', level: 1, firstBlock: 2, blockCount: 2),
    Chapter(title: 'Ch 3', level: 1, firstBlock: 4, blockCount: 2),
  ],
  blocks: const [
    Block(index: 0, kind: BlockKind.paragraph, text: 'Alice found a brass key in the hall.'),
    Block(index: 1, kind: BlockKind.paragraph, text: 'The clock struck midnight.'),
    Block(index: 2, kind: BlockKind.paragraph, text: 'Bob opened the cellar door.'),
    Block(index: 3, kind: BlockKind.paragraph, text: 'A secret staircase went down.'),
    Block(index: 4, kind: BlockKind.paragraph, text: 'FUTURE_SPOILER_ALPHA was written on the wall.'),
    Block(index: 5, kind: BlockKind.paragraph, text: 'FUTURE_SPOILER_OMEGA ended chapter three.'),
  ],
  notes: const {},
);

void main() {
  late Directory root;
  late FileTranslationStore translationStore;
  late FileRecapStore recapStore;

  setUp(() {
    root = Directory.systemTemp.createTempSync('recap-test-');
    translationStore = FileTranslationStore(root);
    recapStore = FileRecapStore(root);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('FR-6 / SC-4: enforces strict endBlock, live prefix non-persistence, firstSeenBlock filter, and rewind safety', () async {
    final memory = TranslationMemory(
      entities: const [
        EntityEntry(source: 'Alice', target: 'Алиса', firstSeenBlock: 0),
        EntityEntry(source: 'Bob', target: 'Боб', firstSeenBlock: 2),
        EntityEntry(source: 'FutureVillain', target: 'ЗлодейБудущего', firstSeenBlock: 5),
      ],
    );
    await translationStore.commitWindow(
      bookId: 'recap-book',
      chapterIndex: 0,
      parserVersion: 1,
      targetLang: 'ru',
      translatorVersion: 1,
      model: 'gemini-3.1-flash-lite-preview',
      newBlocks: const {
        0: TranslatedBlock(index: 0, displayText: 'Алиса нашла латунный ключ.', speechText: 'Алиса нашла латунный ключ.'),
        1: TranslatedBlock(index: 1, displayText: 'Часы пробили полночь.', speechText: 'Часы пробили полночь.'),
      },
      memory: memory,
    );

    final engine = FakeRecapEngine();
    final coordinator = RecapCoordinator(engine: engine, store: recapStore);
    final book = _recapBook();

    // User reads ahead into block 5 (chapters 0 and 1 completed with endBlock 2 and 4).
    final progress = <(int, int)>[];
    final ahead = await coordinator.recapUpTo(
      book,
      currentBlock: 5,
      targetLang: 'ru',
      preferTranslation: true,
      translationStore: translationStore,
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(progress.first.$2, greaterThanOrEqualTo(2));
    expect(progress.last.$1, progress.last.$2);
    expect(ahead.knownCharacters.map((e) => e.target), containsAll(['Алиса', 'Боб', 'ЗлодейБудущего']));

    // Completed chapters 0 and 1 are persisted with exact exclusive endBlock boundaries; live ch 2 is NOT persisted.
    final persisted = await recapStore.loadRecap('recap-book', targetLang: 'ru', parserVersion: 1);
    expect(persisted, isNotNull);
    expect(persisted!.chapters.keys.toList()..sort(), [0, 1]);
    expect(persisted.chapters[0]!.endBlock, 2);
    expect(persisted.chapters[1]!.endBlock, 4);
    expect(persisted.chapters.containsKey(2), isFalse);

    // Rewind to block 1 (inside Chapter 1, before Ch 1 ends at endBlock 2):
    // Must NOT include Ch 1/Ch 2 text, must NOT use cached Ch 1/Ch 2 summary, and must exclude firstSeenBlock > 1.
    engine.calls.clear();
    final rewound = await coordinator.recapUpTo(
      book,
      currentBlock: 1,
      targetLang: 'ru',
      preferTranslation: true,
      translationStore: translationStore,
    );
    expect(rewound.knownCharacters.map((e) => e.source), ['Alice']);
    expect(rewound.sections.length, 1);
    expect(rewound.sections.single.isLivePrefix, isTrue);

    // Rewind to block 3 (Ch 0 completed endBlock=2 <= 3, Ch 1 live prefix [2..3]):
    // Reuses cached Ch 0 from disk (1 live call for Ch 1 only), and strictly omits Ch 2 spoilers + FutureVillain.
    engine.calls.clear();
    final midCh2 = await coordinator.recapUpTo(
      book,
      currentBlock: 3,
      targetLang: 'ru',
      preferTranslation: true,
      translationStore: translationStore,
    );
    expect(engine.calls.length, 1);
    expect(engine.calls.single.request.isPartialPrefix, isTrue);
    expect(engine.calls.single.request.text, isNot(contains('FUTURE_SPOILER_ALPHA')));
    expect(engine.calls.single.request.memorySubset.entities.map((e) => e.source), hasLength(2));
    expect(engine.calls.single.request.memorySubset.entities.map((e) => e.source), containsAll(['Alice', 'Bob']));
    expect(midCh2.knownCharacters.map((e) => e.source), containsAll(['Alice', 'Bob']));
    expect(midCh2.sections.length, 2);
  });

  test('supports Original mode fallback without translation cache and invalidates on parserVersion', () async {
    final engine = FakeRecapEngine();
    final coordinator = RecapCoordinator(engine: engine, store: recapStore, batchCharTarget: 10);
    final bookV1 = _recapBook(parserVersion: 1);

    final res = await coordinator.recapUpTo(
      bookV1,
      currentBlock: 2,
      targetLang: 'en',
      preferTranslation: false,
    );
    expect(res.sections.length, 2);
    expect(engine.calls.first.request.text, contains('Alice found a brass key'));
    expect(engine.calls.last.request.text, isNot(contains('staircase')));

    // Reparse bumps parserVersion: stale v1 cache must be ignored.
    final bookV2 = _recapBook(parserVersion: 2);
    final loadedV2 = await recapStore.loadRecap('recap-book', targetLang: 'en', parserVersion: bookV2.parserVersion);
    expect(loadedV2, isNull);
  });

  group('Spec 037 F1: recap language resolution & localized subheadings', () {
    test('resolveRecapLanguage uses uiLang in Original mode and translationTargetLang otherwise', () {
      expect(
        resolveRecapLanguage(viewMode: ViewMode.original, uiLang: 'ru', translationTargetLang: 'en'),
        'ru',
      );
      expect(
        resolveRecapLanguage(viewMode: ViewMode.translation, uiLang: 'ru', translationTargetLang: 'en'),
        'en',
      );
      expect(
        resolveRecapLanguage(viewMode: ViewMode.bilingual, uiLang: 'ru', translationTargetLang: 'en'),
        'en',
      );
    });

    test('GeminiRecapEngine sends chapterTitle, requires title+summary, and parses title defensively', () async {
      final capturedBodies = <Map<String, Object?>>[];
      var responsePayload = <String, Object?>{'title': 'Chapter One', 'summary': 'Alice finds a key.'};
      final client = MockClient((req) async {
        capturedBodies.add(jsonDecode(req.body) as Map<String, Object?>);
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': jsonEncode(responsePayload)},
                  ],
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final engine = GeminiRecapEngine(apiKey: 'test-key', transport: client);

      final r1 = await engine.summarize(
        const RecapRequest(
          sourceLang: 'ru',
          targetLang: 'en',
          chapterTitle: 'Глава 1',
          text: 'Алиса нашла ключ.',
          memorySubset: TranslationMemoryDelta(),
          isPartialPrefix: false,
        ),
      );
      expect(r1.title, 'Chapter One');
      expect(r1.summary, 'Alice finds a key.');
      final genCfg = capturedBodies.last['generationConfig']! as Map<String, Object?>;
      final schema = genCfg['responseSchema']! as Map<String, Object?>;
      expect(schema['required'], ['title', 'summary']);
      final userText =
          ((capturedBodies.last['contents']! as List<Object?>).first! as Map<String, Object?>)['parts']! as List<Object?>;
      expect((userText.first! as Map<String, Object?>)['text'], contains('Chapter: "Глава 1"'));

      // Merged range title and missing/non-string/whitespace title values must yield null without throwing.
      for (final badTitle in <Object?>[null, 123, '   ', '']) {
        responsePayload = {
          'title': ?badTitle,
          'summary': 'Merged summary.',
        };
        final rBad = await engine.summarize(
          const RecapRequest(
            sourceLang: 'ru',
            targetLang: 'en',
            chapterTitle: 'Глава 1 – Глава 2',
            text: 'Text',
            memorySubset: TranslationMemoryDelta(),
            isPartialPrefix: false,
          ),
        );
        expect(rBad.title, isNull);
        expect(rBad.summary, 'Merged summary.');
      }

      // Empty chapterTitle is forwarded verbatim.
      responsePayload = {'title': '', 'summary': 'Untitled section.'};
      final rEmpty = await engine.summarize(
        const RecapRequest(
          sourceLang: 'ru',
          targetLang: 'en',
          chapterTitle: '',
          text: 'Text',
          memorySubset: TranslationMemoryDelta(),
          isPartialPrefix: false,
        ),
      );
      expect(rEmpty.title, isNull);
      final emptyUserText =
          ((capturedBodies.last['contents']! as List<Object?>).first! as Map<String, Object?>)['parts']! as List<Object?>;
      expect((emptyUserText.first! as Map<String, Object?>)['text'], contains('Chapter: ""'));
    });

    test('legacy v2 JSON is reused without burning quota when supportsLocalizedTitle is false (Play-safe)', () async {
      final legacyFile = File('${root.path}/books/recap-book/recaps/en.json');
      legacyFile.parent.createSync(recursive: true);
      legacyFile.writeAsStringSync(
        jsonEncode({
          'parserVersion': 1,
          'targetLang': 'en',
          'chapters': {
            '0': {
              'chapterIndex': 0,
              'startChapterIndex': 0,
              'schemaVersion': 2,
              'title': 'Глава 1',
              'parserVersion': 1,
              'targetLang': 'en',
              'model': defaultTranslationModel,
              'endBlock': 2,
              'summary': 'Legacy summary.',
            },
          },
        }),
      );
      final ruBook = Book(
        id: 'recap-book',
        title: 'Book',
        author: 'A',
        language: 'ru',
        parserVersion: 1,
        chapters: const [
          Chapter(title: 'Глава 1', level: 1, firstBlock: 0, blockCount: 2),
          Chapter(title: 'Глава 2', level: 1, firstBlock: 2, blockCount: 2),
        ],
        blocks: const [
          Block(index: 0, kind: BlockKind.heading, text: 'Глава 1'),
          Block(index: 1, kind: BlockKind.paragraph, text: 'Текст один.'),
          Block(index: 2, kind: BlockKind.heading, text: 'Глава 2'),
          Block(index: 3, kind: BlockKind.paragraph, text: 'Текст два.'),
        ],
        notes: const {},
      );

      final loaded = await recapStore.loadRecap('recap-book', targetLang: 'en', parserVersion: 1);
      expect(loaded!.chapters[0]!.localizedTitle, isNull);
      expect(loaded.chapters[0]!.preferTranslation, isNull);

      final engine = FakeRecapEngine();
      final playCoord = RecapCoordinator(engine: engine, store: recapStore, supportsLocalizedTitle: false);
      final res = await playCoord.recapUpTo(
        ruBook,
        currentBlock: 2, // Ch 0 completed, Ch 1 heading only (non-empty live text)
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: true,
        translationStore: translationStore,
      );
      expect(engine.calls, isEmpty);
      expect(res.sections.single.title, 'Глава 1'); // Legacy fallback
      expect(res.sections.single.summary, 'Legacy summary.');

      // Once translationStore gains the heading block, cache hit upgrades title dynamically with 0 calls.
      await translationStore.commitWindow(
        bookId: 'recap-book',
        chapterIndex: 0,
        parserVersion: 1,
        targetLang: 'en',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {
          0: TranslatedBlock(index: 0, displayText: 'Chapter 1', speechText: 'Chapter 1'),
        },
        memory: TranslationMemory(),
      );
      final upgraded = await playCoord.recapUpTo(
        ruBook,
        currentBlock: 2,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: true,
        translationStore: translationStore,
      );
      expect(engine.calls, isEmpty);
      expect(upgraded.sections.single.title, 'Chapter 1');

      // Even with supportsLocalizedTitle: true, presence of translated heading upgrades for $0 with 0 calls.
      final byokCoord = RecapCoordinator(engine: engine, store: recapStore, supportsLocalizedTitle: true);
      final byokUpgraded = await byokCoord.recapUpTo(
        ruBook,
        currentBlock: 2,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: true,
        translationStore: translationStore,
      );
      expect(engine.calls, isEmpty);
      expect(byokUpgraded.sections.single.title, 'Chapter 1');
    });

    test('supportsLocalizedTitle regenerates at most once, persists empty sentinel, and respects baseLang', () async {
      final ruBook = Book(
        id: 'recap-book',
        title: 'Book',
        author: 'A',
        language: 'ru-RU',
        parserVersion: 1,
        chapters: const [
          Chapter(title: 'Глава 1', level: 1, firstBlock: 0, blockCount: 2),
          Chapter(title: 'Глава 2', level: 1, firstBlock: 2, blockCount: 2),
        ],
        blocks: const [
          Block(index: 0, kind: BlockKind.heading, text: 'Глава 1'),
          Block(index: 1, kind: BlockKind.paragraph, text: 'Текст один.'),
          Block(index: 2, kind: BlockKind.heading, text: 'Глава 2'),
          Block(index: 3, kind: BlockKind.paragraph, text: 'Текст два.'),
        ],
        notes: const {},
      );

      // Seed legacy v2 entry without localizedTitle.
      await recapStore.saveChapterSummary(
        'recap-book',
        const CachedChapterSummary(
          chapterIndex: 0,
          parserVersion: 1,
          targetLang: 'ru',
          model: defaultTranslationModel,
          endBlock: 2,
          summary: 'Кратко.',
          title: 'Глава 1',
        ),
      );
      var summaryCounter = 0;
      final engine = FakeRecapEngine(
        onSummarize: (_) => RecapResponse(summary: 'Summary ${++summaryCounter}', title: null),
      );
      final coord = RecapCoordinator(engine: engine, store: recapStore, supportsLocalizedTitle: true);

      // Same baseLang ('ru-RU' == 'ru'): zero regeneration!
      final sameLang = await coord.recapUpTo(
        ruBook,
        currentBlock: 2,
        currentOffset: 0,
        targetLang: 'ru',
        preferTranslation: false,
      );
      expect(engine.calls, isEmpty);
      expect(sameLang.sections.single.summary, 'Кратко.');

      // Cross-language legacy cache with no translationStore heading: regenerates ONCE, persists '' sentinel.
      await recapStore.saveChapterSummary(
        'recap-book',
        const CachedChapterSummary(
          chapterIndex: 0,
          parserVersion: 1,
          targetLang: 'en',
          model: defaultTranslationModel,
          endBlock: 2,
          summary: 'Old EN.',
          title: 'Глава 1',
        ),
      );
      await coord.recapUpTo(
        ruBook,
        currentBlock: 2,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: true,
      );
      expect(engine.calls.length, 1);
      final saved = await recapStore.loadRecap('recap-book', targetLang: 'en', parserVersion: 1);
      expect(saved!.chapters[0]!.localizedTitle, '');
      expect(saved.chapters[0]!.preferTranslation, isTrue);

      // Second open does NOT regenerate again because '' sentinel is persisted!
      engine.calls.clear();
      final second = await coord.recapUpTo(
        ruBook,
        currentBlock: 2,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: true,
      );
      expect(engine.calls, isEmpty);
      expect(second.sections.single.title, 'Глава 1'); // Falls back cleanly

      // Opening with preferTranslation: false does NOT reuse entry written with preferTranslation: true.
      final origRes = await coord.recapUpTo(
        ruBook,
        currentBlock: 2,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: false,
      );
      expect(engine.calls.length, 1);
      expect(origRes.sections.single.summary, 'Summary 2');

      // Switching back Translation -> Original reuses BOTH persisted mode entries with 0 extra engine calls.
      engine.calls.clear();
      final backToTr = await coord.recapUpTo(
        ruBook,
        currentBlock: 2,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: true,
      );
      final backToOrig = await coord.recapUpTo(
        ruBook,
        currentBlock: 2,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: false,
      );
      expect(engine.calls, isEmpty);
      expect(backToTr.sections.single.summary, 'Summary 1');
      expect(backToOrig.sections.single.summary, 'Summary 2');
    });

    test('title priority 1 -> 2 -> 3 and merged batch heading lookup', () async {
      final book = Book(
        id: 'recap-book',
        title: 'Book',
        author: 'A',
        language: 'ru',
        parserVersion: 1,
        chapters: const [
          Chapter(title: 'Глава 1', level: 1, firstBlock: 0, blockCount: 2),
          Chapter(title: 'Глава 2', level: 1, firstBlock: 2, blockCount: 2),
          Chapter(title: 'Глава 3', level: 1, firstBlock: 4, blockCount: 2),
        ],
        blocks: const [
          Block(index: 0, kind: BlockKind.heading, text: 'Глава 1'),
          Block(index: 1, kind: BlockKind.paragraph, text: 'Один.'),
          Block(index: 2, kind: BlockKind.heading, text: 'Глава 2'),
          Block(index: 3, kind: BlockKind.paragraph, text: 'Два.'),
          Block(index: 4, kind: BlockKind.heading, text: 'Глава 3'),
          Block(index: 5, kind: BlockKind.paragraph, text: 'Три.'),
        ],
        notes: const {},
      );
      await translationStore.commitWindow(
        bookId: 'recap-book',
        chapterIndex: 0,
        parserVersion: 1,
        targetLang: 'en',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {0: TranslatedBlock(index: 0, displayText: 'Chapter 1', speechText: 'Chapter 1')},
        memory: TranslationMemory(),
      );
      // Merged batch 0..1 with localizedTitle == '' only resolves priority #2 when BOTH headings exist.
      await recapStore.saveChapterSummary(
        'recap-book',
        const CachedChapterSummary(
          chapterIndex: 1,
          startChapterIndex: 0,
          parserVersion: 1,
          targetLang: 'en',
          model: defaultTranslationModel,
          endBlock: 4,
          title: 'Глава 1 – Глава 2',
          localizedTitle: '',
          preferTranslation: true,
          summary: 'Merged.',
        ),
      );
      final engine = FakeRecapEngine();
      final coord = RecapCoordinator(engine: engine, store: recapStore, supportsLocalizedTitle: true);

      // Missing Ch 2 heading translation -> falls back to priority #3.
      final partial = await coord.recapUpTo(
        book,
        currentBlock: 4,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: true,
        translationStore: translationStore,
      );
      expect(partial.sections.single.title, 'Глава 1 – Глава 2');

      // Add Ch 2 heading -> resolves priority #2 ('Chapter 1 – Chapter 2').
      await translationStore.commitWindow(
        bookId: 'recap-book',
        chapterIndex: 1,
        parserVersion: 1,
        targetLang: 'en',
        translatorVersion: 1,
        model: defaultTranslationModel,
        newBlocks: const {2: TranslatedBlock(index: 2, displayText: 'Chapter 2', speechText: 'Chapter 2')},
        memory: TranslationMemory(),
      );
      final both = await coord.recapUpTo(
        book,
        currentBlock: 4,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: true,
        translationStore: translationStore,
      );
      expect(both.sections.single.title, 'Chapter 1 – Chapter 2');

      // Persisted non-empty localizedTitle always wins (priority #1).
      await recapStore.saveChapterSummary(
        'recap-book',
        const CachedChapterSummary(
          chapterIndex: 1,
          startChapterIndex: 0,
          parserVersion: 1,
          targetLang: 'en',
          model: defaultTranslationModel,
          endBlock: 4,
          title: 'Глава 1 – Глава 2',
          localizedTitle: 'Chapters I–II',
          preferTranslation: true,
          summary: 'Merged.',
        ),
      );
      final prio1 = await coord.recapUpTo(
        book,
        currentBlock: 4,
        currentOffset: 0,
        targetLang: 'en',
        preferTranslation: true,
        translationStore: translationStore,
      );
      expect(prio1.sections.single.title, 'Chapters I–II');
      expect(engine.calls, isEmpty);
    });
  });
}
