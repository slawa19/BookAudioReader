import 'dart:io';

import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/file_recap_store.dart';
import 'package:audiobook_reader/translation/file_store.dart';
import 'package:audiobook_reader/translation/memory.dart';
import 'package:audiobook_reader/translation/recap.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
