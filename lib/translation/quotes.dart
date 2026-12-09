// Pure-Dart audio quote selection, 1,000-char clamping, bilingual pairing, and Markdown export (Spec 004, FR-7, FR-8).

import 'dart:math' as math;

import '../book/model.dart';
import '../book/speech_text.dart';

const maxQuoteChars = 1000;

enum QuoteTheme { paper, sepia, dark, cover }

enum QuoteAspectChoice { auto, vertical9x16, portrait4x5, square1x1 }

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

  @override
  bool operator ==(Object other) =>
      other is QuoteSpan &&
      other.startBlock == startBlock &&
      other.startOffset == startOffset &&
      other.endBlock == endBlock &&
      other.endOffset == endOffset;

  @override
  int get hashCode => Object.hash(startBlock, startOffset, endBlock, endOffset);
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

  var actualStartBlock = firstB;
  var actualStartOffset = 0;
  for (var b = firstB; b <= lastB; b++) {
    final blk = blockAt(b);
    if (!blk.isSpoken || blk.text.trim().isEmpty) continue;
    final s = b == firstB ? _clampNoSurrogateSplit(blk.text, norm.startOffset, roundDown: true) : 0;
    var e = b == lastB ? _clampNoSurrogateSplit(blk.text, norm.endOffset, roundDown: true) : blk.text.length;
    if (e <= s) continue;
    if (displayParts.isEmpty) {
      actualStartBlock = b;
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

  final activeFirst = blockAt(actualStartBlock);
  final clampedSpan = displayParts.isEmpty
      ? QuoteSpan(startBlock: firstB, startOffset: 0, endBlock: firstB, endOffset: 0)
      : QuoteSpan(
          startBlock: actualStartBlock,
          startOffset: actualStartOffset,
          endBlock: clampedEndBlock,
          endOffset: clampedEndOffset,
        );
  final wholeSingle = displayParts.isNotEmpty &&
      !wasClamped &&
      actualStartBlock == clampedEndBlock &&
      actualStartOffset == 0 &&
      clampedEndOffset == activeFirst.text.length;

  return ExtractedQuote(
    displayText: displayParts.join('\n'),
    speechText: speechParts.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim(),
    clampedSpan: clampedSpan,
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

/// Returns the sentence range `[start, end)` containing or nearest to [offset], clamped cleanly to [maxChars].
({int start, int end}) sentenceRangeAt(String text, int offset, {int maxChars = maxQuoteChars}) {
  if (text.trim().isEmpty || maxChars <= 0) return (start: 0, end: 0);
  final off = _clampNoSurrogateSplit(text, offset, roundDown: true);
  final bounds = _sentenceBounds(text);
  int start;
  int end;
  if (bounds.isEmpty) {
    start = 0;
    end = text.length;
  } else {
    var picked = bounds.last;
    var bestDist = 1 << 30;
    for (final b in bounds) {
      if (off >= b.start && off <= b.end) {
        picked = b;
        bestDist = 0;
        break;
      }
      final dist = off < b.start ? b.start - off : off - b.end;
      if (dist < bestDist) {
        bestDist = dist;
        picked = b;
      }
    }
    start = picked.start;
    end = picked.end;
  }
  if (end - start > maxChars) {
    // When a single sentence exceeds maxChars (e.g. long punctuationless block on page 2), window around [off].
    if (off >= start + maxChars) {
      final shiftedStart = _clampNoSurrogateSplit(
        text,
        math.max(start, off - maxChars ~/ 2),
        roundDown: false,
      );
      final wsStart = text.indexOf(RegExp(r'\S'), shiftedStart);
      if (wsStart >= 0 && wsStart < end) start = wsStart;
    }
    var cut = _clampNoSurrogateSplit(text, math.min(end, start + maxChars), roundDown: true);
    final slice = text.substring(start, cut);
    final ws = slice.lastIndexOf(RegExp(r'\s'));
    if (ws > slice.length ~/ 2) cut = start + ws;
    end = _clampNoSurrogateSplit(text, cut, roundDown: true);
    while (end > start && text[end - 1].trim().isEmpty) {
      end--;
    }
  }
  if (end <= start) {
    end = _clampNoSurrogateSplit(text, math.min(text.length, start + maxChars), roundDown: true);
  }
  return (start: start, end: end);
}

/// Returns the non-whitespace token `[start, end)` at or nearest to [offset] inside [text].
({int start, int end}) wordRangeAt(String text, int offset) {
  if (text.trim().isEmpty) return (start: 0, end: 0);
  final off = _clampNoSurrogateSplit(text, offset, roundDown: true);
  final matches = RegExp(r'\S+').allMatches(text);
  RegExpMatch? best;
  var bestDist = 1 << 30;
  for (final m in matches) {
    if (off >= m.start && off <= m.end) {
      return (start: m.start, end: m.end);
    }
    final dist = off < m.start ? m.start - off : off - m.end;
    if (dist < bestDist) {
      bestDist = dist;
      best = m;
    }
  }
  if (best == null) return (start: 0, end: 0);
  return (start: best.start, end: best.end);
}

/// Snaps a dragged boundary [offset] cleanly to a word boundary ([isStart] -> start of word; otherwise end of word).
int snapWordOffset(String text, int offset, {required bool isStart}) {
  if (text.trim().isEmpty) return 0;
  final range = wordRangeAt(text, offset);
  return isStart ? range.start : range.end;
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
