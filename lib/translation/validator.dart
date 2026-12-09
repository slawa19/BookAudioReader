// Pure-Dart universal structural validation guardrails for translated windows (Spec 004 & Spec 006).

import 'dart:math' as math;

import '../book/model.dart';
import '../book/speech_text.dart';
import 'markup.dart';
import 'memory.dart';
import 'windows.dart' show isTranslatableBlock;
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

String _normWs(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
String _collapseWs(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');

bool _sourceRepeatsContext(String currentSourceNorm, String pairedSourceNorm) {
  if (pairedSourceNorm.isEmpty) return false;
  if (currentSourceNorm == pairedSourceNorm) return true;
  if (pairedSourceNorm.runes.length >= 8 && currentSourceNorm.contains(pairedSourceNorm)) return true;
  if (pairedSourceNorm.runes.length < 25) return false;
  // Also exempt when an individual >= 25-rune sentence/clause of the paired source block repeats verbatim.
  for (final part in pairedSourceNorm.split(RegExp(r'[.!?…।॥؟。！？\n]+'))) {
    final p = part.trim();
    if (p.runes.length >= 25 && currentSourceNorm.contains(p)) return true;
  }
  return false;
}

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
  List<String> sourceContextSnippets = const [],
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

  final currentSourceNorm = _normWs(sourceBlocks.map((b) => b.text).join(' '));
  final knownPhrases = memory?.knownTargetPhrases ?? const <String>{};
  final decodedMap = <int, TranslatedBlock>{};

  for (var i = 0; i < sourceBlocks.length; i++) {
    final src = sourceBlocks[i];
    final enc = encodedBlocks[i];
    final rawOut = translatedById[src.index] ?? '';

    final translatable = isTranslatableBlock(src);
    if (translatable && rawOut.trim().isEmpty) {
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

    if (translatable && decoded.displayText.trim().isEmpty) {
      hardErrors.add('Block ${src.index}: decoded display text is empty');
      continue;
    }

    // Universal script-agnostic scalar-count bounds (ratios are warnings only; operational anti-runaway ceiling is hard).
    final srcRunes = _collapseWs(src.text).runes.length;
    final dstRunes = _collapseWs(decoded.displayText).runes.length;
    final hasTranslatableContent = translatable && speechText(src).text.trim().isNotEmpty;
    if (hasTranslatableContent && srcRunes > 0) {
      final runawayCap = math.min(20000, math.max(400, srcRunes * 12));
      if (dstRunes > runawayCap) {
        hardErrors.add('Block ${src.index}: runaway output length ($srcRunes -> $dstRunes scalars)');
      } else if (srcRunes >= 60) {
        final ratio = dstRunes / srcRunes;
        if (ratio < 0.25 || ratio > 3.5) {
          warnings.add(
            'Block ${src.index}: unusual length ratio ${ratio.toStringAsFixed(2)} ($srcRunes -> $dstRunes)',
          );
        }
      }
    }

    // Context leakage check (exempting known TranslationMemory phrases and genuine source repetitions).
    final dstNorm = _normWs(decoded.displayText);
    for (var sIdx = 0; sIdx < contextSnippets.length; sIdx++) {
      final snipNorm = _normWs(contextSnippets[sIdx]);
      if (snipNorm.runes.length < 40) continue;
      if (currentSourceNorm.contains(snipNorm)) continue;
      if (sIdx < sourceContextSnippets.length &&
          _sourceRepeatsContext(currentSourceNorm, _normWs(sourceContextSnippets[sIdx]))) {
        continue;
      }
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
