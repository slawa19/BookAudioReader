import 'dart:convert';
import 'dart:io';

import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/translation/coordinator.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/file_store.dart';
import 'package:audiobook_reader/translation/gemini_engine.dart';
import 'package:audiobook_reader/translation/memory.dart';
import 'package:audiobook_reader/translation/recap.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Book _sampleBook() {
  return Book(
    id: 'book-1',
    title: 'Innsmouth',
    author: 'Lovecraft',
    language: 'en',
    chapters: const [
      Chapter(title: 'Chapter 1', level: 1, firstBlock: 0, blockCount: 4),
      Chapter(title: 'Chapter 2', level: 1, firstBlock: 4, blockCount: 2),
    ],
    blocks: [
      const Block(index: 0, kind: BlockKind.heading, text: 'Chapter One'),
      Block(index: 1, kind: BlockKind.paragraph, text: 'The Warden entered Innsmouth. ${'Word ' * 280}'),
      Block(index: 2, kind: BlockKind.paragraph, text: 'The Keeper waited by the pier. ${'Line ' * 280}'),
      Block(index: 3, kind: BlockKind.paragraph, text: 'A third window block in chapter one. ${'Text ' * 280}'),
      const Block(index: 4, kind: BlockKind.paragraph, text: 'Chapter two begins here with a footnote1.'),
      const Block(index: 5, kind: BlockKind.paragraph, text: 'Second block of chapter two.'),
    ],
    notes: const {
      'n1': Note(
        id: 'n1',
        blocks: [Block(index: 0, kind: BlockKind.paragraph, text: 'An explanatory footnote.')],
      ),
    },
  );
}

void main() {
  late Directory root;
  late FileTranslationStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('trans-coord-');
    store = FileTranslationStore(root);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('single-flight coalescing, 1-window chapter prefetch, intra-chapter glossary delta, and 0 re-calls on reopen (SC-2)', () async {
    final engine = FakeTranslationEngine(
      onTranslate: (req) {
        final firstId = req.blocks.first.id;
        return TranslationResponse(
          blocks: {for (final b in req.blocks) b.id: 'Перевод(${b.id}): ${b.text}'},
          memoryDelta: firstId == 0
              ? const TranslationMemoryDelta(
                  styleCard: 'Past tense',
                  entities: [EntityEntry(source: 'Innsmouth', target: 'Иннсмут', firstSeenBlock: 0)],
                  terms: [TermEntry(source: 'Warden', target: 'Страж', contrastWith: ['Keeper'], firstSeenBlock: 0)],
                )
              : const TranslationMemoryDelta(),
          usage: const TranslationUsage(inputTokens: 120, outputTokens: 80),
        );
      },
    );
    final usages = <TranslationUsage>[];
    final coord = TranslationCoordinator(
      engine: engine,
      store: store,
      onUsage: (u, _) => usages.add(u),
    );
    final book = _sampleBook();

    final results = await Future.wait([
      coord.ensureBlockTranslated(book, 0, targetLang: 'ru'),
      coord.ensureBlockTranslated(book, 0, targetLang: 'ru'),
    ]);
    // Window 0 returns immediately; window 1 prefetch runs asynchronously off the critical path.
    expect(results[0].blocks.containsKey(0), isTrue);
    await coord.waitForPrefetches();
    final afterPrefetch = await store.loadChapter(book.id, 0, targetLang: 'ru', parserVersion: book.parserVersion);
    expect(afterPrefetch?.blocks.containsKey(2), isTrue); // prefetched window in ch 0
    expect(engine.calls.length, 2); // window 0 + window 1; does not cross into ch 1
    expect(engine.calls[1].request.userPrompt, contains('[CHAPTER GLOSSARY SO FAR]'));
    expect(engine.calls[1].request.userPrompt, contains('Warden => Страж [MUST DIFFER FROM: Keeper]'));
    expect(usages.length, 2);

    // Re-opening with a new coordinator performs 0 translation calls for cached blocks.
    final coord2 = TranslationCoordinator(engine: engine, store: store);
    await coord2.ensureBlockTranslated(book, 0, targetLang: 'ru', prefetchNextWindow: false);
    expect(engine.calls.length, 2);
  });

  test('hung or failing lookahead never blocks active window and yields lane to foreground demand (Spec 006 R5)', () async {
    final book = _sampleBook();
    var callIdx = 0;
    final engine = FakeTranslationEngine(
      manual: true,
      onTranslate: (req) => TranslationResponse(
        blocks: {for (final b in req.blocks) b.id: '[ru] ${b.text}'},
      ),
    );
    final coord = TranslationCoordinator(engine: engine, store: store);

    final w0Future = coord.ensureBlockTranslated(book, 0, targetLang: 'ru');
    while (engine.calls.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    engine.calls[callIdx++].release(); // release window 0

    // ensureBlockTranslated returns BEFORE releasing window 1 (which stays hung!).
    final ch0 = await w0Future;
    expect(ch0.blocks.containsKey(0), isTrue);

    while (engine.calls.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    // call 1 is the hung lookahead prefetch. Foreground request on another chapter/block must not wait for it,
    // and foreground demand on the same lane must preempt the hung prefetch immediately!
    final ch1Future = coord.ensureBlockTranslated(book, 4, targetLang: 'ru', prefetchNextWindow: false);
    while (engine.calls.length < 3) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    engine.calls[2].release();
    final ch1 = await ch1Future;
    expect(ch1.blocks.containsKey(4), isTrue);

    // Release hung prefetch later — it does not crash or re-throw.
    engine.calls[1].release();
    await coord.waitForPrefetches();
  });

  test('validation failure retries once then bisects down to single block, preserving committed half (FR-4)', () async {
    const book = _SingleChBook();
    final engine = FakeTranslationEngine(
      onTranslate: (req) {
        if (req.blocks.length == 2) {
          return const TranslationResponse(blocks: {0: 'Первый блок 2026.', 1: '   '});
        }
        final b = req.blocks.single;
        if (b.id == 0) return const TranslationResponse(blocks: {0: 'Первый блок 2026.'});
        return const TranslationResponse(blocks: {1: '   '});
      },
    );
    final coord = TranslationCoordinator(engine: engine, store: store);

    await expectLater(
      coord.ensureBlockTranslated(book.value, 0, targetLang: 'ru', prefetchNextWindow: false),
      throwsA(
        isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.validationExhausted),
      ),
    );
    expect(engine.calls.length, 5);

    final saved = await store.loadChapter(book.value.id, 0, targetLang: 'ru', parserVersion: book.value.parserVersion);
    expect(saved?.blocks[0]?.displayText, 'Первый блок 2026.');
    expect(saved?.blocks.containsKey(1), isFalse);
  });

  test('transient retry budget exhausts at 30 failures or 15 min active time and scrubs secret key', () async {
    var clockNow = DateTime(2026, 12, 8, 12, 0);
    final engine = FakeTranslationEngine();
    for (var i = 0; i < 30; i++) {
      engine.enqueueError(
        TemporaryTranslationError('Failed with secret-key-123 attempt $i', statusCode: 503),
      );
    }
    final coord = TranslationCoordinator(
      engine: engine,
      store: store,
      redactSecret: (m) => m.replaceAll('secret-key-123', '[REDACTED]'),
      now: () => clockNow,
      wait: (d) async => clockNow = clockNow.add(d),
    );
    final book = _oneBlockBook('retry-30');

    await expectLater(
      coord.ensureBlockTranslated(book, 0, targetLang: 'ru', prefetchNextWindow: false),
      throwsA(
        isA<TranslationError>()
            .having((e) => e.message, 'message', isNot(contains('secret-key-123')))
            .having((e) => e.message, 'message', contains('[REDACTED]')),
      ),
    );
    expect(engine.calls.length, 30);

    var clock2 = DateTime(2026, 12, 8, 13, 0);
    final slowEngine = FakeTranslationEngine();
    for (var i = 0; i < 20; i++) {
      slowEngine.enqueueCallback((req) {
        clock2 = clock2.add(const Duration(seconds: 80));
        throw const TemporaryTranslationError('Slow timeout', reason: TranslationErrorReason.timeout);
      });
    }
    final coord2 = TranslationCoordinator(
      engine: slowEngine,
      store: store,
      now: () => clock2,
      wait: (d) async => clock2 = clock2.add(d),
    );
    await expectLater(
      coord2.ensureBlockTranslated(_oneBlockBook('retry-15m'), 0, targetLang: 'ru', prefetchNextWindow: false),
      throwsA(isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.timeout)),
    );
    expect(slowEngine.calls.length, lessThan(30));
  });

  test('permanent SAFETY error stops immediately without retries', () async {
    final engine = FakeTranslationEngine()
      ..enqueueError(const TranslationError('Blocked by safety', reason: TranslationErrorReason.safety));
    final coord = TranslationCoordinator(engine: engine, store: store);
    await expectLater(
      coord.ensureBlockTranslated(_oneBlockBook('safety-book'), 0, targetLang: 'ru', prefetchNextWindow: false),
      throwsA(isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.safety)),
    );
    expect(engine.calls.length, 1);
  });

  test('deleteBook cancels in-flight work and prevents late response from recreating deleted folder', () async {
    final engine = FakeTranslationEngine(manual: true);
    final coord = TranslationCoordinator(engine: engine, store: store);
    final book = _oneBlockBook('del-book');

    final future = coord.ensureBlockTranslated(book, 0, targetLang: 'ru', prefetchNextWindow: false);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(engine.calls.length, 1);

    await coord.deleteBook(book.id);
    // Settling happens IMMEDIATELY on cancel/delete even BEFORE the orphaned transport future completes.
    await expectLater(
      future,
      throwsA(isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.cancelled)),
    );
    engine.calls.single.release();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(Directory('${root.path}/books/${book.id}/translations').existsSync(), isFalse);
  });

  test('cancelBook wakes backoff sleep immediately and frees queue for new target language; note lane is independent (R6)', () async {
    final stuckEngine = FakeTranslationEngine(manual: true);
    final coord = TranslationCoordinator(engine: stuckEngine, store: store);
    final book = _sampleBook();

    final plFuture = coord.ensureBlockTranslated(book, 0, targetLang: 'pl', prefetchNextWindow: false);
    while (stuckEngine.calls.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    // Also queue a note translation concurrently: it runs outside the chapter serialization queue!
    final noteFuture = coord.translateNote(book, 'n1', targetLang: 'de');
    while (stuckEngine.calls.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    stuckEngine.calls[1].release();
    final note = await noteFuture;
    expect(note.blocks.single.displayText, contains('[de]'));

    // Cancel pl while stuckEngine.calls[0] is still hung, and verify pl settles immediately.
    coord.cancelBook(book.id);
    await expectLater(
      plFuture,
      throwsA(isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.cancelled)),
    );
    stuckEngine.calls[0].release();
  });

  test('GeminiTranslationEngine maps PROHIBITED_CONTENT to safety and MAX_TOKENS triggers coordinator bisection (R3)', () async {
    var calls = 0;
    final client = MockClient((req) async {
      calls++;
      final decoded = jsonDecode(req.body) as Map<String, Object?>;
      final promptText = (((decoded['contents']! as List).first as Map)['parts']! as List).first['text'] as String;
      if (calls <= 2) {
        return http.Response.bytes(
          utf8.encode(jsonEncode({'candidates': [{'finishReason': 'MAX_TOKENS'}]})),
          200,
        );
      }
      final ids = RegExp(r'"id":(\d+)').allMatches(promptText).map((m) => int.parse(m.group(1)!)).toList();
      return http.Response.bytes(
        utf8.encode(jsonEncode({
          'candidates': [
            {
              'finishReason': 'STOP',
              'content': {
                'parts': [
                  {
                    'text': jsonEncode({
                      'blocks': [
                        for (final id in ids) {'id': id, 'text': 'Split block $id.'},
                      ],
                      'memoryDelta': <String, Object?>{},
                    }),
                  },
                ],
              },
            },
          ],
        })),
        200,
      );
    });
    final coord = TranslationCoordinator(
      engine: GeminiTranslationEngine(apiKey: 'k', transport: client),
      store: store,
    );
    final res = await coord.ensureBlockTranslated(_SingleChBook().value, 0, targetLang: 'ru', prefetchNextWindow: false);
    expect(res.blocks.keys, containsAll([0, 1]));
    expect(calls, 4); // 2 attempts at size-2 hit MAX_TOKENS -> bisected into 2 size-1 calls!

    final prohibitedClient = MockClient((_) async => http.Response.bytes(
          utf8.encode(jsonEncode({'candidates': [{'finishReason': 'PROHIBITED_CONTENT'}]})),
          200,
        ));
    await expectLater(
      GeminiTranslationEngine(apiKey: 'k', transport: prohibitedClient).translateWindow(
        const TranslationWindowRequest(
          sourceLang: 'en',
          targetLang: 'ru',
          systemInstruction: 's',
          userPrompt: 'u',
          blocks: [TranslationBlockInput(id: 0, text: 'x')],
        ),
      ),
      throwsA(isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.safety)),
    );
  });

  test('lazy footnote translation caches per (bookId, parserVersion, targetLang, noteId) and retranslateChapter refreshes', () async {
    final engine = FakeTranslationEngine();
    final coord = TranslationCoordinator(engine: engine, store: store);
    final book = _sampleBook();

    final n1 = await coord.translateNote(book, 'n1', targetLang: 'ru');
    expect(n1.blocks.single.displayText, contains('[ru]'));
    expect(engine.calls.length, 1);

    // Second tap hits cache (0 network calls).
    final n1Cached = await coord.translateNote(book, 'n1', targetLang: 'ru');
    expect(n1Cached.blocks.single.displayText, n1.blocks.single.displayText);
    expect(engine.calls.length, 1);

    // Explicit translateChapterAhead + retranslateChapter on chapter 1.
    final ch1 = await coord.translateChapterAhead(book, 1, targetLang: 'ru');
    expect(ch1.blocks.keys, containsAll([4, 5]));
    final callsAfterAhead = engine.calls.length;

    await coord.retranslateChapter(book, 1, targetLang: 'ru');
    expect(engine.calls.length, greaterThan(callsAfterAhead));
  });

  test('GeminiTranslationEngine rejects duplicate response block IDs before validation', () async {
    final client = MockClient((_) async {
      final body = jsonEncode({
        'candidates': [
          {
            'finishReason': 'STOP',
            'content': {
              'parts': [
                {
                  'text': jsonEncode({
                    'blocks': [
                      {'id': 0, 'text': 'Dropped first text'},
                      {'id': 0, 'text': 'Duplicate zero'},
                      {'id': 1, 'text': 'Valid one'},
                    ],
                    'memoryDelta': <String, Object?>{},
                  }),
                },
              ],
            },
          },
        ],
      });
      return http.Response.bytes(utf8.encode(body), 200);
    });
    final engine = GeminiTranslationEngine(apiKey: 'k', transport: client);
    await expectLater(
      engine.translateWindow(
        const TranslationWindowRequest(
          sourceLang: 'en',
          targetLang: 'ru',
          systemInstruction: 'sys',
          userPrompt: 'usr',
          blocks: [
            TranslationBlockInput(id: 0, text: 'Zero'),
            TranslationBlockInput(id: 1, text: 'One'),
          ],
        ),
      ),
      throwsA(isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.invalidResponse)),
    );
  });

  test('memory additions stamp conservative window end block so block 0 recap never leaks block 2 entities', () async {
    final engine = FakeTranslationEngine(
      onTranslate: (req) => TranslationResponse(
        blocks: {for (final b in req.blocks) b.id: '[ru] ${b.text}'},
        memoryDelta: const TranslationMemoryDelta(
          entities: [EntityEntry(source: 'Keeper', target: 'Хранитель', firstSeenBlock: 0)],
        ),
      ),
    );
    final coord = TranslationCoordinator(engine: engine, store: store);
    final book = _sampleBook();

    await coord.ensureBlockTranslated(book, 0, targetLang: 'ru', prefetchNextWindow: false);
    final mem = await store.loadMemory(book.id, targetLang: 'ru', parserVersion: book.parserVersion);
    expect(mem.entities, isNotEmpty);
    final filteredAt0 = filterMemoryUpTo(mem, 0);
    expect(filteredAt0.entities, isEmpty);
    final filteredAt2 = filterMemoryUpTo(mem, 2);
    expect(filteredAt2.entities, isNotEmpty);
  });

  test('restoreBook re-enables translation after same-session deleteBook and reimport', () async {
    final engine = FakeTranslationEngine();
    final coord = TranslationCoordinator(engine: engine, store: store);
    final book = _oneBlockBook('reimport-book');

    await coord.deleteBook(book.id);
    await expectLater(
      coord.ensureBlockTranslated(book, 0, targetLang: 'ru', prefetchNextWindow: false),
      throwsA(isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.cancelled)),
    );

    coord.restoreBook(book.id);
    final ch = await coord.ensureBlockTranslated(book, 0, targetLang: 'ru', prefetchNextWindow: false);
    expect(ch.blocks.containsKey(0), isTrue);
  });

  test('FileTranslationStore deleteBook serializes against commitWindow without recreating folder', () async {
    final book = _oneBlockBook('race-del');
    await Future.wait([
      store.commitWindow(
        bookId: book.id,
        chapterIndex: 0,
        parserVersion: 1,
        targetLang: 'ru',
        translatorVersion: 1,
        model: 'm',
        newBlocks: const {
          0: TranslatedBlock(index: 0, displayText: 'Привет.', speechText: 'Привет.'),
        },
        memory: TranslationMemory(),
      ),
      store.deleteBook(book.id),
    ]);
    expect(Directory('${root.path}/books/${book.id}/translations').existsSync(), isFalse);
  });
}

Book _oneBlockBook(String id) => Book(
  id: id,
  title: 'Short',
  author: 'A',
  language: 'en',
  chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 1)],
  blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'Short paragraph.')],
  notes: const {},
);

class _SingleChBook {
  const _SingleChBook();
  Book get value => Book(
    id: 'bisect-book',
    title: 'Bisect',
    author: 'Author',
    language: 'en',
    chapters: const [Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 2)],
    blocks: const [
      Block(index: 0, kind: BlockKind.paragraph, text: 'First normal block with 2026.'),
      Block(index: 1, kind: BlockKind.paragraph, text: 'Second block with 1999.'),
    ],
    notes: const {},
  );
}
