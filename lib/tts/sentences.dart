// Sentence boundaries — the same rule as in splitting into segments (ARCHITECTURE.md, A§6.1, rule 2). The rule
// is general, by text form, without word lists. Pure Dart.
//
// A boundary is where, after an ending mark (. ! ? …), possibly closing quotes and brackets, comes a whitespace
// character, and:
//  (i)  the period is not after a one-letter word: «г. Москве», «А. С. Пушкин», «т. е.» — not an end;
//  (ii) the next word (after the space, and if there is a dash with a space — after the dash) starts with a capital
//       letter, a digit or an opening quote or bracket; a lowercase letter — the sentence continues:
//       «…потом заговорил», «— Стой! — крикнул он». For scripts without case, rule (ii) does not apply.
// Residual errors — abbreviations longer than one letter («см. рис. 3») — are an accepted limitation: the start a bit
// earlier or a bit later, the text is not lost.
//
// Boundaries are searched in the speech text (without footnote marks, `speechText`, A§3) and translated back into block
// offsets.

import '../book/bidi.dart';
import '../book/model.dart';
import '../book/speech_text.dart';

const _unambiguousNoSpaceEnders = {'。', '！', '？', '｡', '؟', '।', '॥', '։'};
const _enders = {'.', '!', '?', '…', ..._unambiguousNoSpaceEnders};
const _closers = {'»', '"', '”', '’', "'", ')', ']', '」', '』', '）', '】', '〉', '》', '〕', '〗', '〛'};
const _openers = {'«', '"', '“', '„', '‘', "'", '(', '[', '「', '『', '（', '【', '〈', '《', '〔', '〖', '〚'};
const _dashes = {'—', '–', '-'};

bool _isSpace(String c) => c == ' ' || c == '\n' || c == '\t' || c == ' ' || c == '\r';

bool _isLetter(String c) => c.toUpperCase() != c.toLowerCase();

bool _isDigit(String c) => c.isNotEmpty && c.codeUnitAt(0) >= 0x30 && c.codeUnitAt(0) <= 0x39;

bool _isHighSurrogate(int cu) => cu >= 0xD800 && cu <= 0xDBFF;
bool _isLowSurrogate(int cu) => cu >= 0xDC00 && cu <= 0xDFFF;

String _charAt(String text, int index) {
  final cu = text.codeUnitAt(index);
  if (_isHighSurrogate(cu) && index + 1 < text.length && _isLowSurrogate(text.codeUnitAt(index + 1))) {
    return text.substring(index, index + 2);
  }
  return text[index];
}

/// (ii): whether a new sentence may begin with [c]. A lowercase letter — no; a capital, a digit, an opening quote
/// or bracket — yes; a letter without case (scripts without capitals) and other marks are not checked by rule (ii).
bool _canStart(String c) {
  if (_isDigit(c) || _openers.contains(c)) return true;
  if (_isLetter(c)) return c == c.toUpperCase();
  return true;
}

/// Offsets of sentence starts in [text] (UTF-16 code units), ascending. The first is 0 if the text is not empty.
List<int> sentenceStarts(String text) {
  if (text.isEmpty) return const [];
  final out = <int>[0];
  for (var i = 1; i < text.length; i++) {
    final cur = text[i];
    if (_isLowSurrogate(cur.codeUnitAt(0)) && _isHighSurrogate(text.codeUnitAt(i - 1))) continue;
    if (_isSpace(cur)) continue;

    if (!_isSpace(text[i - 1])) {
      // Unambiguous non-period enders (e.g. 。！？｡؟।॥։) also terminate sentences without following whitespace.
      if (!_unambiguousNoSpaceEnders.contains(cur) && !_closers.contains(cur)) {
        var j = i - 1;
        while (j >= 0 && _closers.contains(text[j])) {
          j--;
        }
        if (j >= 0 && _unambiguousNoSpaceEnders.contains(text[j])) {
          final snapped = clampToGraphemeBoundary(text, i, roundDown: true);
          if (out.last != snapped) out.add(snapped);
        }
      }
      continue;
    }

    // Before the spaces — the end of the previous sentence?
    var j = i - 1;
    while (j >= 0 && _isSpace(text[j])) {
      j--;
    }
    while (j >= 0 && _closers.contains(text[j])) {
      j--;
    }
    if (j < 0 || !_enders.contains(text[j])) continue;
    // (i) a period after a one-letter word — an initial or an abbreviation, not an end.
    if (text[j] == '.' && j >= 1 && _isLetter(text[j - 1]) && (j == 1 || !_isLetter(text[j - 2]))) continue;
    // (ii) the next word starts with a capital, a digit or an opening quote; after a dash with a space — the word after
    // the dash.
    var k = i;
    if (_dashes.contains(text[k]) && k + 1 < text.length && _isSpace(text[k + 1])) {
      k++;
      while (k < text.length && _isSpace(text[k])) {
        k++;
      }
      if (k >= text.length) continue;
    }
    if (!_canStart(_charAt(text, k))) continue;
    final snapped = clampToGraphemeBoundary(text, i, roundDown: true);
    if (out.last != snapped) out.add(snapped);
  }
  return out;
}

/// The start of the sentence in which the offset [offset] lies.
int sentenceStartAt(String text, int offset) {
  var best = 0;
  for (final s in sentenceStarts(text)) {
    if (s > offset) break;
    best = s;
  }
  return best;
}

/// Sentence starts of a block — by the speech text, in `Block.text` offsets.
List<int> blockSentenceStarts(Block block) {
  final speech = speechText(block);
  return [for (final s in sentenceStarts(speech.text)) speech.toBlock(s)];
}

/// The start of the sentence of the block in which the block offset [offset] lies.
int blockSentenceStartAt(Block block, int offset) {
  var best = 0;
  for (final s in blockSentenceStarts(block)) {
    if (s > offset) break;
    best = s;
  }
  return best;
}
