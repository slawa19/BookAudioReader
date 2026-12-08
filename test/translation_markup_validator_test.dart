import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/markup.dart';
import 'package:audiobook_reader/translation/memory.dart';
import 'package:audiobook_reader/translation/validator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Markup escaping, footnotes, and speech cleanup (FR-2, FR-4)', () {
    test('escapes literal <, >, [[ and restores exact UTF-16 spans and footnotes', () {
      const source = Block(
        index: 4,
        kind: BlockKind.paragraph,
        text: 'Check <tag> & [[array]] and word1',
        spans: [
          TextSpanRange(start: 28, end: 32, style: SpanStyle.italic),
          TextSpanRange(start: 32, end: 33, style: SpanStyle.noteRef, noteId: 'n1'),
        ],
      );
      final encoded = encodeBlockForTranslation(source);
      expect(encoded.encodedText, 'Check &lt;tag&gt; &amp; &#91;&#91;array]] and <i>word</i>[[N_n1]]');
      expect(encoded.footnotes.single.noteId, 'n1');
      expect(encoded.footnotes.single.label, '1');

      final decoded = decodeTranslatedBlock(
        source,
        encoded,
        'Проверь &lt;tag&gt; &amp; &#91;&#91;массив]] и <i>слово</i>[[N_n1]]',
      );
      expect(decoded.displayText, 'Проверь <tag> & [[массив]] и слово1');
      expect(decoded.spans.length, 2);
      final italic = decoded.spans.firstWhere((s) => s.style == SpanStyle.italic);
      expect(decoded.displayText.substring(italic.start, italic.end), 'слово');
      final note = decoded.spans.firstWhere((s) => s.style == SpanStyle.noteRef);
      expect(decoded.displayText.substring(note.start, note.end), '1');
      expect(note.noteId, 'n1');
    });

    test('gracefully strips malformed tags and reattaches dropped footnote with valid tap target', () {
      const source = Block(
        index: 2,
        kind: BlockKind.paragraph,
        text: 'Sentence with note1.',
        spans: [TextSpanRange(start: 18, end: 19, style: SpanStyle.noteRef, noteId: 'fn2')],
      );
      final encoded = encodeBlockForTranslation(source);
      final decoded = decodeTranslatedBlock(
        source,
        encoded,
        'Фраза с <i>незакрытым <span>тегом</span> без сноски.',
      );
      expect(decoded.displayText, 'Фраза с незакрытым тегом без сноски. [1]');
      final noteSpan = decoded.spans.singleWhere((s) => s.style == SpanStyle.noteRef);
      expect(decoded.displayText.substring(noteSpan.start, noteSpan.end), '[1]');
      expect(noteSpan.noteId, 'fn2');
    });

    test('rejects hallucinated, cross-block, and duplicated footnote IDs', () {
      const source = Block(
        index: 1,
        kind: BlockKind.paragraph,
        text: 'Note1',
        spans: [TextSpanRange(start: 4, end: 5, style: SpanStyle.noteRef, noteId: 'n1')],
      );
      final encoded = encodeBlockForTranslation(source);
      expect(
        () => decodeTranslatedBlock(source, encoded, 'Текст [[N_fake]]'),
        throwsA(isA<MarkupValidationException>()),
      );
      expect(
        () => decodeTranslatedBlock(source, encoded, 'Текст [[N_n1]] и [[N_n1]]'),
        throwsA(isA<MarkupValidationException>()),
      );
    });

    test('speech cleanup strips U+0301 without NFD, keeps precomposed Latin diacritics, cleans markdown/URLs/emoji', () {
      const display = 'За́мок café naïve Łódź über **важно** https://example.com/long/path 🔥 [1]';
      final noteStart = display.indexOf('[1]');
      final speech = buildTranslatedSpeechText(display, [
        TextSpanRange(start: noteStart, end: noteStart + 3, style: SpanStyle.noteRef, noteId: 'n1'),
      ]);
      expect(speech, 'Замок café naïve Łódź über важно example.com');
      // Verify precomposed accented chars are intact (not decomposed into combining accents).
      expect(speech.contains('café'), isTrue);
      expect(speech.contains('\u0301'), isFalse);
    });
  });

  group('Window validation: firing and silent cases (FR-4, SC-3)', () {
    test('rejects 1:1 ID mismatch and empty spoken block', () {
      const b1 = Block(index: 10, kind: BlockKind.paragraph, text: 'Hello world.');
      const b2 = Block(index: 11, kind: BlockKind.paragraph, text: 'Second paragraph.');
      final enc = [encodeBlockForTranslation(b1), encodeBlockForTranslation(b2)];

      final mismatch = validateAndDecodeWindow(
        sourceBlocks: const [b1, b2],
        encodedBlocks: enc,
        translatedById: const {10: 'Привет мир.', 99: 'Лишний.'},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [],
      );
      expect(mismatch.validation.ok, isFalse);

      final emptyOut = validateAndDecodeWindow(
        sourceBlocks: const [b1, b2],
        encodedBlocks: enc,
        translatedById: const {10: 'Привет мир.', 11: '   '},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [],
      );
      expect(emptyOut.validation.ok, isFalse);
    });

    test('locale-normalized numbers: silent on 1,250.5 vs 1 250,5 and single-digit words; fires on altered numbers', () {
      const src = Block(index: 0, kind: BlockKind.paragraph, text: 'In 2026 we paid 1,250.50 dollars for 3 books.');
      final enc = [encodeBlockForTranslation(src)];

      final silent = validateAndDecodeWindow(
        sourceBlocks: const [src],
        encodedBlocks: enc,
        translatedById: const {0: 'В 2026 году мы заплатили 1 250,5 доллара за три книги.'},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [],
      );
      expect(silent.validation.ok, isTrue);

      final firing = validateAndDecodeWindow(
        sourceBlocks: const [src],
        encodedBlocks: enc,
        translatedById: const {0: 'В 1999 году мы заплатили 1 250,5 доллара за три книги.'},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [],
      );
      expect(firing.validation.ok, isFalse);
    });

    test('CJK <-> European length bounds allow valid concise CJK (silent) and reject extreme truncation (firing)', () {
      final src = Block(index: 0, kind: BlockKind.paragraph, text: 'A detailed description of the autumn harbor at dusk. ' * 2);
      final enc = [encodeBlockForTranslation(src)];

      final cjkSilent = validateAndDecodeWindow(
        sourceBlocks: [src],
        encodedBlocks: enc,
        translatedById: {0: '黄昏时分秋日港口的详细景象与船只轮廓。'}, // ~20 chars for 106-char English (~0.19x, valid CJK)
        sourceLang: 'en',
        targetLang: 'zh',
        contextSnippets: const [],
      );
      expect(cjkSilent.validation.ok, isTrue);

      final euroTruncated = validateAndDecodeWindow(
        sourceBlocks: [src],
        encodedBlocks: enc,
        translatedById: {0: 'Гавань.'}, // 7 chars for 106-char European->European (< 0.30x)
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [],
      );
      expect(euroTruncated.validation.ok, isFalse);
    });

    test('valid repeated phrases pass as warning (silent) while context leakage fires unless TM phrase', () {
      const src = Block(index: 5, kind: BlockKind.paragraph, text: 'Yes, yes, yes, yes, he repeated across the silent hall.');
      final enc = [encodeBlockForTranslation(src)];
      final repeatedOk = validateAndDecodeWindow(
        sourceBlocks: const [src],
        encodedBlocks: enc,
        translatedById: const {5: 'Да, да, да, да, да, да, повторил он через тихий зал.'},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const ['Предыдущий длинный контекстный абзац из прошлой сцены книги.'],
      );
      expect(repeatedOk.validation.ok, isTrue);

      final leaked = validateAndDecodeWindow(
        sourceBlocks: const [src],
        encodedBlocks: enc,
        translatedById: const {
          5: 'Предыдущий длинный контекстный абзац из прошлой сцены книги. Да, повторил он.',
        },
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const ['Предыдущий длинный контекстный абзац из прошлой сцены книги.'],
      );
      expect(leaked.validation.ok, isFalse);

      // Exempt when the long phrase is a canonical TranslationMemory entry.
      final mem = TranslationMemory(
        actionsIdioms: const [
          ActionIdiomEntry(
            source: 'the oath of the iron warden',
            target: 'великая нерушимая клятва железного стража северной башни',
            firstSeenBlock: 1,
          ),
        ],
      );
      final tmExempt = validateAndDecodeWindow(
        sourceBlocks: const [src],
        encodedBlocks: enc,
        translatedById: const {5: 'Великая нерушимая клятва железного стража северной башни.'},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const ['великая нерушимая клятва железного стража северной башни'],
        memory: mem,
      );
      expect(tmExempt.validation.ok, isTrue);
    });

    test('literal double brackets escaped to &#91;&#91; do not fail numeric validation', () {
      const src = Block(index: 0, kind: BlockKind.paragraph, text: 'Code uses [[double brackets]] safely.');
      final enc = [encodeBlockForTranslation(src)];
      expect(enc.single.encodedText, contains('&#91;&#91;'));

      final res = validateAndDecodeWindow(
        sourceBlocks: const [src],
        encodedBlocks: enc,
        translatedById: const {0: 'Код использует [[двойные скобки]] безопасно.'},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [],
      );
      expect(res.validation.ok, isTrue);
      expect(res.blocks[0]!.displayText, 'Код использует [[двойные скобки]] безопасно.');
    });
  });
}
