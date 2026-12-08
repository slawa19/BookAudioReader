// Pure-Dart validation guardrails for translated windows (Spec 004, FR-4, SC-3).

import '../book/model.dart';
import 'markup.dart';
import 'memory.dart';
import 'store.dart';

class ValidationResult {
  const ValidationResult({
    this.hardErrors = const [],
    this.warnings = const [],
  });

  final List<String> hardErrors;
  final List<String> warnings;

  bool get ok => hardErrors.isEmpty;
}

class DecodedWindowResult {
  const DecodedWindowResult({
    required this.blocks,
    required this.validation,
  });

  final Map<int, TranslatedBlock> blocks;
  final ValidationResult validation;
}

final _cjkPattern = RegExp(r'[\u3040-\u30FF\u4E00-\u9FFF\uAC00-\uD7AF]');
final _noteMarkerPattern = RegExp(r'\[\[N_[^\]\s]+\]\]');
final _htmlEntityPattern = RegExp(r'&#\d+;');
final _numberPattern = RegExp(r'\d+(?:[ \u00A0.,]\d+)*');

bool _hasCjk(String text) => _cjkPattern.hasMatch(text);

/// Normalizes locale-formatted numbers (`1,250.5`, `1 250,5`, `1.250,50`) for comparison across languages.
List<String> extractNormalizedMultiDigitNumbers(String text) {
  final stripped = text.replaceAll(_noteMarkerPattern, ' ').replaceAll(_htmlEntityPattern, ' ');
  final out = <String>[];
  for (final m in _numberPattern.allMatches(stripped)) {
    final raw = m.group(0)!.trim();
    final norm = _normalizeNumber(raw);
    if (norm == null) continue;
    final val = double.tryParse(norm);
    // Single-digit integers 0..9 are frequently spelled out as words ("three" / "три"); keep >= 10 or decimals.
    if (val != null && (val >= 10 || norm.contains('.'))) {
      out.add(norm);
    }
  }
  out.sort();
  return out;
}

String? _normalizeNumber(String raw) {
  var s = raw.replaceAll('\u00A0', ' ').trim();
  if (s.isEmpty) return null;
  // Remove spaces used as thousands separators when digits flank them.
  s = s.replaceAll(' ', '');
  final lastDot = s.lastIndexOf('.');
  final lastComma = s.lastIndexOf(',');
  if (lastDot >= 0 && lastComma >= 0) {
    // Whichever separator appears last is the decimal separator.
    if (lastDot > lastComma) {
      s = s.replaceAll(',', '');
    } else {
      s = s.replaceAll('.', '').replaceAll(',', '.');
    }
  } else if (lastComma >= 0) {
    final trailing = s.length - lastComma - 1;
    final count = ','.allMatches(s).length;
    if (count == 1 && trailing != 3) {
      s = s.replaceAll(',', '.');
    } else if (count > 1 || trailing == 3) {
      s = s.replaceAll(',', '');
    }
  } else if (lastDot >= 0) {
    final count = '.'.allMatches(s).length;
    final trailing = s.length - lastDot - 1;
    if (count > 1 || (trailing == 3 && s.indexOf('.') <= 3 && s.length >= 5)) {
      s = s.replaceAll('.', '');
    }
  }
  // Trim trailing fractional zeros (`1000.50` -> `1000.5`, `1000.0` -> `1000`).
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  return s;
}

String _normWs(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

bool _hasExcessiveNewRepetition(String src, String dst) {
  if (dst.length < 60) return false;
  if (!_hasConsecutiveQuadRepeat(_normWs(dst))) return false;
  return !_hasConsecutiveQuadRepeat(_normWs(src));
}

bool _hasConsecutiveQuadRepeat(String s) {
  if (s.length < 48) return false;
  final seen = <String, List<int>>{};
  for (var i = 0; i <= s.length - 48; i++) {
    final probe = s.substring(i, i + 12);
    final prevs = seen.putIfAbsent(probe, () => <int>[]);
    var checked = 0;
    for (var k = prevs.length - 1; k >= 0 && checked < 4; k--) {
      final prev = prevs[k];
      final period = i - prev;
      if (period < 12) continue;
      checked++;
      if (prev + 4 * period > s.length) continue;
      final unit = s.substring(prev, prev + period);
      if (s.startsWith(unit, prev + period) &&
          s.startsWith(unit, prev + 2 * period) &&
          s.startsWith(unit, prev + 3 * period)) {
        return true;
      }
    }
    prevs.add(i);
  }
  return false;
}

DecodedWindowResult validateAndDecodeWindow({
  required List<Block> sourceBlocks,
  required List<EncodedBlock> encodedBlocks,
  required Map<int, String> translatedById,
  required String sourceLang,
  required String targetLang,
  required List<String> contextSnippets,
  TranslationMemory? memory,
  int speechCleanupVersion = 1,
}) {
  final hardErrors = <String>[];
  final warnings = <String>[];

  final expectedIds = {for (final b in sourceBlocks) b.index};
  final gotIds = translatedById.keys.toSet();
  final missing = expectedIds.difference(gotIds);
  final extra = gotIds.difference(expectedIds);
  if (missing.isNotEmpty) {
    hardErrors.add('Missing block IDs in translation output: ${missing.toList()..sort()}');
  }
  if (extra.isNotEmpty) {
    hardErrors.add('Unexpected block IDs in translation output: ${extra.toList()..sort()}');
  }
  if (hardErrors.isNotEmpty) {
    return DecodedWindowResult(
      blocks: const {},
      validation: ValidationResult(hardErrors: hardErrors, warnings: warnings),
    );
  }

  final sourceJoinNorm = _normWs(sourceBlocks.map((b) => b.text).join(' '));
  final knownPhrases = memory?.knownTargetPhrases ?? const <String>{};
  final decodedMap = <int, TranslatedBlock>{};
  final cjkPair =
      _hasCjk(sourceBlocks.map((b) => b.text).join()) ||
      _hasCjk(translatedById.values.join()) ||
      sourceLang.startsWith('zh') ||
      sourceLang.startsWith('ja') ||
      sourceLang.startsWith('ko') ||
      targetLang.startsWith('zh') ||
      targetLang.startsWith('ja') ||
      targetLang.startsWith('ko');

  for (var i = 0; i < sourceBlocks.length; i++) {
    final src = sourceBlocks[i];
    final enc = encodedBlocks[i];
    final rawOut = translatedById[src.index] ?? '';

    if (src.isSpoken && src.text.trim().isNotEmpty && rawOut.trim().isEmpty) {
      hardErrors.add('Block ${src.index}: empty translation for non-empty spoken block');
      continue;
    }

    DecodedBlock decoded;
    try {
      decoded = decodeTranslatedBlock(src, enc, rawOut);
    } on MarkupValidationException catch (e) {
      hardErrors.add(e.message);
      continue;
    }

    if (src.isSpoken && src.text.trim().isNotEmpty && decoded.displayText.trim().isEmpty) {
      hardErrors.add('Block ${src.index}: decoded display text is empty');
      continue;
    }

    final srcLen = src.text.trim().length;
    final dstLen = decoded.displayText.trim().length;
    if (srcLen >= 40) {
      final ratio = dstLen / srcLen;
      final minHard = cjkPair ? 0.18 : 0.30;
      final maxHard = cjkPair ? 4.8 : 3.2;
      final minWarn = cjkPair ? 0.25 : 0.45;
      final maxWarn = cjkPair ? 3.8 : 2.3;
      if (ratio < minHard || ratio > maxHard) {
        hardErrors.add(
          'Block ${src.index}: extreme length ratio ${ratio.toStringAsFixed(2)} ($srcLen -> $dstLen)',
        );
      } else if (ratio < minWarn || ratio > maxWarn) {
        warnings.add(
          'Block ${src.index}: unusual length ratio ${ratio.toStringAsFixed(2)} ($srcLen -> $dstLen)',
        );
      }
    } else if (dstLen > (srcLen * 6).clamp(120, 400)) {
      hardErrors.add('Block ${src.index}: runaway length expansion on short block ($srcLen -> $dstLen)');
    }

    // Locale-normalized multi-digit numeric consistency check (excluding [[N_...]] markers).
    final srcNums = extractNormalizedMultiDigitNumbers(enc.encodedText);
    final dstNums = extractNormalizedMultiDigitNumbers(rawOut);
    if (srcNums.length != dstNums.length || !_listEquals(srcNums, dstNums)) {
      hardErrors.add('Block ${src.index}: numeric mismatch (expected $srcNums, got $dstNums)');
    }

    // Context leakage check (exempting known TranslationMemory phrases and phrases genuinely present in source).
    final dstNorm = _normWs(decoded.displayText);
    for (final snippet in contextSnippets) {
      final snipNorm = _normWs(snippet);
      if (snipNorm.length < 40) continue;
      if (sourceJoinNorm.contains(snipNorm)) continue;
      if (knownPhrases.contains(snipNorm)) continue;
      if (dstNorm.contains(snipNorm)) {
        hardErrors.add('Block ${src.index}: leaked read-only context snippet into output');
        break;
      }
    }

    if (_hasExcessiveNewRepetition(src.text, decoded.displayText)) {
      warnings.add('Block ${src.index}: repeated phrase anomaly detected');
    }

    final speech = buildTranslatedSpeechText(decoded.displayText, decoded.spans);
    decodedMap[src.index] = TranslatedBlock(
      index: src.index,
      displayText: decoded.displayText,
      spans: decoded.spans,
      speechText: speech,
      speechVersion: speechCleanupVersion,
    );
  }

  return DecodedWindowResult(
    blocks: decodedMap,
    validation: ValidationResult(hardErrors: hardErrors, warnings: warnings),
  );
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
