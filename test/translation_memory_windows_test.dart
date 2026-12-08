import 'dart:io';

import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/file_store.dart';
import 'package:audiobook_reader/translation/memory.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:audiobook_reader/translation/windows.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TranslationMemory canonical rules and prompt subsetting (FR-3)', () {
    test('first-seen-wins preserves canonical targets while merging aliases and contrasts', () {
      final memory = TranslationMemory();
      final added1 = memory.merge(
        const TranslationMemoryDelta(
          styleCard: 'Past tense, formal вы',
          entities: [
            EntityEntry(source: 'Innsmouth', target: 'Иннсмут', aliases: ['Port'], firstSeenBlock: 0),
          ],
          terms: [
            TermEntry(source: 'Warden', target: 'Страж', contrastWith: ['Keeper'], firstSeenBlock: 0),
          ],
          actionsIdioms: [
            ActionIdiomEntry(source: 'shadow step', target: 'шаг в тень', firstSeenBlock: 0),
          ],
        ),
        firstSeenBlock: 10,
      );
      expect(added1.entities.length, 1);
      expect(memory.entities.single.firstSeenBlock, 10);

      // Subsequent window tries to drift canonical targets; must keep original targets and earliest firstSeenBlock.
      final added2 = memory.merge(
        const TranslationMemoryDelta(
          styleCard: 'Present tense',
          entities: [
            EntityEntry(
              source: 'innsmouth',
              target: 'Инсмаут',
              aliases: ['Harbor Town'],
              genderNote: 'place',
              firstSeenBlock: 50,
            ),
            EntityEntry(source: 'Marsh', target: 'Марш', firstSeenBlock: 50),
          ],
          terms: [
            TermEntry(source: 'warden', target: 'Хранитель', contrastWith: ['Guardian'], firstSeenBlock: 50),
          ],
        ),
        firstSeenBlock: 50,
      );

      expect(memory.styleCard, 'Past tense, formal вы');
      expect(memory.entities.length, 2);
      expect(memory.entities.first.target, 'Иннсмут');
      expect(memory.entities.first.aliases, containsAll(['Port', 'Harbor Town']));
      expect(memory.entities.first.genderNote, 'place');
      expect(memory.entities.first.firstSeenBlock, 10);
      expect(memory.terms.single.target, 'Страж');
      expect(memory.terms.single.contrastWith, containsAll(['Keeper', 'Guardian']));
      expect(added2.entities.single.source, 'Marsh');
    });

    test('prompt subset caps at 120 entries and prioritizes active chapter terms and contrast pairs', () {
      final memory = TranslationMemory(
        entities: [
          for (var i = 0; i < 80; i++)
            EntityEntry(source: 'Char$i', target: 'Перс$i', firstSeenBlock: i),
        ],
        terms: [
          for (var i = 0; i < 60; i++)
            TermEntry(
              source: 'Term$i',
              target: 'Термин$i',
              contrastWith: i == 59 ? const ['OtherTerm'] : const [],
              firstSeenBlock: 100 + i,
            ),
        ],
        actionsIdioms: const [
          ActionIdiomEntry(source: 'rare idiom', target: 'редкая идиома', firstSeenBlock: 300),
        ],
      );

      final subset = memory.selectPromptSubset(chapterText: 'Here appears rare idiom in text.', maxEntries: 120);
      final total = subset.entities.length + subset.terms.length + subset.actionsIdioms.length;
      expect(total, 120);
      expect(subset.actionsIdioms.any((a) => a.source == 'rare idiom'), isTrue);
      expect(subset.terms.any((t) => t.source == 'Term59'), isTrue);
      // Canonical disk store itself remains intact (append-only).
      expect(memory.entities.length + memory.terms.length + memory.actionsIdioms.length, 141);
    });
  });

  group('Chapter-bounded sliding windows & store provenance (FR-1, D5)', () {
    test('windows respect 2500-3500 target, isolate oversized blocks, and never cross chapters', () {
      final book = Book(
        id: 'b1',
        title: 'Test',
        author: 'Author',
        language: 'en',
        chapters: const [
          Chapter(title: 'Ch 1', level: 1, firstBlock: 0, blockCount: 4),
          Chapter(title: 'Ch 2', level: 1, firstBlock: 4, blockCount: 2),
        ],
        blocks: [
          Block(index: 0, kind: BlockKind.paragraph, text: 'a' * 1400),
          Block(index: 1, kind: BlockKind.paragraph, text: 'b' * 1400),
          Block(index: 2, kind: BlockKind.paragraph, text: 'c' * 4000), // > 3500 alone
          Block(index: 3, kind: BlockKind.paragraph, text: 'd' * 500),
          Block(index: 4, kind: BlockKind.paragraph, text: 'e' * 500),
          Block(index: 5, kind: BlockKind.separator, text: '***'), // skipped
        ],
        notes: const {},
      );

      final wCh0 = buildChapterWindows(book, 0);
      expect(wCh0.length, 3);
      expect(wCh0[0].blocks.map((b) => b.index), [0, 1]);
      expect(wCh0[1].blocks.map((b) => b.index), [2]);
      expect(wCh0[2].blocks.map((b) => b.index), [3]);

      final wCh1 = buildChapterWindows(book, 1);
      expect(wCh1.length, 1);
      expect(wCh1[0].blocks.map((b) => b.index), [4]);
    });

    test('store preserves sparse translations across translatorVersion/model changes and invalidates on parserVersion', () async {
      final root = Directory.systemTemp.createTempSync('trans-store-');
      addTearDown(() => root.deleteSync(recursive: true));
      final store = FileTranslationStore(root);
      final mem = TranslationMemory(styleCard: 'Formal');

      await store.commitWindow(
        bookId: 'book1',
        chapterIndex: 0,
        parserVersion: 1,
        targetLang: 'ru',
        translatorVersion: 1,
        model: 'gemini-old',
        newBlocks: const {
          2: TranslatedBlock(index: 2, displayText: 'Два', speechText: 'Два'),
        },
        memory: mem,
      );

      // Same parserVersion + targetLang loads fine even if caller later uses newer translatorVersion/model (D5).
      final loaded = await store.loadChapter('book1', 0, targetLang: 'ru', parserVersion: 1);
      expect(loaded, isNotNull);
      expect(loaded!.blocks[2]?.displayText, 'Два');
      expect(loaded.model, 'gemini-old');

      // Sparse append keeps block 2 while adding block 0.
      await store.commitWindow(
        bookId: 'book1',
        chapterIndex: 0,
        parserVersion: 1,
        targetLang: 'ru',
        translatorVersion: 2,
        model: 'gemini-new',
        newBlocks: const {
          0: TranslatedBlock(index: 0, displayText: 'Ноль', speechText: 'Ноль'),
        },
        memory: mem,
      );
      final merged = await store.loadChapter('book1', 0, targetLang: 'ru', parserVersion: 1);
      expect(merged!.blocks.keys.toList()..sort(), [0, 2]);

      // Structural parserVersion change invalidates cached translation cleanly.
      final staleParser = await store.loadChapter('book1', 0, targetLang: 'ru', parserVersion: 2);
      expect(staleParser, isNull);
    });
  });
}
