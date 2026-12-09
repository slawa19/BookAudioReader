// Pure-Dart UAX #9 paragraph direction detection and extended grapheme boundary helpers (Spec 006, R14b).

enum BookTextDirection { ltr, rtl }

final _letterPattern = RegExp(r'\p{L}', unicode: true);
final _markPattern = RegExp(r'\p{M}', unicode: true);

bool _isStrongRtlCodePoint(int cp) {
  if (cp == 0x200F || cp == 0x061C) return true;
  // Hebrew
  if (cp >= 0x0590 && cp <= 0x05FF) {
    if ((cp >= 0x0591 && cp <= 0x05BD) ||
        cp == 0x05BF ||
        cp == 0x05C1 ||
        cp == 0x05C2 ||
        cp == 0x05C4 ||
        cp == 0x05C5 ||
        cp == 0x05C7) {
      return false;
    }
    return true;
  }
  // Arabic
  if (cp >= 0x0600 && cp <= 0x06FF) {
    if ((cp >= 0x0600 && cp <= 0x0605) ||
        cp == 0x060C ||
        (cp >= 0x0610 && cp <= 0x061A) ||
        (cp >= 0x064B && cp <= 0x065F) ||
        (cp >= 0x0660 && cp <= 0x066C) ||
        cp == 0x0670 ||
        (cp >= 0x06D6 && cp <= 0x06ED) ||
        (cp >= 0x06F0 && cp <= 0x06F9)) {
      return false;
    }
    return true;
  }
  // Syriac
  if (cp >= 0x0700 && cp <= 0x074F) {
    return cp != 0x0711 && (cp < 0x0730 || cp > 0x074A);
  }
  // Arabic Supplement
  if (cp >= 0x0750 && cp <= 0x077F) return true;
  // Thaana
  if (cp >= 0x0780 && cp <= 0x07BF) return cp < 0x07A6 || cp > 0x07B0;
  // NKo
  if (cp >= 0x07C0 && cp <= 0x07FF) return cp < 0x07EB || cp > 0x07F3;
  // Samaritan & Mandaic
  if (cp >= 0x0800 && cp <= 0x085F) {
    return (cp < 0x0816 || cp > 0x082D) && (cp < 0x0859 || cp > 0x085B);
  }
  // Arabic Extended-A / Extended-B
  if (cp >= 0x0870 && cp <= 0x08D2) return true;
  // Arabic & Hebrew Presentation Forms
  if (cp >= 0xFB1D && cp <= 0xFDFF) {
    return cp != 0xFB1E && cp != 0xFD3E && cp != 0xFD3F;
  }
  if (cp >= 0xFE70 && cp <= 0xFEFE) return true;
  // Supplemental RTL scripts (Imperial Aramaic .. Adlam .. Arabic Math)
  if (cp >= 0x10800 && cp <= 0x10FFF) return true;
  if (cp >= 0x1E800 && cp <= 0x1E95F) return cp < 0x1E944 || cp > 0x1E94A;
  if (cp >= 0x1EE00 && cp <= 0x1EEFF) return true;
  return false;
}

/// Returns the direction of the first strong UAX #9 character in [text], or `null` if neutral-only.
BookTextDirection? detectFirstStrongDirection(String text) {
  for (final cp in text.runes) {
    if (cp == 0x200E) return BookTextDirection.ltr;
    if (_isStrongRtlCodePoint(cp)) return BookTextDirection.rtl;
    if (cp <= 0x7F) {
      if ((cp >= 0x41 && cp <= 0x5A) || (cp >= 0x61 && cp <= 0x7A)) {
        return BookTextDirection.ltr;
      }
      continue;
    }
    if (_letterPattern.hasMatch(String.fromCharCode(cp))) {
      return BookTextDirection.ltr;
    }
  }
  return null;
}

/// Detects base paragraph direction from the first strong character, falling back to [fallback].
BookTextDirection detectTextDirection(
  String text, {
  BookTextDirection fallback = BookTextDirection.ltr,
}) =>
    detectFirstStrongDirection(text) ?? fallback;

/// Resolves per-paragraph directions across complete logical paragraphs, inheriting dominant/neighbor
/// direction for neutral-only paragraphs (digits, punctuation, images, separators).
List<BookTextDirection> resolveParagraphDirections(
  List<String> paragraphTexts, {
  BookTextDirection defaultDir = BookTextDirection.ltr,
}) {
  if (paragraphTexts.isEmpty) return const [];
  final raw = [for (final t in paragraphTexts) detectFirstStrongDirection(t)];
  var ltrCount = 0;
  var rtlCount = 0;
  for (final d in raw) {
    if (d == BookTextDirection.ltr) ltrCount++;
    if (d == BookTextDirection.rtl) rtlCount++;
  }
  final dominant = rtlCount > ltrCount ? BookTextDirection.rtl : defaultDir;

  final resolved = List<BookTextDirection>.filled(raw.length, dominant);
  BookTextDirection? prevStrong;
  for (var i = 0; i < raw.length; i++) {
    final d = raw[i];
    if (d != null) {
      resolved[i] = d;
      prevStrong = d;
    } else if (prevStrong != null) {
      resolved[i] = prevStrong;
    }
  }
  // Fill any leading neutral paragraphs from the nearest following strong paragraph if present.
  BookTextDirection? nextStrong;
  for (var i = raw.length - 1; i >= 0; i--) {
    if (raw[i] != null) {
      nextStrong = raw[i];
    } else if (nextStrong != null) {
      // Only overwrite leading neutral entries that had no preceding strong neighbor.
      var hasPrev = false;
      for (var j = i - 1; j >= 0; j--) {
        if (raw[j] != null) {
          hasPrev = true;
          break;
        }
      }
      if (!hasPrev) resolved[i] = nextStrong;
    }
  }
  return resolved;
}

bool _isExtend(int cp) {
  if ((cp >= 0xFE00 && cp <= 0xFE0F) ||
      (cp >= 0xE0100 && cp <= 0xE01EF) ||
      (cp >= 0x1F3FB && cp <= 0x1F3FF) ||
      (cp >= 0xE0020 && cp <= 0xE007F) ||
      cp == 0x200C ||
      cp == 0x200D) {
    return true;
  }
  if (cp <= 0x02FF) return false;
  return _markPattern.hasMatch(String.fromCharCode(cp));
}

bool _isRegionalIndicator(int cp) => cp >= 0x1F1E6 && cp <= 0x1F1FF;

int _hangulType(int cp) {
  if ((cp >= 0x1100 && cp <= 0x115F) || (cp >= 0xA960 && cp <= 0xA97C)) return 1; // L
  if ((cp >= 0x1160 && cp <= 0x11A7) || (cp >= 0xD7B0 && cp <= 0xD7C6)) return 2; // V
  if ((cp >= 0x11A8 && cp <= 0x11FF) || (cp >= 0xD7CB && cp <= 0xD7FB)) return 3; // T
  if (cp >= 0xAC00 && cp <= 0xD7A3) return (cp - 0xAC00) % 28 == 0 ? 4 : 5; // LV : LVT
  return 0;
}

bool _isEmojiBase(int cp) =>
    (cp >= 0x1F300 && cp <= 0x1FAFF) ||
    (cp >= 0x2600 && cp <= 0x27BF) ||
    (cp >= 0x2300 && cp <= 0x23FF) ||
    cp == 0x203C ||
    cp == 0x2049 ||
    cp == 0x2122 ||
    cp == 0x2139 ||
    (cp >= 0x2194 && cp <= 0x21AA) ||
    (cp >= 0x2B00 && cp <= 0x2BFF) ||
    cp == 0x3030 ||
    cp == 0x303D ||
    cp == 0x3297 ||
    cp == 0x3299 ||
    cp == 0x00A9 ||
    cp == 0x00AE;

/// Returns ascending UTF-16 code unit start offsets for extended grapheme clusters in [text].
List<int> graphemeClusterStarts(String text) {
  if (text.isEmpty) return const [];
  final starts = <int>[];
  var offset = 0;
  var prevCp = -1;
  var prevHangul = 0;
  var oddRi = false;
  var inEmojiZwj = false;

  for (final cp in text.runes) {
    final step = cp > 0xFFFF ? 2 : 1;
    final hangul = _hangulType(cp);
    final emojiBase = _isEmojiBase(cp);
    var breakHere = false;
    if (starts.isEmpty) {
      breakHere = true;
    } else if (prevCp == 0x0D && cp == 0x0A) {
      breakHere = false;
    } else if (_isExtend(cp)) {
      breakHere = false;
    } else if (prevCp == 0x200D && inEmojiZwj && emojiBase) {
      breakHere = false;
    } else if ((prevHangul == 1 && (hangul == 1 || hangul == 2 || hangul == 4 || hangul == 5)) ||
        ((prevHangul == 2 || prevHangul == 4) && (hangul == 2 || hangul == 3)) ||
        ((prevHangul == 3 || prevHangul == 5) && hangul == 3)) {
      breakHere = false;
    } else if (_isRegionalIndicator(cp) && oddRi) {
      breakHere = false;
    } else {
      breakHere = true;
    }

    if (breakHere) {
      starts.add(offset);
      oddRi = _isRegionalIndicator(cp);
      inEmojiZwj = emojiBase;
    } else {
      oddRi = _isRegionalIndicator(cp) ? !oddRi : false;
      if (cp == 0x200D) {
        // Retain inEmojiZwj only if an emoji sequence preceded Extend* ZWJ.
      } else if (emojiBase || _isExtend(cp)) {
        inEmojiZwj = inEmojiZwj || emojiBase;
      } else {
        inEmojiZwj = false;
      }
    }

    prevCp = cp;
    prevHangul = hangul;
    offset += step;
  }
  return starts;
}

/// Clamps UTF-16 [offset] inside [text] onto the nearest extended grapheme cluster boundary
/// (`roundDown` -> cluster start; `!roundDown` -> cluster end).
int clampToGraphemeBoundary(String text, int offset, {required bool roundDown}) {
  final c = offset.clamp(0, text.length);
  if (c <= 0 || c >= text.length) return c;
  final starts = graphemeClusterStarts(text);
  for (var i = 0; i < starts.length; i++) {
    final s = starts[i];
    if (s == c) return c;
    if (s > c) {
      return roundDown ? starts[i - 1] : s;
    }
  }
  return roundDown ? starts.last : text.length;
}
