import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../book/bidi.dart';
import '../book/model.dart';
import '../reader/page_style.dart';
import '../reader/pagination.dart';
import '../translation/quotes.dart';
import 'common.dart';

typedef FragmentPickerResult = ({
  QuoteSpan primary,
  QuoteSpan? secondary,
  bool primaryChanged,
  bool secondaryChanged,
});

/// Full-screen continuous-text selector for refining quote boundaries via tap-on-word or teardrop handle drag.
class QuoteFragmentPickerScreen extends StatefulWidget {
  const QuoteFragmentPickerScreen({
    super.key,
    required this.book,
    required this.initialPrimarySpan,
    this.initialSecondarySpan,
    this.translatedBlocks = const {},
    this.useTranslationForPrimary = false,
    this.bilingual = false,
  });

  final Book book;
  final QuoteSpan initialPrimarySpan;
  final QuoteSpan? initialSecondarySpan;
  final Map<int, Block> translatedBlocks;
  final bool useTranslationForPrimary;
  final bool bilingual;

  @override
  State<QuoteFragmentPickerScreen> createState() => _QuoteFragmentPickerScreenState();
}

class _MeasuredBlock {
  const _MeasuredBlock({
    required this.blockIndex,
    required this.text,
    required this.top,
    required this.height,
    required this.painter,
    required this.textDirection,
  });

  final int blockIndex;
  final String text;
  final double top;
  final double height;
  final TextPainter painter;
  final TextDirection textDirection;
}

class _QuoteFragmentPickerScreenState extends State<QuoteFragmentPickerScreen> {
  static const double _hPad = 24.0;
  static const double _blockGap = 14.0;

  final GlobalKey _canvasKey = GlobalKey();
  late QuoteSpan _primarySpan;
  QuoteSpan? _secondarySpan;
  bool _primaryChanged = false;
  bool _secondaryChanged = false;
  bool _editingSecondary = false;
  late int _windowStart;
  late int _windowEnd;
  final ScrollController _scrollController = ScrollController();
  bool _needsScrollToSelection = true;
  bool? _draggingStartHandle;
  ({String word, Offset pos})? _dragLoupe;

  List<_MeasuredBlock> _measured = const [];
  double _measuredWidth = -1;
  TextScaler? _measuredScaler;
  int _measuredVersion = -1;
  int _layoutVersion = 0;

  @override
  void initState() {
    super.initState();
    _primarySpan = widget.initialPrimarySpan.normalized();
    _secondarySpan = widget.initialSecondarySpan?.normalized();
    _resetWindowForActiveSpan();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _disposePainters();
    super.dispose();
  }

  void _disposePainters() {
    for (final m in _measured) {
      m.painter.dispose();
    }
    _measured = const [];
  }

  QuoteSpan get _activeSpan => (_editingSecondary ? (_secondarySpan ?? _primarySpan) : _primarySpan).normalized();

  bool get _activeUsesTranslation => !_editingSecondary && widget.useTranslationForPrimary;

  void _resetWindowForActiveSpan() {
    final s = _activeSpan;
    _windowStart = math.max(0, s.startBlock - 2);
    _windowEnd = math.min(widget.book.blocks.length - 1, s.endBlock + 2);
    _needsScrollToSelection = true;
    _layoutVersion++;
  }

  void _setActiveSpan(QuoteSpan next) {
    final norm = next.normalized();
    if (_editingSecondary) {
      if (_secondarySpan != norm) _secondaryChanged = true;
      _secondarySpan = norm;
    } else {
      if (_primarySpan != norm) _primaryChanged = true;
      _primarySpan = norm;
    }
  }

  List<_MeasuredBlock> _ensureMeasured(double columnWidth, TextScaler scaler, TextStyle style) {
    if (_measuredWidth == columnWidth && _measuredScaler == scaler && _measuredVersion == _layoutVersion) {
      return _measured;
    }
    _disposePainters();
    final visibleBlocks = <(int index, String text)>[];
    for (var b = _windowStart; b <= _windowEnd && b < widget.book.blocks.length; b++) {
      final orig = widget.book.blocks[b];
      if (!orig.isSpoken || orig.text.trim().isEmpty) continue;
      final blk = _activeUsesTranslation ? (widget.translatedBlocks[b] ?? orig) : orig;
      if (blk.text.trim().isEmpty) continue;
      visibleBlocks.add((b, blk.text));
    }
    final dirs = resolveParagraphDirections([for (final entry in visibleBlocks) entry.$2]);
    final out = <_MeasuredBlock>[];
    var y = 0.0;
    for (var i = 0; i < visibleBlocks.length; i++) {
      final (b, text) = visibleBlocks[i];
      final dir = flutterTextDirection(dirs[i]);
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: dir,
        textScaler: scaler,
      )..layout(maxWidth: columnWidth);
      out.add(_MeasuredBlock(
        blockIndex: b,
        text: text,
        top: y,
        height: painter.height,
        painter: painter,
        textDirection: dir,
      ));
      y += painter.height + _blockGap;
    }
    _measured = out;
    _measuredWidth = columnWidth;
    _measuredScaler = scaler;
    _measuredVersion = _layoutVersion;
    return out;
  }

  ({int blockIndex, int offset, String blockText})? _hitOffsetAtLocal(Offset localInCanvas) {
    if (_measured.isEmpty) return null;
    _MeasuredBlock best = _measured.first;
    var bestDy = double.infinity;
    for (final m in _measured) {
      final dy = localInCanvas.dy < m.top
          ? m.top - localInCanvas.dy
          : (localInCanvas.dy > m.top + m.height ? localInCanvas.dy - (m.top + m.height) : 0.0);
      if (dy < bestDy) {
        bestDy = dy;
        best = m;
      }
      if (dy == 0.0) break;
    }
    final rel = Offset(
      (localInCanvas.dx - _hPad).clamp(0.0, math.max(0.0, _measuredWidth)),
      (localInCanvas.dy - best.top).clamp(0.0, best.height),
    );
    final pos = best.painter.getPositionForOffset(rel);
    return (
      blockIndex: best.blockIndex,
      offset: pos.offset.clamp(0, best.text.length),
      blockText: best.text,
    );
  }

  void _onTapWord(TapUpDetails d) {
    if (_draggingStartHandle != null) return;
    final hit = _hitOffsetAtLocal(d.localPosition);
    if (hit == null) return;
    final word = wordRangeAt(hit.blockText, hit.offset);
    if (word.end <= word.start) return;
    final sel = _activeSpan;

    final tappedBeforeStart =
        hit.blockIndex < sel.startBlock || (hit.blockIndex == sel.startBlock && word.start < sel.startOffset);
    final tappedAfterEnd =
        hit.blockIndex > sel.endBlock || (hit.blockIndex == sel.endBlock && word.end > sel.endOffset);

    late QuoteSpan candidate;
    if (tappedBeforeStart) {
      candidate = QuoteSpan(
        startBlock: hit.blockIndex,
        startOffset: word.start,
        endBlock: sel.endBlock,
        endOffset: sel.endOffset,
      );
    } else if (tappedAfterEnd) {
      candidate = QuoteSpan(
        startBlock: sel.startBlock,
        startOffset: sel.startOffset,
        endBlock: hit.blockIndex,
        endOffset: word.end,
      );
    } else {
      // Inside selection: shift the closer edge to the tapped word.
      final activeTranslations = _activeUsesTranslation ? widget.translatedBlocks : const <int, Block>{};
      final toStart = extractQuoteText(
        widget.book,
        QuoteSpan(startBlock: sel.startBlock, startOffset: sel.startOffset, endBlock: hit.blockIndex, endOffset: word.start),
        translatedBlocks: activeTranslations,
      ).displayText.length;
      final toEnd = extractQuoteText(
        widget.book,
        QuoteSpan(startBlock: hit.blockIndex, startOffset: word.end, endBlock: sel.endBlock, endOffset: sel.endOffset),
        translatedBlocks: activeTranslations,
      ).displayText.length;
      if (toStart <= toEnd) {
        candidate = QuoteSpan(
          startBlock: hit.blockIndex,
          startOffset: word.start,
          endBlock: sel.endBlock,
          endOffset: sel.endOffset,
        );
      } else {
        candidate = QuoteSpan(
          startBlock: sel.startBlock,
          startOffset: sel.startOffset,
          endBlock: hit.blockIndex,
          endOffset: word.end,
        );
      }
    }

    final activeTranslations = _activeUsesTranslation ? widget.translatedBlocks : const <int, Block>{};
    final extracted = extractQuoteText(widget.book, candidate, translatedBlocks: activeTranslations);
    if (extracted.displayText.isEmpty) return;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _setActiveSpan(extracted.clampedSpan));
  }

  void _applyDragHandle(Offset globalPosition) {
    var isStart = _draggingStartHandle;
    if (isStart == null) return;
    final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final localInCanvas = box.globalToLocal(globalPosition);
    final hit = _hitOffsetAtLocal(localInCanvas - const Offset(0, 24));
    if (hit == null) return;

    final sel = _activeSpan;
    var snapped = snapWordOffset(hit.blockText, hit.offset, isStart: isStart);
    var nextStartB = isStart ? hit.blockIndex : sel.startBlock;
    var nextStartO = isStart ? snapped : sel.startOffset;
    var nextEndB = isStart ? sel.endBlock : hit.blockIndex;
    var nextEndO = isStart ? sel.endOffset : snapped;

    if (isStart && (nextStartB > sel.endBlock || (nextStartB == sel.endBlock && nextStartO >= sel.endOffset))) {
      isStart = false;
      snapped = snapWordOffset(hit.blockText, hit.offset, isStart: false);
      nextStartB = sel.endBlock;
      nextStartO = sel.endOffset;
      nextEndB = hit.blockIndex;
      nextEndO = snapped;
    } else if (!isStart &&
        (nextEndB < sel.startBlock || (nextEndB == sel.startBlock && nextEndO <= sel.startOffset))) {
      isStart = true;
      snapped = snapWordOffset(hit.blockText, hit.offset, isStart: true);
      nextStartB = hit.blockIndex;
      nextStartO = snapped;
      nextEndB = sel.startBlock;
      nextEndO = sel.startOffset;
    }

    final candidate = QuoteSpan(
      startBlock: nextStartB,
      startOffset: nextStartO,
      endBlock: nextEndB,
      endOffset: nextEndO,
    );
    final activeTranslations = _activeUsesTranslation ? widget.translatedBlocks : const <int, Block>{};
    final extracted = extractQuoteText(widget.book, candidate, translatedBlocks: activeTranslations);
    if (extracted.displayText.isEmpty) return;
    if (extracted.clampedSpan != sel) {
      unawaited(HapticFeedback.selectionClick());
    }
    final word = wordRangeAt(hit.blockText, hit.offset);
    final label = hit.blockText.substring(word.start, word.end).trim();
    setState(() {
      _draggingStartHandle = isStart;
      _setActiveSpan(extracted.clampedSpan);
      _dragLoupe = label.isEmpty ? null : (word: label, pos: localInCanvas);
    });
  }

  void _expandBefore() {
    if (_windowStart <= 0) return;
    setState(() {
      _windowStart = math.max(0, _windowStart - 3);
      _layoutVersion++;
    });
  }

  void _expandAfter() {
    if (_windowEnd >= widget.book.blocks.length - 1) return;
    setState(() {
      _windowEnd = math.min(widget.book.blocks.length - 1, _windowEnd + 3);
      _layoutVersion++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final activeTranslations = _activeUsesTranslation ? widget.translatedBlocks : const <int, Block>{};
    final activeSpan = _activeSpan;
    final charCount = extractQuoteText(widget.book, activeSpan, translatedBlocks: activeTranslations).displayText.length;
    final bodyStyle = TextStyle(
      fontFamily: bookFontFamily,
      fontSize: 16,
      height: 1.55,
      color: scheme.onSurface,
    );
    final scaler = MediaQuery.textScalerOf(context);

    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        title: Text(l10n.quoteFragmentTitle),
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.bilingual)
              ColoredBox(
                color: scheme.surfaceContainerLow,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Center(
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        ChoiceChip(
                          key: const Key('fragment-lang-translation'),
                          label: Text(l10n.viewTranslation),
                          selected: !_editingSecondary,
                          onSelected: (_) {
                            setState(() {
                              _editingSecondary = false;
                              _draggingStartHandle = null;
                              _dragLoupe = null;
                              _resetWindowForActiveSpan();
                            });
                          },
                        ),
                        ChoiceChip(
                          key: const Key('fragment-lang-original'),
                          label: Text(l10n.viewOriginal),
                          selected: _editingSecondary,
                          onSelected: (_) {
                            setState(() {
                              _editingSecondary = true;
                              _draggingStartHandle = null;
                              _dragLoupe = null;
                              _resetWindowForActiveSpan();
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ColoredBox(
              color: scheme.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                child: Text(
                  l10n.quoteFragmentHint,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final textWidth = math.max(120.0, constraints.maxWidth - _hPad * 2);
                  final items = _ensureMeasured(textWidth, scaler, bodyStyle);
                  final totalHeight = items.isEmpty ? 48.0 : items.last.top + items.last.height + 44.0;

                  final hlRects = <Rect>[];
                  ({Rect rect, TextDirection dir})? firstBox;
                  ({Rect rect, TextDirection dir})? lastBox;
                  for (final item in items) {
                    if (item.blockIndex < activeSpan.startBlock || item.blockIndex > activeSpan.endBlock) continue;
                    final s = item.blockIndex == activeSpan.startBlock ? activeSpan.startOffset : 0;
                    final e = item.blockIndex == activeSpan.endBlock ? activeSpan.endOffset : item.text.length;
                    if (e <= s) continue;
                    for (final box in item.painter.getBoxesForSelection(TextSelection(baseOffset: s, extentOffset: e))) {
                      final r = box.toRect().shift(Offset(_hPad, item.top));
                      hlRects.add(r);
                      final entry = (rect: r, dir: box.direction);
                      firstBox ??= entry;
                      lastBox = entry;
                    }
                  }

                  if (_needsScrollToSelection && firstBox != null) {
                    _needsScrollToSelection = false;
                    final headerOffset = _windowStart > 0 ? 52.0 : 0.0;
                    final targetY = math.max(0.0, 12.0 + headerOffset + firstBox.rect.top - 48.0);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!mounted || !_scrollController.hasClients) return;
                      final maxExtent = _scrollController.position.maxScrollExtent;
                      _scrollController.jumpTo(targetY.clamp(0.0, maxExtent));
                    });
                  }

                  return SingleChildScrollView(
                    controller: _scrollController,
                    physics: _draggingStartHandle == null
                        ? const AlwaysScrollableScrollPhysics()
                        : const NeverScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(top: 12, bottom: 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_windowStart > 0)
                          Center(
                            child: TextButton.icon(
                              key: const Key('fragment-expand-before'),
                              onPressed: _expandBefore,
                              icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                              label: Text(l10n.quoteLoadEarlierParagraph),
                            ),
                          ),
                        GestureDetector(
                          key: _canvasKey,
                          behavior: HitTestBehavior.opaque,
                          onTapUp: _onTapWord,
                          child: SizedBox(
                            width: constraints.maxWidth,
                            height: totalHeight,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                for (final r in hlRects)
                                  Positioned(
                                    left: r.left,
                                    top: r.top,
                                    width: math.max(4, r.width),
                                    height: r.height,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: scheme.primary.withValues(alpha: 0.24),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                    ),
                                  ),
                                for (final item in items)
                                  Positioned(
                                    left: _hPad,
                                    top: item.top,
                                    width: textWidth,
                                    child: RichText(
                                      text: TextSpan(text: item.text, style: bodyStyle),
                                      textDirection: item.textDirection,
                                      textScaler: scaler,
                                    ),
                                  ),
                                if (firstBox != null && lastBox != null) ...[
                                  _caret(
                                    scheme,
                                    firstBox.dir == TextDirection.rtl ? firstBox.rect.topRight : firstBox.rect.topLeft,
                                    firstBox.dir == TextDirection.rtl ? firstBox.rect.bottomRight : firstBox.rect.bottomLeft,
                                  ),
                                  _caret(
                                    scheme,
                                    lastBox.dir == TextDirection.rtl ? lastBox.rect.topLeft : lastBox.rect.topRight,
                                    lastBox.dir == TextDirection.rtl ? lastBox.rect.bottomLeft : lastBox.rect.bottomRight,
                                  ),
                                  _handle(
                                    key: const Key('fragment-handle-start'),
                                    scheme: scheme,
                                    anchor: firstBox.dir == TextDirection.rtl ? firstBox.rect.bottomRight : firstBox.rect.bottomLeft,
                                    maxWidth: constraints.maxWidth,
                                    isStart: true,
                                  ),
                                  _handle(
                                    key: const Key('fragment-handle-end'),
                                    scheme: scheme,
                                    anchor: lastBox.dir == TextDirection.rtl ? lastBox.rect.bottomLeft : lastBox.rect.bottomRight,
                                    maxWidth: constraints.maxWidth,
                                    isStart: false,
                                  ),
                                ],
                                if (_dragLoupe != null)
                                  Positioned(
                                    left: (_dragLoupe!.pos.dx - 76)
                                        .clamp(12.0, math.max(12.0, constraints.maxWidth - 164.0)),
                                    top: math.max(0.0, _dragLoupe!.pos.dy - 68),
                                    width: 152,
                                    child: IgnorePointer(
                                      child: Center(
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: scheme.surfaceContainerHigh,
                                            borderRadius: BorderRadius.circular(999),
                                            border: Border.all(color: scheme.primary, width: 1.5),
                                            boxShadow: [
                                              BoxShadow(
                                                color: scheme.shadow.withValues(alpha: 0.24),
                                                blurRadius: 10,
                                                offset: const Offset(0, 4),
                                              ),
                                            ],
                                          ),
                                          child: Text(
                                            _dragLoupe!.word,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontFamily: bookFontFamily,
                                              fontSize: 14,
                                              fontWeight: FontWeight.w700,
                                              color: scheme.onSurface,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (_windowEnd < widget.book.blocks.length - 1)
                          Center(
                            child: TextButton.icon(
                              key: const Key('fragment-expand-after'),
                              onPressed: _expandAfter,
                              icon: const Icon(Icons.arrow_downward_rounded, size: 18),
                              label: Text(l10n.quoteLoadLaterParagraph),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.surface,
                border: Border(top: BorderSide(color: scheme.outlineVariant)),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      l10n.quoteCharCount(charCount),
                      key: const Key('quote-char-count'),
                      style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 10),
                    FilledButton(
                      key: const Key('quote-fragment-done'),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      onPressed: charCount == 0
                          ? null
                          : () => Navigator.of(context).pop<FragmentPickerResult>((
                                primary: _primarySpan,
                                secondary: widget.bilingual ? _secondarySpan : null,
                                primaryChanged: _primaryChanged,
                                secondaryChanged: _secondaryChanged,
                              )),
                      child: Text(l10n.quoteDone),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _caret(ColorScheme scheme, Offset top, Offset bottom) => Positioned(
    left: top.dx - 1.25,
    top: top.dy,
    width: 2.5,
    height: math.max(12.0, bottom.dy - top.dy),
    child: IgnorePointer(
      child: DecoratedBox(decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(2))),
    ),
  );

  Widget _handle({
    required Key key,
    required ColorScheme scheme,
    required Offset anchor,
    required double maxWidth,
    required bool isStart,
  }) {
    const hitSize = 48.0;
    const knobSize = 22.0;
    final centerX = anchor.dx.clamp(hitSize / 2, math.max(hitSize / 2, maxWidth - hitSize / 2));
    return Positioned(
      left: centerX - hitSize / 2,
      top: anchor.dy - 4,
      width: hitSize,
      height: hitSize,
      child: Listener(
        onPointerDown: (_) => setState(() => _draggingStartHandle = isStart),
        onPointerUp: (_) {
          if (_draggingStartHandle != null || _dragLoupe != null) {
            setState(() {
              _draggingStartHandle = null;
              _dragLoupe = null;
            });
          }
        },
        onPointerCancel: (_) {
          if (_draggingStartHandle != null || _dragLoupe != null) {
            setState(() {
              _draggingStartHandle = null;
              _dragLoupe = null;
            });
          }
        },
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) => _applyDragHandle(d.globalPosition),
          onPanUpdate: (d) => _applyDragHandle(d.globalPosition),
          onPanEnd: (_) => setState(() {
            _draggingStartHandle = null;
            _dragLoupe = null;
          }),
          onPanCancel: () => setState(() {
            _draggingStartHandle = null;
            _dragLoupe = null;
          }),
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Transform.rotate(
                angle: math.pi / 4,
                child: Container(
                  width: knobSize,
                  height: knobSize,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.zero,
                      topRight: Radius.circular(knobSize / 2),
                      bottomLeft: Radius.circular(knobSize / 2),
                      bottomRight: Radius.circular(knobSize / 2),
                    ),
                    border: Border.all(color: scheme.onPrimary, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.shadow.withValues(alpha: 0.28),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
