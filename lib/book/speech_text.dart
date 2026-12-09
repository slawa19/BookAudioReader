// Text for speech (ARCHITECTURE.md, section 3): the block text without structural footnote marks (`noteRef`) and
// without the stress mark U+0301, with a mapping of offsets back into `Block.text`. Pure Dart.
//
// It is used to find sentence boundaries (start of "Listen", A§5) — a footnote mark after a period does not hide the
// start of the next sentence. It is also used to build narration segments (A§6.1).

import 'model.dart';

const _stress = '́';
final _letterPattern = RegExp(r'\p{L}', unicode: true);

/// Strips combining acute `U+0301` when orphaned or attached to Cyrillic letters, while preserving
/// genuine NFD acute accents on non-Cyrillic letters (e.g. Latin `café`, Vietnamese `ố`, Greek).
bool shouldStripAcuteMark(String text, int index) {
  var j = index - 1;
  while (j >= 0) {
    final cu = text.codeUnitAt(j);
    if (cu >= 0x0300 && cu <= 0x036F) {
      j--;
      continue;
    }
    if (j >= 1 && cu >= 0xDC00 && cu <= 0xDFFF) {
      final hi = text.codeUnitAt(j - 1);
      if (hi >= 0xD800 && hi <= 0xDBFF) {
        return !_letterPattern.hasMatch(text.substring(j - 1, j + 1));
      }
    }
    if (cu >= 0x0400 && cu <= 0x052F) return true;
    return !_letterPattern.hasMatch(text[j]);
  }
  return true;
}

class SpeechText {
  const SpeechText(this.text, this._toBlock);

  /// What is pronounced.
  final String text;

  /// The offset in `Block.text` for each offset in [text] and for its end (length `text.length + 1`).
  final List<int> _toBlock;

  /// The offset in `Block.text` corresponding to the speech-text offset [i].
  int toBlock(int i) => _toBlock[i.clamp(0, _toBlock.length - 1)];

  /// The first speech-text offset that is in the block no earlier than [blockOffset].
  int fromBlock(int blockOffset) {
    for (var i = 0; i < _toBlock.length; i++) {
      if (_toBlock[i] >= blockOffset) return i;
    }
    return text.length;
  }
}

SpeechText speechText(Block block) {
  final skip = List<bool>.filled(block.text.length, false);
  for (final s in block.spans) {
    if (s.style != SpanStyle.noteRef) continue;
    for (var i = s.start; i < s.end && i < skip.length; i++) {
      skip[i] = true;
    }
  }
  final out = StringBuffer();
  final map = <int>[];
  for (var i = 0; i < block.text.length; i++) {
    if (skip[i] || (block.text[i] == _stress && shouldStripAcuteMark(block.text, i))) continue;
    out.write(block.text[i]);
    map.add(i);
  }
  map.add(block.text.length);
  return SpeechText(out.toString(), map);
}
