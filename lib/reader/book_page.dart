import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../book/model.dart';
import 'page_style.dart';
import 'pagination.dart';

/// Page colors. Taken from the app theme by the screen and passed here so that `reader` does not depend on Material.
class PageColors {
  const PageColors({
    required this.ink,
    required this.ink2,
    required this.accent,
    required this.highlight,
    required this.rule,
  });

  final Color ink;
  final Color ink2;
  final Color accent;

  /// Highlight of the voiced or selected paragraph.
  final Color highlight;

  /// The quote line.
  final Color rule;
}

/// Selected character range inside the rendered book (`startBlock`, `startOffset` to `endBlock`, `endOffset`).
typedef PageTextSelection = ({int startBlock, int startOffset, int endBlock, int endOffset});

/// One book page: block pieces at precomputed places. Decides nothing itself.
class BookPage extends StatelessWidget {
  const BookPage({
    super.key,
    required this.book,
    required this.page,
    required this.style,
    required this.colors,
    required this.imageFor,
    this.highlightBlocks = const {},
    this.translatedBlocks = const {},
    this.textSelection,
  });

  final Book book;
  final BookPageLayout page;
  final PageStyle style;
  final PageColors colors;
  final ImageProvider Function(String imageId) imageFor;
  final Set<int> highlightBlocks;
  final Map<int, Block> translatedBlocks;
  final PageTextSelection? textSelection;

  @override
  Widget build(BuildContext context) {
    // The default style is reset: otherwise the text would inherit, for example, the Material theme's letter spacing,
    // and lines would wrap not where the pagination counted them.
    return LayoutBuilder(
      builder: (context, constraints) => DefaultTextStyle(
        style: const TextStyle(),
        child: _stack(constraints.maxWidth),
      ),
    );
  }

  Widget _stack(double columnWidth) {
    final selBoxes = <Rect>[];
    final sel = textSelection;
    if (sel != null) {
      for (final f in page.fragments) {
        if (f.secondary || f.isImage) continue;
        final block = translatedBlocks[f.block] ?? book.blocks[f.block];
        if (block.kind == BlockKind.separator) continue;
        if (f.block < sel.startBlock || f.block > sel.endBlock) continue;
        final s = f.block == sel.startBlock ? math.max(f.start, sel.startOffset) : f.start;
        final e = f.block == sel.endBlock ? math.min(f.end, sel.endOffset) : f.end;
        if (e <= s) continue;
        final tp = piecePainter(style, block, f.start, f.end, width: columnWidth);
        final shift = hasIndent(block, f.start) ? 1 : 0;
        final inset = fragmentInset(style, block);
        for (final box in tp.getBoxesForSelection(
          TextSelection(baseOffset: s - f.start + shift, extentOffset: e - f.start + shift),
        )) {
          selBoxes.add(box.toRect().shift(Offset(inset, f.top)));
        }
        tp.dispose();
      }
    }
    return Stack(
      clipBehavior: Clip.none,
      children: [
        for (final r in selBoxes)
          Positioned(
            left: r.left,
            top: r.top,
            width: math.max(4, r.width),
            height: r.height,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.accent.withValues(alpha: 0.24),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        for (final f in page.fragments)
          if (highlightBlocks.contains(f.block) && !f.isImage)
            Positioned(
              key: ValueKey('hl-${f.block}-${f.start}${f.secondary ? '-s' : ''}'),
              top: f.top - 2,
              height: f.height + 4,
              left: -8,
              right: -8,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: sel != null && !f.secondary && f.block >= sel.startBlock && f.block <= sel.endBlock
                      ? const Color(0x00000000)
                      : colors.highlight,
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
        for (final f in page.fragments)
          if ((f.secondary ? book.blocks[f.block] : (translatedBlocks[f.block] ?? book.blocks[f.block])).kind ==
              BlockKind.cite)
            Positioned(
              key: ValueKey('rule-${f.block}-${f.start}${f.secondary ? '-s' : ''}'),
              top: f.top + 2,
              height: math.max(0, f.height - 4),
              left: (f.secondary ? style.secondary : style).citeRuleX,
              width: 2,
              child: DecoratedBox(decoration: BoxDecoration(color: colors.rule)),
            ),
        for (final f in page.fragments) _fragment(f),
      ],
    );
  }

  Widget _fragment(PageFragment f) {
    final block = f.secondary ? book.blocks[f.block] : (translatedBlocks[f.block] ?? book.blocks[f.block]);
    final activeStyle = f.secondary ? style.secondary : style;
    final inkColor = f.secondary ? colors.ink2 : colors.ink;
    if (f.isImage) {
      final size = f.imageSize!;
      return Positioned(
        top: f.top,
        left: 0,
        right: 0,
        child: Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image(
              image: imageFor(block.imageId ?? ''),
              width: size.width,
              height: size.height,
              fit: BoxFit.contain,
              semanticLabel: block.text,
            ),
          ),
        ),
      );
    }
    if (block.kind == BlockKind.separator) {
      return Positioned(
        top: f.top,
        left: 0,
        right: 0,
        height: f.height,
        child: Center(
          child: Text('*  *  *',
              textScaler: TextScaler.noScaling, style: activeStyle.body.copyWith(color: colors.ink2, height: 1)),
        ),
      );
    }
    return Positioned(
      top: f.top,
      left: fragmentInset(activeStyle, block),
      right: 0,
      // RichText, like TextPainter, uses the page's explicit style. Text.rich added the system boldText
      // only when painting, although the measurement had no such weight.
      child: RichText(
        text: pieceSpan(
          activeStyle,
          block,
          f.start,
          f.end,
          color: inkColor,
          subColor: colors.ink2,
          noteColor: colors.accent,
        ),
        textAlign: pieceAlign(block),
        strutStyle: pieceStrut(activeStyle, block),
        textScaler: TextScaler.noScaling,
        softWrap: true,
      ),
    );
  }
}

/// What is under the finger on the page. Coordinates are in the text column's system.
class PageHit {
  const PageHit({this.block, this.noteId});

  final int? block;
  final String? noteId;
}

/// The smallest side of the touch area of a footnote mark (FR-R8: touch targets at least 48 dp).
const noteTarget = 48.0;

/// Finds the block and the footnote mark under point [p]. A footnote mark is small, so it is caught by an area of at
/// least [noteTarget] × [noteTarget] centered on the mark.
PageHit hitTestPage({
  required Book book,
  required BookPageLayout page,
  required PageStyle style,
  required double columnWidth,
  required Offset p,
  Map<int, Block> translatedBlocks = const {},
}) {
  int? block;
  for (final f in page.fragments) {
    if (p.dy >= f.top - 4 && p.dy <= f.top + f.height + 4) block = f.block;
  }
  // The 48 × 48 areas of neighboring marks overlap: the mark closest to the touch point opens, not the first in
  // order (gesture review decision G).
  PageHit? best;
  var bestDistance = double.infinity;
  for (final f in page.fragments) {
    final b = f.secondary ? book.blocks[f.block] : (translatedBlocks[f.block] ?? book.blocks[f.block]);
    final s = f.secondary ? style.secondary : style;
    if (f.isImage || b.kind == BlockKind.separator) continue;
    if (p.dy < f.top - noteTarget || p.dy > f.top + f.height + noteTarget) continue;
    final refs = b.spans.where((sp) => sp.style == SpanStyle.noteRef && sp.start < f.end && sp.end > f.start);
    if (refs.isEmpty) continue;
    final tp = piecePainter(s, b, f.start, f.end, width: columnWidth);
    final shift = hasIndent(b, f.start) ? 1 : 0;
    final inset = fragmentInset(s, b);
    for (final r in refs) {
      final boxes = tp.getBoxesForSelection(
          TextSelection(
            baseOffset: math.max(r.start, f.start) - f.start + shift,
            extentOffset: math.min(r.end, f.end) - f.start + shift,
          ));
      for (final box in boxes) {
        final glyph = box.toRect().shift(Offset(inset, f.top));
        final target = Rect.fromCenter(
          center: glyph.center,
          width: math.max(noteTarget, glyph.width + 16),
          height: math.max(noteTarget, glyph.height + 16),
        );
        final distance = (glyph.center - p).distance;
        if (target.contains(p) && distance < bestDistance) {
          bestDistance = distance;
          best = PageHit(block: f.block, noteId: r.noteId);
        }
      }
    }
    tp.dispose();
  }
  return best ?? PageHit(block: block);
}

/// Visual anchor points on a rendered page for custom start/end quote handles.
typedef SelectionAnchors = ({Offset startTop, Offset startBottom, Offset endTop, Offset endBottom});

/// Computes exact top/bottom points of the first and last glyphs selected on [page], or `null` if none are visible.
SelectionAnchors? selectionHandleAnchors({
  required Book book,
  required BookPageLayout page,
  required PageStyle style,
  required double columnWidth,
  required PageTextSelection selection,
  Map<int, Block> translatedBlocks = const {},
}) {
  Rect? firstBox;
  Rect? lastBox;
  for (final f in page.fragments) {
    if (f.secondary || f.isImage) continue;
    final b = translatedBlocks[f.block] ?? book.blocks[f.block];
    if (b.kind == BlockKind.separator || !b.isSpoken) continue;
    if (f.block < selection.startBlock || f.block > selection.endBlock) continue;
    final s = f.block == selection.startBlock ? math.max(f.start, selection.startOffset) : f.start;
    final e = f.block == selection.endBlock ? math.min(f.end, selection.endOffset) : f.end;
    if (e <= s) continue;
    final tp = piecePainter(style, b, f.start, f.end, width: columnWidth);
    final shift = hasIndent(b, f.start) ? 1 : 0;
    final inset = fragmentInset(style, b);
    final boxes = tp.getBoxesForSelection(
      TextSelection(baseOffset: s - f.start + shift, extentOffset: e - f.start + shift),
    );
    tp.dispose();
    for (final box in boxes) {
      final rect = box.toRect().shift(Offset(inset, f.top));
      firstBox ??= rect;
      lastBox = rect;
    }
  }
  if (firstBox == null || lastBox == null) return null;
  return (
    startTop: Offset(firstBox.left, firstBox.top),
    startBottom: Offset(firstBox.left, firstBox.bottom),
    endTop: Offset(lastBox.right, lastBox.top),
    endBottom: Offset(lastBox.right, lastBox.bottom),
  );
}

/// Resolves exact character offset under local point [p] for custom quote selection handles (Spec 004, FR-7).
({int block, int offset})? textOffsetAt({
  required Book book,
  required BookPageLayout page,
  required PageStyle style,
  required double columnWidth,
  required Offset p,
  Map<int, Block> translatedBlocks = const {},
}) {
  PageFragment? best;
  var bestVerticalDistance = double.infinity;
  for (final f in page.fragments) {
    if (f.secondary || f.isImage) continue;
    final b = translatedBlocks[f.block] ?? book.blocks[f.block];
    if (b.kind == BlockKind.separator || !b.isSpoken) continue;
    final dy = p.dy < f.top
        ? f.top - p.dy
        : (p.dy > f.top + f.height ? p.dy - (f.top + f.height) : 0.0);
    if (dy < bestVerticalDistance) {
      bestVerticalDistance = dy;
      best = f;
    }
    if (dy == 0.0) break;
  }
  if (best == null) return null;
  final b = translatedBlocks[best.block] ?? book.blocks[best.block];
  final tp = piecePainter(style, b, best.start, best.end, width: columnWidth);
  final shift = hasIndent(b, best.start) ? 1 : 0;
  final inset = fragmentInset(style, b);
  final pos = tp.getPositionForOffset(
    Offset((p.dx - inset).clamp(0, columnWidth), (p.dy - best.top).clamp(0, best.height)),
  );
  tp.dispose();
  final off = (best.start + pos.offset - shift).clamp(best.start, best.end);
  return (block: best.block, offset: off);
}
