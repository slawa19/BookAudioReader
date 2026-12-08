// Escaping, 1:1 footnote preservation, and speechText cleanup for translated blocks (Spec 004, FR-2, FR-4). Pure Dart.

import '../book/model.dart';

class FootnoteOccurrence {
  const FootnoteOccurrence({required this.noteId, required this.label});

  final String noteId;
  final String label;
}

class EncodedBlock {
  const EncodedBlock({
    required this.index,
    required this.encodedText,
    required this.footnotes,
  });

  final int index;
  final String encodedText;
  final List<FootnoteOccurrence> footnotes;
}

class DecodedBlock {
  const DecodedBlock({required this.displayText, required this.spans});

  final String displayText;
  final List<TextSpanRange> spans;
}

class MarkupValidationException implements Exception {
  const MarkupValidationException(this.message);

  final String message;

  @override
  String toString() => message;
}

String _escapeText(String raw) => raw
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('[[', '&#91;&#91;');

String _unescapeText(String raw) => raw
    .replaceAll('&#91;&#91;', '[[')
    .replaceAll('&gt;', '>')
    .replaceAll('&lt;', '<')
    .replaceAll('&amp;', '&');

/// Encodes inline italic/bold tags and `[[N_<noteId>]]` footnote placeholders while escaping literal `<`, `>`, `[[`.
EncodedBlock encodeBlockForTranslation(Block block) {
  final text = block.text;
  final noteSpans = block.spans
      .where((s) => s.style == SpanStyle.noteRef && s.noteId != null && s.start >= 0 && s.end <= text.length)
      .toList()
    ..sort((a, b) => a.start.compareTo(b.start));

  final formatSpans = block.spans
      .where((s) => (s.style == SpanStyle.italic || s.style == SpanStyle.bold) && s.start >= 0 && s.end <= text.length)
      .toList();

  final footnotes = <FootnoteOccurrence>[];
  final noteByStart = <int, TextSpanRange>{for (final s in noteSpans) s.start: s};

  // Track exact open/close tag events outside footnote spans.
  final openAt = <int, List<SpanStyle>>{};
  final closeAt = <int, List<SpanStyle>>{};
  for (final s in formatSpans) {
    if (s.start >= s.end) continue;
    (openAt[s.start] ??= []).add(s.style);
    (closeAt[s.end] ??= []).add(s.style);
  }

  final out = StringBuffer();
  final chunk = StringBuffer();

  void flushChunk() {
    if (chunk.isEmpty) return;
    out.write(_escapeText(chunk.toString()));
    chunk.clear();
  }

  var i = 0;
  while (i <= text.length) {
    final closing = closeAt[i];
    if (closing != null) {
      flushChunk();
      for (final style in closing.reversed) {
        out.write(style == SpanStyle.italic ? '</i>' : '</b>');
      }
    }
    if (i == text.length) break;

    final opening = openAt[i];
    if (opening != null) {
      flushChunk();
      for (final style in opening) {
        out.write(style == SpanStyle.italic ? '<i>' : '<b>');
      }
    }

    final note = noteByStart[i];
    if (note != null && note.end > i) {
      flushChunk();
      final label = text.substring(note.start, note.end);
      footnotes.add(FootnoteOccurrence(noteId: note.noteId!, label: label));
      out.write('[[N_${note.noteId}]]');
      i = note.end;
      continue;
    }

    chunk.write(text[i]);
    i++;
  }
  flushChunk();

  return EncodedBlock(index: block.index, encodedText: out.toString(), footnotes: footnotes);
}

final _tokenPattern = RegExp(r'\[\[N_([^\]\s]+)\]\]|<(/?)(i|b)>|<[^>]*>|&#91;&#91;|&lt;|&gt;|&amp;');

/// Validates `[[N_<noteId>]]` markers, strips malformed HTML tags, unescapes literals, and reattaches dropped notes.
DecodedBlock decodeTranslatedBlock(
  Block source,
  EncodedBlock encoded,
  String translatedEncoded,
) {
  final expectedCounts = <String, int>{};
  final queuesByNoteId = <String, List<FootnoteOccurrence>>{};
  for (final f in encoded.footnotes) {
    expectedCounts[f.noteId] = (expectedCounts[f.noteId] ?? 0) + 1;
    (queuesByNoteId[f.noteId] ??= []).add(f);
  }
  final seenCounts = <String, int>{};

  final out = StringBuffer();
  final spans = <TextSpanRange>[];
  final openStyles = <(SpanStyle, int)>[];
  var cursor = 0;

  void appendLiteral(String s) {
    if (s.isEmpty) return;
    out.write(s);
    cursor += s.length;
  }

  var pos = 0;
  for (final m in _tokenPattern.allMatches(translatedEncoded)) {
    if (m.start > pos) {
      appendLiteral(_unescapeText(translatedEncoded.substring(pos, m.start)));
    }
    pos = m.end;
    final token = m.group(0)!;
    final noteId = m.group(1);
    if (noteId != null) {
      final allowed = expectedCounts[noteId];
      final seen = (seenCounts[noteId] ?? 0) + 1;
      if (allowed == null) {
        throw MarkupValidationException(
          'Block ${source.index}: hallucinated or foreign footnote id [[N_$noteId]]',
        );
      }
      if (seen > allowed) {
        throw MarkupValidationException(
          'Block ${source.index}: duplicated footnote id [[N_$noteId]]',
        );
      }
      seenCounts[noteId] = seen;
      final occ = queuesByNoteId[noteId]!.removeAt(0);
      final label = occ.label.trim().isEmpty ? '[*]' : occ.label;
      final start = cursor;
      appendLiteral(label);
      spans.add(TextSpanRange(start: start, end: cursor, style: SpanStyle.noteRef, noteId: noteId));
      continue;
    }

    final slash = m.group(2);
    final tagName = m.group(3);
    if (tagName != null) {
      final style = tagName == 'i' ? SpanStyle.italic : SpanStyle.bold;
      if (slash == null || slash.isEmpty) {
        openStyles.add((style, cursor));
      } else {
        // Match nearest open tag of the same style; ignore unbalanced closing tags gracefully.
        for (var idx = openStyles.length - 1; idx >= 0; idx--) {
          if (openStyles[idx].$1 == style) {
            final start = openStyles.removeAt(idx).$2;
            if (cursor > start) {
              spans.add(TextSpanRange(start: start, end: cursor, style: style));
            }
            break;
          }
        }
      }
      continue;
    }

    if (token == '&lt;') {
      appendLiteral('<');
    } else if (token == '&gt;') {
      appendLiteral('>');
    } else if (token == '&#91;&#91;') {
      appendLiteral('[[');
    } else if (token == '&amp;') {
      appendLiteral('&');
    }
    // Any other `<...>` malformed/unknown tag is gracefully stripped.
  }

  if (pos < translatedEncoded.length) {
    appendLiteral(_unescapeText(translatedEncoded.substring(pos)));
  }

  // Reattach any dropped source footnotes at the end of the block so tap targets stay reachable (FR-2).
  for (final remaining in queuesByNoteId.values.expand((q) => q)) {
    final rawLabel = remaining.label.trim();
    final visible = rawLabel.startsWith('[') && rawLabel.endsWith(']')
        ? rawLabel
        : '[${rawLabel.isEmpty ? '*' : rawLabel}]';
    if (cursor > 0 && !out.toString().endsWith(' ')) {
      appendLiteral(' ');
    }
    final start = cursor;
    appendLiteral(visible);
    spans.add(TextSpanRange(start: start, end: cursor, style: SpanStyle.noteRef, noteId: remaining.noteId));
  }

  spans.sort((a, b) => a.start.compareTo(b.start));
  return DecodedBlock(displayText: out.toString(), spans: spans);
}

final _urlPattern = RegExp(r'''(?:https?://|www\.)([^\s/$.?#].[^\s<>)\]]*)''', caseSensitive: false);
final _hostExtract = RegExp(r'''^(?:https?://)?(?:www\.)?([^/:?#]+)''', caseSensitive: false);
final _markdownHeading = RegExp(r'^\s{0,3}#{1,6}\s+', multiLine: true);
final _markdownInline = RegExp(r'\*\*|__|~~|`+');
final _emojiPattern = RegExp(
  r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE00}-\u{FE0F}\u{200D}]',
  unicode: true,
);

/// Produces TTS-ready speech text from a translated display block (Spec 004, FR-4).
/// Strips `noteRef` ranges and `U+0301` without NFD decomposition so precomposed Latin diacritics remain intact.
String buildTranslatedSpeechText(String displayText, List<TextSpanRange> spans) {
  final skip = List<bool>.filled(displayText.length, false);
  for (final s in spans) {
    if (s.style != SpanStyle.noteRef) continue;
    for (var i = s.start; i < s.end && i < skip.length; i++) {
      skip[i] = true;
    }
  }
  final buffer = StringBuffer();
  for (var i = 0; i < displayText.length; i++) {
    if (skip[i] || displayText[i] == '\u0301') continue;
    buffer.write(displayText[i]);
  }
  var cleaned = buffer.toString();
  cleaned = cleaned.replaceAllMapped(_urlPattern, (m) {
    final host = _hostExtract.firstMatch(m.group(0)!)?.group(1);
    return host ?? m.group(0)!;
  });
  cleaned = cleaned.replaceAll(_markdownHeading, '');
  cleaned = cleaned.replaceAll(_markdownInline, '');
  cleaned = cleaned.replaceAll(_emojiPattern, '');
  cleaned = cleaned.replaceAll(RegExp(r'[ \t]{2,}'), ' ').trim();
  return cleaned;
}
