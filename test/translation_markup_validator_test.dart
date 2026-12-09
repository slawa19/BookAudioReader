import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/book/speech_text.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/markup.dart';
import 'package:audiobook_reader/translation/memory.dart';
import 'package:audiobook_reader/translation/validator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Markup escaping, footnotes, and Unicode speech cleanup (Spec 004 & Spec 006)', () {
    test('encodes sequential [[N_k]] tokens even when EPUB noteId has spaces/brackets and keeps nested styles', () {
      const source = Block(
        index: 4,
        kind: BlockKind.paragraph,
        text: 'Check <tag> & [[array]] and word1',
        spans: [
          TextSpanRange(start: 28, end: 33, style: SpanStyle.italic),
          TextSpanRange(start: 32, end: 33, style: SpanStyle.noteRef, noteId: 'OEBPS/Ch 1.xhtml#fn[1]'),
        ],
      );
      final encoded = encodeBlockForTranslation(source);
      expect(encoded.encodedText, 'Check &lt;tag&gt; &amp; &#91;&#91;array]] and <i>word[[N_0]]</i>');
      expect(encoded.footnotes.single.noteId, 'OEBPS/Ch 1.xhtml#fn[1]');
      expect(encoded.footnotes.single.label, '1');

      final decoded = decodeTranslatedBlock(
        source,
        encoded,
        'Проверь &lt;tag&gt; &amp; &#91;&#91;массив]] и <i>слово</i>[[N_0]]',
      );
      expect(decoded.displayText, 'Проверь <tag> & [[массив]] и слово1');
      expect(decoded.spans.length, 2);
      final italic = decoded.spans.firstWhere((s) => s.style == SpanStyle.italic);
      expect(decoded.displayText.substring(italic.start, italic.end), 'слово');
      final note = decoded.spans.firstWhere((s) => s.style == SpanStyle.noteRef);
      expect(decoded.displayText.substring(note.start, note.end), '1');
      expect(note.noteId, 'OEBPS/Ch 1.xhtml#fn[1]');
    });

    test('preserves literal <name> prose, ignores unclosed <i>, and reattaches dropped footnote', () {
      const source = Block(
        index: 2,
        kind: BlockKind.paragraph,
        text: 'Replace <name> with note1.',
        spans: [TextSpanRange(start: 24, end: 25, style: SpanStyle.noteRef, noteId: 'fn2')],
      );
      final encoded = encodeBlockForTranslation(source);
      final decoded = decodeTranslatedBlock(
        source,
        encoded,
        'Замени <i>курсив и &lt;name&gt; или <x> без закрытия.',
      );
      expect(decoded.displayText, 'Замени курсив и <name> или <x> без закрытия. [1]');
      final noteSpan = decoded.spans.singleWhere((s) => s.style == SpanStyle.noteRef);
      expect(decoded.displayText.substring(noteSpan.start, noteSpan.end), '[1]');
      expect(noteSpan.noteId, 'fn2');
    });

    test('rejects hallucinated, cross-block, and duplicated sequential footnote indices', () {
      const source = Block(
        index: 1,
        kind: BlockKind.paragraph,
        text: 'Note1',
        spans: [TextSpanRange(start: 4, end: 5, style: SpanStyle.noteRef, noteId: 'n1')],
      );
      final encoded = encodeBlockForTranslation(source);
      expect(
        () => decodeTranslatedBlock(source, encoded, 'Текст [[N_1]]'),
        throwsA(isA<MarkupValidationException>()),
      );
      expect(
        () => decodeTranslatedBlock(source, encoded, 'Текст [[N_0]] и [[N_0]]'),
        throwsA(isA<MarkupValidationException>()),
      );
    });

    test('speech cleanup preserves F♯, NFD Latin, Arabic ZWJ/ZWNJ while stripping Cyrillic U+0301 & ZWJ emoji', () {
      const display =
          'За́мок caf\u0065\u0301 café F♯ می‌خواهم ه\u200D https://example.com/path 👨‍👩‍👧🔥 ❤️ [1]';
      final noteStart = display.indexOf('[1]');
      final speech = buildTranslatedSpeechText(display, [
        TextSpanRange(start: noteStart, end: noteStart + 3, style: SpanStyle.noteRef, noteId: 'n1'),
      ]);
      expect(speech, 'Замок caf\u0065\u0301 café F♯ می‌خواهم ه\u200D example.com');
      expect(speech.contains('F♯'), isTrue);
      expect(speech.contains('caf\u0065\u0301'), isTrue);
      expect(speech.contains('می‌خواهم'), isTrue);
      expect(speech.contains('ه\u200D'), isTrue);
      expect(speech.contains('Замок'), isTrue);

      // Verify speechText on source blocks matches the exact same Cyrillic-only stress rule.
      const nfdLatinBlock = Block(index: 0, kind: BlockKind.paragraph, text: 'До́м caf\u0065\u0301');
      expect(speechText(nfdLatinBlock).text, 'Дом caf\u0065\u0301');
    });
  });

  group('Universal validation: structural invariants without language fitting (Spec 006 R1, SC-2)', () {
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

    test('accepts idiomatic decades, Arabic numerals, and spelled-number -> digits (>60 scalars)', () {
      // Exact Block 333 scenario from SM_S948B screenshot:
      const srcDecades = Block(
        index: 333,
        kind: BlockKind.paragraph,
        text: 'В 1950-х, 1960-х, 1970-х и 1990-х годах за 50 лет экономика изменилась.',
      );
      final plRes = validateAndDecodeWindow(
        sourceBlocks: const [srcDecades],
        encodedBlocks: [encodeBlockForTranslation(srcDecades)],
        translatedById: const {333: 'W latach 50., 60., 70. i 90. przez 50 lat gospodarka się zmieniła.'},
        sourceLang: 'ru',
        targetLang: 'pl',
        contextSnippets: const [],
      );
      expect(plRes.validation.ok, isTrue);

      // Spelled-out large number -> compact digits (< 0.12x ratio -> warning, NOT hard error):
      const srcSpelled = Block(
        index: 1,
        kind: BlockKind.paragraph,
        text: 'nine hundred and ninety-nine thousand nine hundred and ninety-nine',
      );
      final compactRes = validateAndDecodeWindow(
        sourceBlocks: const [srcSpelled],
        encodedBlocks: [encodeBlockForTranslation(srcSpelled)],
        translatedById: const {1: '999999'},
        sourceLang: 'en',
        targetLang: 'ja',
        contextSnippets: const [],
      );
      expect(compactRes.validation.ok, isTrue);
      expect(compactRes.validation.warnings, isNotEmpty);

      // Arabic digits & concise Japanese without language-specific allowlist:
      const srcAr = Block(index: 2, kind: BlockKind.paragraph, text: 'В 1950 году город вырос.');
      final arRes = validateAndDecodeWindow(
        sourceBlocks: const [srcAr],
        encodedBlocks: [encodeBlockForTranslation(srcAr)],
        translatedById: const {2: 'في عام ١٩٥٠ نمت المدينة؟'},
        sourceLang: 'ru',
        targetLang: 'ar',
        contextSnippets: const [],
      );
      expect(arRes.validation.ok, isTrue);
    });

    test('length ratios are non-blocking warnings while runaway cap rejects degenerate output loops', () {
      final src = Block(index: 0, kind: BlockKind.paragraph, text: 'A detailed harbor scene at dusk. ' * 3);
      final enc = [encodeBlockForTranslation(src)];

      final shortConcise = validateAndDecodeWindow(
        sourceBlocks: [src],
        encodedBlocks: enc,
        translatedById: const {0: '黄昏港口。'},
        sourceLang: 'en',
        targetLang: 'ja',
        contextSnippets: const [],
      );
      expect(shortConcise.validation.ok, isTrue);
      expect(shortConcise.validation.warnings, isNotEmpty);

      final runaway = validateAndDecodeWindow(
        sourceBlocks: [src],
        encodedBlocks: enc,
        translatedById: {0: 'word ' * 600},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [],
      );
      expect(runaway.validation.ok, isFalse);
    });

    test('repeated refrains paired with sourceContextSnippets pass while foreign context leaks fail', () {
      const refrainSrc = 'Through every storm and every silent winter night we carried the lantern.';
      const otherSrc = 'He walked silently away from the pier.';
      const targetLine = 'Через каждую бурю и каждую тихую зимнюю ночь мы несли фонарь.';

      // Legitimate refrain: prior block had identical source, so target repetition is NOT context leakage.
      final refrainRes = validateAndDecodeWindow(
        sourceBlocks: const [Block(index: 5, kind: BlockKind.paragraph, text: refrainSrc)],
        encodedBlocks: [encodeBlockForTranslation(const Block(index: 5, kind: BlockKind.paragraph, text: refrainSrc))],
        translatedById: const {5: targetLine},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [targetLine],
        sourceContextSnippets: const [refrainSrc],
      );
      expect(refrainRes.validation.ok, isTrue);

      // Actual context leak: current source is unrelated, yet output repeats previous translation.
      final leaked = validateAndDecodeWindow(
        sourceBlocks: const [Block(index: 5, kind: BlockKind.paragraph, text: otherSrc)],
        encodedBlocks: [encodeBlockForTranslation(const Block(index: 5, kind: BlockKind.paragraph, text: otherSrc))],
        translatedById: const {5: '$targetLine Он тихо ушёл.'},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [targetLine],
        sourceContextSnippets: const [refrainSrc],
      );
      expect(leaked.validation.ok, isFalse);

      // Exempt when phrase is in TranslationMemory.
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
        sourceBlocks: const [Block(index: 5, kind: BlockKind.paragraph, text: otherSrc)],
        encodedBlocks: [encodeBlockForTranslation(const Block(index: 5, kind: BlockKind.paragraph, text: otherSrc))],
        translatedById: const {5: 'Великая нерушимая клятва железного стража северной башни.'},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const ['великая нерушимая клятва железного стража северной башни'],
        memory: mem,
      );
      expect(tmExempt.validation.ok, isTrue);
    });

    test('literal double brackets escaped to &#91;&#91; survive cleanly', () {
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

    test('Gate 2 [P1/P2]: short non-European source refrains are exempt and image captions are validated', () {
      const jaSrc = '彼女は静かにドアを開けた。';
      const ruLongTarget = 'Она совершенно бесшумно и осторожно приоткрыла тяжёлую дубовую дверь в коридор.';
      final jaEnc = [encodeBlockForTranslation(const Block(index: 1, kind: BlockKind.paragraph, text: jaSrc))];

      final res = validateAndDecodeWindow(
        sourceBlocks: const [Block(index: 1, kind: BlockKind.paragraph, text: jaSrc)],
        encodedBlocks: jaEnc,
        translatedById: const {1: ruLongTarget},
        sourceLang: 'ja',
        targetLang: 'ru',
        contextSnippets: const [ruLongTarget],
        sourceContextSnippets: const [jaSrc],
      );
      expect(res.validation.ok, isTrue);

      // Image caption empty or runaway translation fails hard validation.
      const img = Block(index: 2, kind: BlockKind.image, text: 'Harbor map.');
      final imgEnc = [encodeBlockForTranslation(img)];
      final emptyImg = validateAndDecodeWindow(
        sourceBlocks: const [img],
        encodedBlocks: imgEnc,
        translatedById: const {2: '   '},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [],
      );
      expect(emptyImg.validation.ok, isFalse);

      final runawayImg = validateAndDecodeWindow(
        sourceBlocks: const [img],
        encodedBlocks: imgEnc,
        translatedById: {2: 'word ' * 200},
        sourceLang: 'en',
        targetLang: 'ru',
        contextSnippets: const [],
      );
      expect(runawayImg.validation.ok, isFalse);
    });
  });
}
