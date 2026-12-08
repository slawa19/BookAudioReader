import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../book/model.dart';
import '../library/library.dart';
import '../playback/chapter_download.dart';
import '../reader/page_style.dart';
import '../translation/quotes.dart';
import '../tts/book_language.dart';
import '../tts/voices.dart';
import 'common.dart';
import 'services.dart';

/// Audio Quote Card Builder + Markdown exporter (Spec 004, FR-7, FR-8).
class QuoteBuilderScreen extends StatefulWidget {
  const QuoteBuilderScreen({
    super.key,
    required this.services,
    required this.book,
    required this.initialSpan,
    this.translatedBlocks = const {},
    this.translatedSpeech = const {},
    this.targetLang,
    this.spanIsTranslated = false,
    this.fullBlockSpan = false,
  });

  final AppServices services;
  final Book book;
  final QuoteSpan initialSpan;
  final Map<int, Block> translatedBlocks;
  final Map<int, String> translatedSpeech;
  final String? targetLang;
  final bool spanIsTranslated;
  final bool fullBlockSpan;

  @override
  State<QuoteBuilderScreen> createState() => _QuoteBuilderScreenState();
}

class _QuoteBuilderScreenState extends State<QuoteBuilderScreen> {
  final GlobalKey _cardBoundaryKey = GlobalKey();

  late QuoteSpan _span;
  late Map<int, Block> _translatedBlocks;
  late Map<int, String> _translatedSpeech;
  late bool _bilingual;
  late NarrationSource _audioSource;
  QuoteTheme _theme = QuoteTheme.paper;
  QuoteAspect _aspect = QuoteAspect.vertical9x16;

  late double _trimStart;
  late double _trimEnd;
  int? _secondaryTrimStart;
  int? _secondaryTrimEnd;

  bool _busy = false;
  bool _translating = false;
  String? _statusMessage;
  String? _error;

  AppServices get s => widget.services;
  Book get book => widget.book;

  String _resolvedLang(BuildContext context) =>
      widget.targetLang ??
      s.effectiveTranslationLanguage(Localizations.maybeLocaleOf(context)?.languageCode ?? 'en');

  @override
  void initState() {
    super.initState();
    _span = widget.initialSpan.normalized();
    _translatedBlocks = Map.of(widget.translatedBlocks);
    _translatedSpeech = Map.of(widget.translatedSpeech);
    final viewMode = s.library.bookViewMode(book.id);
    _bilingual = viewMode == ViewMode.bilingual;
    _audioSource = s.library.bookNarrationSource(book.id);
    _initTrimBounds();
    if (_bilingual || _audioSource == NarrationSource.translation) {
      unawaited(_ensureParentTranslation());
    }
  }

  bool get _primaryUseTranslation =>
      _bilingual ||
      s.library.bookViewMode(book.id) == ViewMode.translation ||
      _audioSource == NarrationSource.translation;

  bool get _translationReady {
    for (var b = _span.startBlock; b <= _span.endBlock && b < book.blocks.length; b++) {
      final orig = book.blocks[b];
      if (orig.isSpoken && orig.text.trim().isNotEmpty && !_translatedBlocks.containsKey(b)) {
        return false;
      }
    }
    return true;
  }

  /// Combines selected block range into editable trim bounds `[0 .. totalLen]` for fine start/end trimming.
  List<({int blockIndex, int baseOffset, int length, Block block})> _primarySegments() {
    final useTrans = _primaryUseTranslation;
    final out = <({int blockIndex, int baseOffset, int length, Block block})>[];
    var cursor = 0;
    for (var b = _span.startBlock; b <= _span.endBlock && b < book.blocks.length; b++) {
      final orig = book.blocks[b];
      if (!orig.isSpoken || orig.text.trim().isEmpty) continue;
      final blk = useTrans ? (_translatedBlocks[b] ?? orig) : orig;
      out.add((blockIndex: b, baseOffset: cursor, length: blk.text.length, block: blk));
      cursor += blk.text.length + 1;
    }
    return out;
  }

  void _initTrimBounds() {
    final segs = _primarySegments();
    if (segs.isEmpty) {
      _trimStart = 0;
      _trimEnd = 0;
      _syncSecondaryPairing();
      return;
    }
    final first = segs.first;
    final last = segs.last;
    if (widget.fullBlockSpan) {
      _trimStart = 0;
      _trimEnd = math.min(maxQuoteChars, _totalTrimLength(segs)).toDouble();
      _syncSecondaryPairing();
      return;
    }
    // Never reinterpret character offsets across languages; remap via bilingual pairing when languages differ.
    if (_primaryUseTranslation != widget.spanIsTranslated) {
      if (_span.startBlock == _span.endBlock && _translatedBlocks.containsKey(_span.startBlock)) {
        final origText = book.blocks[_span.startBlock].text;
        final transText = _translatedBlocks[_span.startBlock]!.text;
        final paired = pairBilingualQuote(
          primaryBlockText: widget.spanIsTranslated ? transText : origText,
          startOffset: _span.startOffset,
          endOffset: _span.endOffset,
          secondaryBlockText: widget.spanIsTranslated ? origText : transText,
        );
        _trimStart = paired.start.toDouble();
        _trimEnd = math.min(
          paired.end.toDouble(),
          (_trimStart + maxQuoteChars).clamp(0, _totalTrimLength(segs).toDouble()),
        );
      } else {
        _trimStart = 0;
        _trimEnd = math.min(maxQuoteChars, _totalTrimLength(segs)).toDouble();
      }
      if (_trimEnd <= _trimStart && _totalTrimLength(segs) > 0) {
        _trimStart = 0;
        _trimEnd = math.min(maxQuoteChars, _totalTrimLength(segs)).toDouble();
      }
      _syncSecondaryPairing();
      return;
    }
    final rawStart = _span.startBlock == first.blockIndex
        ? _span.startOffset.clamp(0, first.length)
        : 0;
    final rawEnd = last.baseOffset +
        (_span.endBlock == last.blockIndex ? _span.endOffset.clamp(0, last.length) : last.length);
    _trimStart = rawStart.toDouble();
    _trimEnd = math.min(rawEnd.toDouble(), (_trimStart + maxQuoteChars).clamp(0, _totalTrimLength(segs).toDouble()));
    if (_trimEnd <= _trimStart && _totalTrimLength(segs) > 0) {
      _trimStart = 0;
      _trimEnd = math.min(maxQuoteChars, _totalTrimLength(segs)).toDouble();
    }
    _syncSecondaryPairing();
  }

  int _totalTrimLength(List<({int blockIndex, int baseOffset, int length, Block block})> segs) {
    if (segs.isEmpty) return 0;
    return segs.last.baseOffset + segs.last.length;
  }

  QuoteSpan _activeSpanFromTrim(List<({int blockIndex, int baseOffset, int length, Block block})> segs) {
    if (segs.isEmpty) return _span;
    final sPos = _trimStart.round().clamp(0, _totalTrimLength(segs));
    final int maxEnd = math.min(_totalTrimLength(segs), sPos + maxQuoteChars);
    final int ePos = _trimEnd.round().clamp(sPos, maxEnd);
    var startB = segs.first.blockIndex;
    var startO = 0;
    var endB = segs.last.blockIndex;
    var endO = segs.last.length;
    for (final seg in segs) {
      if (sPos >= seg.baseOffset && sPos <= seg.baseOffset + seg.length) {
        startB = seg.blockIndex;
        startO = sPos - seg.baseOffset;
      }
      if (ePos >= seg.baseOffset && ePos <= seg.baseOffset + seg.length) {
        endB = seg.blockIndex;
        endO = ePos - seg.baseOffset;
      }
    }
    return QuoteSpan(startBlock: startB, startOffset: startO, endBlock: endB, endOffset: endO).normalized();
  }

  void _syncSecondaryPairing() {
    if (!_bilingual) {
      _secondaryTrimStart = null;
      _secondaryTrimEnd = null;
      return;
    }
    final segs = _primarySegments();
    if (segs.isEmpty) {
      _secondaryTrimStart = null;
      _secondaryTrimEnd = null;
      return;
    }
    final active = _activeSpanFromTrim(segs);
    final origText = book.blocks[active.startBlock].text;
    final transText = _translatedBlocks[active.startBlock]?.text;
    if (transText == null || origText.isEmpty) {
      _secondaryTrimStart = null;
      _secondaryTrimEnd = null;
      return;
    }
    final paired = pairBilingualQuote(
      primaryBlockText: transText,
      startOffset: active.startOffset,
      endOffset: active.startBlock == active.endBlock ? active.endOffset : transText.length,
      secondaryBlockText: origText,
    );
    _secondaryTrimStart = paired.start;
    _secondaryTrimEnd = paired.end;
  }

  Future<void> _ensureParentTranslation() async {
    final tr = s.translator;
    if (tr == null || !mounted || _translating) return;
    if (_translationReady) return;
    final lang = _resolvedLang(context);
    setState(() {
      _translating = true;
      _error = null;
    });
    try {
      for (var b = _span.startBlock; b <= _span.endBlock && b < book.blocks.length; b++) {
        if (!book.blocks[b].isSpoken || _translatedBlocks.containsKey(b)) continue;
        final ch = await tr.ensureBlockTranslated(book, b, targetLang: lang, prefetchNextWindow: false);
        if (!mounted) return;
        setState(() {
          for (final e in ch.blocks.entries) {
            final orig = book.blocks[e.key];
            _translatedBlocks[e.key] = Block(
              index: orig.index,
              kind: orig.kind,
              text: e.value.displayText,
              spans: e.value.spans,
              imageId: orig.imageId,
            );
            _translatedSpeech[e.key] = e.value.speechText;
          }
          _initTrimBounds();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _translating = false);
    }
  }

  VoiceProfile _activeProfile(BuildContext context) {
    final lang = _resolvedLang(context);
    final base = bookVoiceProfile(book, s.library, s.settings, translationLanguage: lang);
    final effectiveLang = _audioSource == NarrationSource.translation ? lang : book.language;
    return VoiceProfile(
      voiceId: base.voiceId,
      model: base.model,
      style: readingStyleFor(effectiveLang),
    );
  }

  String _speechTextForAudio(ExtractedQuote extracted, QuoteSpan active) {
    if (_audioSource == NarrationSource.translation) {
      return extracted.speechText;
    }
    // In Original view + Original audio, honor exact user selection offsets directly.
    if (!_primaryUseTranslation) {
      return extracted.speechText;
    }
    if (_bilingual && _secondaryTrimStart != null && _secondaryTrimEnd != null) {
      final origLen = book.blocks[active.startBlock].text.length;
      final sOff = _secondaryTrimStart!.clamp(0, origLen);
      final eOff = _secondaryTrimEnd!.clamp(sOff, origLen);
      return extractQuoteText(
        book,
        QuoteSpan(startBlock: active.startBlock, startOffset: sOff, endBlock: active.startBlock, endOffset: eOff),
      ).speechText;
    }
    if (active.startBlock == active.endBlock && _translatedBlocks.containsKey(active.startBlock)) {
      final origText = book.blocks[active.startBlock].text;
      final transText = _translatedBlocks[active.startBlock]!.text;
      final paired = pairBilingualQuote(
        primaryBlockText: transText,
        startOffset: active.startOffset,
        endOffset: active.endOffset,
        secondaryBlockText: origText,
      );
      return extractQuoteText(
        book,
        QuoteSpan(startBlock: active.startBlock, startOffset: paired.start, endBlock: active.startBlock, endOffset: paired.end),
      ).speechText;
    }
    return extractQuoteText(
      book,
      QuoteSpan(
        startBlock: active.startBlock,
        startOffset: 0,
        endBlock: active.endBlock,
        endOffset: book.blocks[active.endBlock].text.length,
      ),
    ).speechText;
  }

  Future<void> _copyMarkdown(ExtractedQuote quote, String? secondaryText) async {
    final md = formatQuoteMarkdown(
      primaryText: quote.displayText,
      secondaryText: _bilingual ? secondaryText : null,
      bookTitle: book.title,
      author: book.author,
      chapterTitle: chapterLabel(book, book.chapterOf(_span.startBlock)),
    );
    await Clipboard.setData(ClipboardData(text: md));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(context.l10n.quoteCopied)));
  }

  Future<void> _export({required bool asMp4, required ExtractedQuote quote, required QuoteSpan active}) async {
    final resolver = s.quoteAudio;
    final exporter = s.quoteExporter;
    if (resolver == null || exporter == null || _busy || (_primaryUseTranslation && !_translationReady)) return;
    setState(() {
      _busy = true;
      _error = null;
      _statusMessage = null;
    });
    try {
      final speech = _speechTextForAudio(quote, active);
      final profile = _activeProfile(context);
      final accentColor = Theme.of(context).colorScheme.primary.toARGB32();
      final clip = await resolver.resolveQuoteAudio(book: book, speechText: speech, profile: profile);
      final audioPath = clip.filePath ?? '';
      if (asMp4) {
        final boundary = _cardBoundaryKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
        final (w, h) = _aspect.pixelSize;
        final List<int> pngBytes;
        if (boundary != null) {
          final ratio = w / math.max(1.0, boundary.size.width);
          final image = await boundary.toImage(pixelRatio: ratio);
          final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          pngBytes = byteData?.buffer.asUint8List() ?? const [];
        } else {
          pngBytes = const [];
        }
        final mp4 = await exporter.exportMp4(
          cardPngBytes: pngBytes,
          audioPath: audioPath,
          outputName: 'quote_${DateTime.now().millisecondsSinceEpoch}.mp4',
          width: w,
          height: h,
          accentColor: accentColor,
        );
        await exporter.shareFile(path: mp4, mimeType: 'video/mp4', subject: book.title);
      } else {
        final ogg = await exporter.exportOggOpus(
          audioPath: audioPath,
          outputName: 'quote_${DateTime.now().millisecondsSinceEpoch}.ogg',
        );
        await exporter.shareFile(path: ogg, mimeType: 'audio/ogg', subject: book.title);
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _statusMessage = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is PlatformException ? (e.message ?? e.code) : e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final segs = _primarySegments();
    final totalLen = _totalTrimLength(segs);
    final activeSpan = _activeSpanFromTrim(segs);
    final useTrans = _primaryUseTranslation;
    final needsTranslation = useTrans && !_translationReady;
    final needsTextTranslation = (_bilingual || s.library.bookViewMode(book.id) == ViewMode.translation) && !_translationReady;
    final extracted = extractQuoteText(
      book,
      activeSpan,
      translatedBlocks: useTrans ? _translatedBlocks : const {},
      translatedSpeechByBlock: useTrans ? _translatedSpeech : const {},
    );

    final origText = book.blocks[activeSpan.startBlock].text;
    final secondaryText = (_bilingual && _secondaryTrimStart != null && _secondaryTrimEnd != null && origText.isNotEmpty)
        ? origText.substring(
            _secondaryTrimStart!.clamp(0, origText.length),
            _secondaryTrimEnd!.clamp(_secondaryTrimStart!.clamp(0, origText.length), origText.length),
          )
        : null;

    final speech = _speechTextForAudio(extracted, activeSpan);
    final cachedAudio = speech.isNotEmpty &&
        (s.quoteAudio?.hasCachedAudio(
              bookId: book.id,
              speechText: speech,
              profile: _activeProfile(context),
            ) ??
            false);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.quoteBuilderTitle)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320, maxHeight: 340),
                child: AspectRatio(
                  aspectRatio: _aspect.ratio,
                  child: RepaintBoundary(
                    key: _cardBoundaryKey,
                    child: _QuoteCardPreview(
                      theme: _theme,
                      bookTitle: book.title,
                      author: book.author,
                      quoteText: extracted.displayText,
                      secondaryText: secondaryText,
                      watermark: l10n.quoteWatermark,
                      coverImage: s.library.shelf.where((e) => e.id == book.id).firstOrNull?.cover,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              l10n.quoteCharCount(extracted.displayText.length),
              key: const Key('quote-char-count'),
              style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (totalLen > 1) ...[
              const SizedBox(height: 4),
              RangeSlider(
                key: const Key('quote-trim-slider'),
                values: RangeValues(_trimStart.clamp(0, totalLen.toDouble()), _trimEnd.clamp(0, totalLen.toDouble())),
                min: 0,
                max: totalLen.toDouble(),
                onChanged: (v) {
                  setState(() {
                    var start = v.start;
                    var end = v.end;
                    if (end - start > maxQuoteChars) {
                      if ((start - _trimStart).abs() > (end - _trimEnd).abs()) {
                        end = math.min(totalLen.toDouble(), start + maxQuoteChars);
                      } else {
                        start = math.max(0.0, end - maxQuoteChars);
                      }
                    }
                    _trimStart = start;
                    _trimEnd = end;
                    _syncSecondaryPairing();
                  });
                },
              ),
            ],
            if (_bilingual && origText.length > 1 && _secondaryTrimStart != null && _secondaryTrimEnd != null) ...[
              Text(l10n.quoteBilingualToggle, style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
              RangeSlider(
                key: const Key('quote-secondary-trim-slider'),
                values: RangeValues(
                  _secondaryTrimStart!.clamp(0, origText.length).toDouble(),
                  _secondaryTrimEnd!.clamp(_secondaryTrimStart!.clamp(0, origText.length), origText.length).toDouble(),
                ),
                min: 0,
                max: origText.length.toDouble(),
                onChanged: (v) => setState(() {
                  _secondaryTrimStart = v.start.round();
                  _secondaryTrimEnd = v.end.round();
                }),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final entry in [
                  (QuoteTheme.cover, l10n.quoteThemeCover, 'quote-theme-cover'),
                  (QuoteTheme.paper, l10n.quoteThemePaper, 'quote-theme-paper'),
                  (QuoteTheme.indigo, l10n.quoteThemeIndigo, 'quote-theme-indigo'),
                ])
                  ChoiceChip(
                    key: Key(entry.$3),
                    label: Text(entry.$2),
                    selected: _theme == entry.$1,
                    onSelected: (_) => setState(() => _theme = entry.$1),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final entry in [
                  (QuoteAspect.vertical9x16, l10n.quoteFormatVertical, 'quote-aspect-9x16'),
                  (QuoteAspect.portrait4x5, l10n.quoteFormatPortrait, 'quote-aspect-4x5'),
                  (QuoteAspect.square1x1, l10n.quoteFormatSquare, 'quote-aspect-1x1'),
                ])
                  ChoiceChip(
                    key: Key(entry.$3),
                    label: Text(entry.$2),
                    selected: _aspect == entry.$1,
                    onSelected: (_) => setState(() => _aspect = entry.$1),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile.adaptive(
              key: const Key('quote-bilingual-switch'),
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.quoteBilingualToggle),
              value: _bilingual,
              onChanged: (v) {
                setState(() {
                  _bilingual = v;
                  _initTrimBounds();
                });
                if (v) unawaited(_ensureParentTranslation());
              },
            ),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  key: const Key('quote-audio-translation'),
                  label: Text('${l10n.narrationSource}: ${l10n.viewTranslation}'),
                  selected: _audioSource == NarrationSource.translation,
                  onSelected: (_) {
                    setState(() => _audioSource = NarrationSource.translation);
                    unawaited(_ensureParentTranslation());
                  },
                ),
                ChoiceChip(
                  key: const Key('quote-audio-original'),
                  label: Text('${l10n.narrationSource}: ${l10n.viewOriginal}'),
                  selected: _audioSource == NarrationSource.original,
                  onSelected: (_) => setState(() => _audioSource = NarrationSource.original),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              cachedAudio ? l10n.quoteAudioCached : l10n.quoteAudioCustom,
              key: const Key('quote-audio-hint'),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 6),
              Text(_statusMessage!, style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary)),
            ],
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
            ],
            const SizedBox(height: 16),
            if (_busy || _translating) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            ButtonPair(
              labels: [l10n.quoteExportVideo, l10n.quoteExportVoice],
              first: FilledButton.icon(
                key: const Key('quote-export-mp4'),
                onPressed: _busy || speech.isEmpty || needsTranslation ? null : () => _export(asMp4: true, quote: extracted, active: activeSpan),
                icon: const Icon(Icons.movie_creation_outlined),
                label: Text(l10n.quoteExportVideo),
              ),
              second: FilledButton.tonalIcon(
                key: const Key('quote-export-ogg'),
                onPressed: _busy || speech.isEmpty || needsTranslation ? null : () => _export(asMp4: false, quote: extracted, active: activeSpan),
                icon: const Icon(Icons.graphic_eq_rounded),
                label: Text(l10n.quoteExportVoice),
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('quote-export-md'),
              onPressed: extracted.displayText.isEmpty || needsTextTranslation ? null : () => _copyMarkdown(extracted, secondaryText),
              icon: const Icon(Icons.code_rounded),
              label: Text(l10n.quoteExportMarkdown),
            ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuoteCardPreview extends StatelessWidget {
  const _QuoteCardPreview({
    required this.theme,
    required this.bookTitle,
    required this.author,
    required this.quoteText,
    required this.watermark,
    this.secondaryText,
    this.coverImage,
  });

  final QuoteTheme theme;
  final String bookTitle;
  final String author;
  final String quoteText;
  final String? secondaryText;
  final String watermark;
  final ImageProvider? coverImage;

  @override
  Widget build(BuildContext context) {
    final (bg, fg, muted, accent) = switch (theme) {
      QuoteTheme.paper => (const Color(0xFFF7F0E2), const Color(0xFF282017), const Color(0xFF6B5D4D), const Color(0xFF9E5A1E)),
      QuoteTheme.indigo => (const Color(0xFF14182B), const Color(0xFFF3F4FA), const Color(0xFFB5BDD8), const Color(0xFF9DB2FF)),
      QuoteTheme.cover => (const Color(0xFF2A2421), const Color(0xFFFAF6F0), const Color(0xFFD2C7BC), const Color(0xFFE0B472)),
    };

    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: bg),
          if (theme == QuoteTheme.cover && coverImage != null)
            Opacity(
              opacity: 0.28,
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Image(image: coverImage!, fit: BoxFit.cover),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  author.isEmpty ? bookTitle : '$author · $bookTitle',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontFamily: bookFontFamily, fontSize: 12, color: muted, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: SizedBox(
                          width: constraints.maxWidth,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (secondaryText != null && secondaryText!.trim().isNotEmpty) ...[
                                Text(
                                  secondaryText!.trim(),
                                  maxLines: 5,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontFamily: bookFontFamily,
                                    fontSize: 13,
                                    height: 1.35,
                                    color: muted,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                                const SizedBox(height: 8),
                              ],
                              Text(
                                '«${quoteText.trim()}»',
                                maxLines: 10,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontFamily: bookFontFamily, fontSize: 16, height: 1.45, color: fg),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < 16; i++)
                      Container(
                        width: 3,
                        height: 6.0 + (i % 4) * 4,
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        decoration: BoxDecoration(
                          color: i < 6 ? accent : muted.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  watermark,
                  key: const Key('quote-watermark'),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: muted, letterSpacing: 0.3),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
