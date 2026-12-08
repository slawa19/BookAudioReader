// Pure-Dart audio quote selection, 1,000-char clamping, bilingual pairing, and Markdown export (Spec 004, FR-7, FR-8).

import 'dart:math' as math;

import '../book/model.dart';
import '../book/speech_text.dart';

const maxQuoteChars = 1000;

enum QuoteTheme { cover, paper, indigo }

enum QuoteAspect {
  vertical9x16,
  portrait4x5,
  square1x1;

  /// Hardware-safe 16px-aligned pixel dimensions for MediaCodec input surface (FR-7).
  (int width, int height) get pixelSize => switch (this) {
    QuoteAspect.vertical9x16 => (1080, 1920),
    QuoteAspect.portrait4x5 => (1088, 1360),
    QuoteAspect.square1x1 => (1080, 1080),
  };

  double get ratio => switch (this) {
    QuoteAspect.vertical9x16 => 9 / 16,
    QuoteAspect.portrait4x5 => 4 / 5,
    QuoteAspect.square1x1 => 1.0,
  };
}

class QuoteSpan {
  const QuoteSpan({
    required this.startBlock,
    required this.startOffset,
    required this.endBlock,
    required this.endOffset,
  });

  final int startBlock;
  final int startOffset;
  final int endBlock;
  final int endOffset;

  QuoteSpan normalized() {
    if (startBlock < endBlock || (startBlock == endBlock && startOffset <= endOffset)) {
      return this;
    }
    return QuoteSpan(
      startBlock: endBlock,
      startOffset: endOffset,
      endBlock: startBlock,
      endOffset: startOffset,
    );
  }
}

class ExtractedQuote {
  const ExtractedQuote({
    required this.displayText,
    required this.speechText,
    required this.clampedSpan,
    required this.isWholeSingleBlock,
    required this.wasClamped,
  });

  final String displayText;
  final String speechText;
  final QuoteSpan clampedSpan;
  final bool isWholeSingleBlock;
  final bool wasClamped;
}

int _clampNoSurrogateSplit(String text, int offset, {required bool roundDown}) {
  final c = offset.clamp(0, text.length);
  if (c > 0 && c < text.length) {
    final unit = text.codeUnitAt(c);
    if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return roundDown ? c - 1 : math.min(text.length, c + 1);
    }
  }
  return c;
}

/// Extracts and clamps user-selected quote text across `[span.startBlock .. span.endBlock]` up to [maxChars] (FR-7).
ExtractedQuote extractQuoteText(
  Book book,
  QuoteSpan span, {
  Map<int, Block> translatedBlocks = const {},
  Map<int, String> translatedSpeechByBlock = const {},
  int maxChars = maxQuoteChars,
}) {
  final norm = span.normalized();
  final maxIdx = book.blocks.length - 1;
  final firstB = norm.startBlock.clamp(0, maxIdx);
  final lastB = norm.endBlock.clamp(firstB, maxIdx);

  Block blockAt(int idx) => translatedBlocks[idx] ?? book.blocks[idx];

  final displayParts = <String>[];
  final speechParts = <String>[];
  var remaining = maxChars;
  var wasClamped = false;
  var clampedEndBlock = firstB;
  var clampedEndOffset = 0;

  var actualStartOffset = 0;
  for (var b = firstB; b <= lastB; b++) {
    final blk = blockAt(b);
    if (!blk.isSpoken || blk.text.trim().isEmpty) continue;
    final s = b == firstB ? _clampNoSurrogateSplit(blk.text, norm.startOffset, roundDown: true) : 0;
    var e = b == lastB ? _clampNoSurrogateSplit(blk.text, norm.endOffset, roundDown: true) : blk.text.length;
    if (e <= s) continue;
    if (displayParts.isEmpty) {
      actualStartOffset = s;
    } else if (remaining <= 1) {
      wasClamped = true;
      break;
    } else {
      remaining -= 1; // newline separator
    }

    var slice = blk.text.substring(s, e);
    if (slice.length > remaining) {
      var cut = _clampNoSurrogateSplit(slice, remaining, roundDown: true);
      final ws = slice.substring(0, cut).lastIndexOf(RegExp(r'\s'));
      if (ws > cut ~/ 2) cut = ws;
      slice = slice.substring(0, cut).trimRight();
      e = s + slice.length;
      wasClamped = true;
    }
    if (slice.trim().isNotEmpty) {
      displayParts.add(slice.trim());
      if (s == 0 && e == blk.text.length && translatedSpeechByBlock.containsKey(b)) {
        speechParts.add(translatedSpeechByBlock[b]!.trim());
      } else {
        final subSpans = [
          for (final sp in blk.spans)
            if (sp.end > s && sp.start < e)
              TextSpanRange(
                start: math.max(0, sp.start - s),
                end: math.min(e - s, sp.end - s),
                style: sp.style,
                noteId: sp.noteId,
              ),
        ];
        final subBlock = Block(index: b, kind: blk.kind, text: slice, spans: subSpans);
        final cleaned = speechText(subBlock).text.replaceAll('\u0301', '').trim();
        if (cleaned.isNotEmpty) speechParts.add(cleaned);
      }
      clampedEndBlock = b;
      clampedEndOffset = e;
      remaining -= slice.length;
    }
    if (wasClamped || remaining <= 0) break;
  }

  final activeFirst = blockAt(firstB);
  final wholeSingle = !wasClamped &&
      firstB == clampedEndBlock &&
      actualStartOffset == 0 &&
      clampedEndOffset == activeFirst.text.length;

  return ExtractedQuote(
    displayText: displayParts.join('\n'),
    speechText: speechParts.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim(),
    clampedSpan: QuoteSpan(
      startBlock: firstB,
      startOffset: actualStartOffset,
      endBlock: clampedEndBlock,
      endOffset: clampedEndOffset,
    ),
    isWholeSingleBlock: wholeSingle,
    wasClamped: wasClamped,
  );
}

List<({int start, int end})> _sentenceBounds(String text) {
  final out = <({int start, int end})>[];
  final splitter = RegExp(r'[.!?…]+(?=\s+|$)');
  var pos = 0;
  for (final m in splitter.allMatches(text)) {
    final end = m.end;
    if (end > pos) {
      var s = pos;
      while (s < end && text[s].trim().isEmpty) {
        s++;
      }
      if (s < end) out.add((start: s, end: end));
    }
    pos = end;
  }
  if (pos < text.length) {
    var s = pos;
    while (s < text.length && text[s].trim().isEmpty) {
      s++;
    }
    final trimmedEnd = text.trimRight().length;
    if (s < trimmedEnd) out.add((start: s, end: trimmedEnd));
  }
  return out;
}

/// Pairs a user-selected primary quote slice with the matching sentence (or whole block fallback)
/// in [secondaryBlockText] for Bilingual Quote cards (FR-7).
({int start, int end, bool sentenceMatched}) pairBilingualQuote({
  required String primaryBlockText,
  required int startOffset,
  required int endOffset,
  required String secondaryBlockText,
}) {
  if (secondaryBlockText.trim().isEmpty) {
    return (start: 0, end: 0, sentenceMatched: false);
  }
  if (startOffset <= 0 && endOffset >= primaryBlockText.length) {
    return (start: 0, end: secondaryBlockText.length, sentenceMatched: true);
  }
  final pSents = _sentenceBounds(primaryBlockText);
  final sSents = _sentenceBounds(secondaryBlockText);
  if (pSents.isNotEmpty && pSents.length == sSents.length) {
    final mid = (startOffset + endOffset) ~/ 2;
    for (var i = 0; i < pSents.length; i++) {
      if (mid >= pSents[i].start && mid <= pSents[i].end) {
        return (start: sSents[i].start, end: sSents[i].end, sentenceMatched: true);
      }
    }
  }
  return (start: 0, end: secondaryBlockText.length, sentenceMatched: false);
}

/// Clean Markdown blockquote for Obsidian / Notion / Telegram Saved Messages (FR-8).
String formatQuoteMarkdown({
  required String primaryText,
  String? secondaryText,
  required String bookTitle,
  required String author,
  String? chapterTitle,
}) {
  final out = StringBuffer();
  for (final line in primaryText.trim().split('\n')) {
    out.writeln('> ${line.trimRight()}');
  }
  final sec = secondaryText?.trim();
  if (sec != null && sec.isNotEmpty) {
    out.writeln('>');
    for (final line in sec.split('\n')) {
      out.writeln('> *${line.trim()}*');
    }
  }
  out.writeln();
  final attribution = [
    if (author.trim().isNotEmpty) '*${author.trim()}*',
    if (bookTitle.trim().isNotEmpty) '**${bookTitle.trim()}**',
    if (chapterTitle != null && chapterTitle.trim().isNotEmpty) '(${chapterTitle.trim()})',
  ].join(', ');
  if (attribution.isNotEmpty) {
    out.writeln('— $attribution');
  }
  return out.toString().trimRight();
}
