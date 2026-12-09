// Chapter-bounded sliding windows and prompt builders (Spec 004, FR-1, FR-3). Pure Dart.

import 'dart:convert';

import '../book/model.dart';
import 'engine.dart';
import 'markup.dart';
import 'memory.dart';
import 'store.dart';

const defaultWindowMinChars = 2500;
const defaultWindowMaxChars = 3500;

class TranslationWindow {
  const TranslationWindow({
    required this.chapterIndex,
    required this.blocks,
    required this.totalSourceChars,
  });

  final int chapterIndex;
  final List<Block> blocks;
  final int totalSourceChars;

  int get firstBlock => blocks.first.index;
  int get lastBlock => blocks.last.index;
}

bool isTranslatableBlock(Block b) =>
    b.text.trim().isNotEmpty && (b.isSpoken || b.kind == BlockKind.image);

/// Partitions a single chapter into windows of 2,500–3,500 source characters without crossing chapter boundaries.
/// A single block longer than [maxChars] forms a 1-block window of its own (FR-1).
List<TranslationWindow> buildChapterWindows(
  Book book,
  int chapterIndex, {
  int minChars = defaultWindowMinChars,
  int maxChars = defaultWindowMaxChars,
}) {
  if (chapterIndex < 0 || chapterIndex >= book.chapters.length) return const [];
  final chapter = book.chapters[chapterIndex];
  final windows = <TranslationWindow>[];
  var current = <Block>[];
  var chars = 0;

  void flush() {
    if (current.isEmpty) return;
    windows.add(
      TranslationWindow(
        chapterIndex: chapterIndex,
        blocks: List.unmodifiable(current),
        totalSourceChars: chars,
      ),
    );
    current = <Block>[];
    chars = 0;
  }

  for (var i = chapter.firstBlock; i < chapter.endBlock; i++) {
    final block = book.blocks[i];
    if (!isTranslatableBlock(block)) continue;
    final len = block.text.length;
    if (current.isNotEmpty && (chars >= minChars || chars + len > maxChars)) {
      flush();
    }
    current.add(block);
    chars += len;
    if (chars >= maxChars) {
      flush();
    }
  }
  flush();
  return windows;
}

/// Returns up to 4 preceding blocks (~600–1,000 chars) as `[PREVIOUS TRANSLATION]` when already translated,
/// or falls back to `[PREVIOUS SOURCE]` when jumping mid-chapter without prior target blocks.
/// Also returns the paired [sourceSnippets] for leakage exemption when paragraphs repeat.
({bool isTranslated, List<String> snippets, List<String> sourceSnippets}) buildPreviousContext(
  Book book,
  int chapterIndex,
  int windowFirstBlock,
  Map<int, TranslatedBlock> translated, {
  int maxChars = 1000,
}) {
  final chapter = book.chapters[chapterIndex];
  final snippets = <String>[];
  final pairedSources = <String>[];
  var total = 0;
  var allTranslated = true;

  for (var i = windowFirstBlock - 1; i >= chapter.firstBlock && snippets.length < 4; i--) {
    final b = book.blocks[i];
    if (!isTranslatableBlock(b)) continue;
    final tr = translated[i];
    final text = tr?.displayText ?? b.text;
    if (tr == null) allTranslated = false;
    if (snippets.isNotEmpty && total + text.length > maxChars) break;
    snippets.add(text);
    pairedSources.add(b.text);
    total += text.length;
  }

  // Only label as `[PREVIOUS TRANSLATION]` when every snippet is in the target language; otherwise use source text.
  if (!allTranslated) {
    final sourceSnippets = <String>[];
    var srcTotal = 0;
    for (var i = windowFirstBlock - 1; i >= chapter.firstBlock && sourceSnippets.length < 4; i--) {
      final b = book.blocks[i];
      if (!isTranslatableBlock(b)) continue;
      if (sourceSnippets.isNotEmpty && srcTotal + b.text.length > maxChars) break;
      sourceSnippets.add(b.text);
      srcTotal += b.text.length;
    }
    final ordered = sourceSnippets.reversed.toList();
    return (isTranslated: false, snippets: ordered, sourceSnippets: ordered);
  }

  return (
    isTranslated: true,
    snippets: snippets.reversed.toList(),
    sourceSnippets: pairedSources.reversed.toList(),
  );
}

/// Returns the next 1–2 spoken blocks (~300 chars) as read-only `[LOOKAHEAD SOURCE]` within the same chapter.
List<String> buildLookaheadSource(
  Book book,
  int chapterIndex,
  int windowLastBlock, {
  int maxChars = 300,
}) {
  final chapter = book.chapters[chapterIndex];
  final out = <String>[];
  var total = 0;
  for (var i = windowLastBlock + 1; i < chapter.endBlock && out.length < 2; i++) {
    final b = book.blocks[i];
    if (!isTranslatableBlock(b)) continue;
    if (out.isNotEmpty && total + b.text.length > maxChars) break;
    out.add(b.text);
    total += b.text.length;
  }
  return out;
}

String buildChapterSystemInstruction({
  required Book book,
  required String targetLang,
  required TranslationMemoryDelta chapterGlossarySubset,
}) {
  final toc = [for (var i = 0; i < book.chapters.length && i < 40; i++) book.chapters[i].title]
      .where((t) => t.trim().isNotEmpty)
      .join(' | ');
  final glossary = formatGlossarySection(chapterGlossarySubset);
  return '''You are a literary book translator translating from "${book.language}" to "$targetLang".
Book: "${book.title}" by ${book.author}.
${toc.isEmpty ? '' : 'Table of contents: $toc\n'}
Rules:
1. Return valid JSON matching the schema with EXACT 1:1 block ids. Never merge, split, drop, or reorder blocks.
2. Preserve <i>, <b>, and [[N_...]] footnote tokens faithfully inside each block; never move a [[N_...]] across blocks or invent new indices. Keep numbers, dates, and quantities accurate in natural target-language phrasing.
3. Preserve canonical translations from the Glossary and keep contrasting terms strictly distinct. Always return memoryDelta extracting newly introduced proper entities (entities), key domain/book terms (terms with contrastWith), recurring actions/idioms (actionsIdioms), and styleCard (tense/register/tone) on early narrative blocks, using empty arrays when nothing new appears.
4. Translate ONLY the blocks in [TRANSLATE THESE BLOCKS]. Never copy [PREVIOUS TRANSLATION], [PREVIOUS SOURCE], or [LOOKAHEAD SOURCE] into the output blocks.
${glossary.isEmpty ? '' : '\n[CANONICAL GLOSSARY]\n$glossary'}''';
}

String buildWindowUserPrompt({
  required List<EncodedBlock> encodedBlocks,
  required ({bool isTranslated, List<String> snippets, List<String> sourceSnippets}) previousContext,
  required List<String> lookaheadSource,
  required TranslationMemoryDelta intraChapterDelta,
}) {
  final out = StringBuffer();
  final deltaText = formatGlossarySection(intraChapterDelta);
  if (deltaText.isNotEmpty) {
    out.writeln('[CHAPTER GLOSSARY SO FAR]');
    out.writeln(deltaText);
    out.writeln();
  }
  if (previousContext.snippets.isNotEmpty) {
    out.writeln(previousContext.isTranslated ? '[PREVIOUS TRANSLATION] (read-only)' : '[PREVIOUS SOURCE] (read-only)');
    for (final s in previousContext.snippets) {
      out.writeln(s);
    }
    out.writeln();
  }
  if (lookaheadSource.isNotEmpty) {
    out.writeln('[LOOKAHEAD SOURCE] (read-only)');
    for (final s in lookaheadSource) {
      out.writeln(s);
    }
    out.writeln();
  }
  out.writeln('[TRANSLATE THESE BLOCKS]');
  out.writeln(jsonEncode([for (final b in encodedBlocks) {'id': b.index, 'text': b.encodedText}]));
  return out.toString();
}
