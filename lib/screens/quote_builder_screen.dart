import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../book/bidi.dart';
import '../book/model.dart';
import '../library/library.dart';
import '../playback/chapter_download.dart';
import '../playback/narration.dart';
import '../reader/page_style.dart';
import '../reader/pagination.dart';
import '../translation/coordinator.dart';
import '../translation/engine.dart';
import '../translation/quotes.dart';
import '../tts/book_language.dart';
import '../tts/voices.dart';
import 'common.dart';
import 'quote_fragment_picker.dart';
import 'services.dart';

enum _QuoteExportFormat { mp4, ogg, png, markdown }

typedef QuoteBuilderResult = ({QuoteSpan span, bool isTranslated});

/// Audio Quote Card Builder with a calm 4-element canvas-first layout.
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
  static const double _minFontSize = 12.0;
  static const double _maxFontSize = 26.0;

  final GlobalKey _cardBoundaryKey = GlobalKey();

  late QuoteSpan _origSpan;
  QuoteSpan? _transSpan;
  QuoteSpan? _customSecondarySpan;
  late bool _cardUsesTranslation;
  late Map<int, Block> _translatedBlocks;
  late Map<int, String> _translatedSpeech;
  late bool _bilingual;
  late NarrationSource _audioSource;
  QuoteTheme _theme = QuoteTheme.paper;
  QuoteAspectChoice _aspectChoice = QuoteAspectChoice.auto;
  double? _manualFontSize;
  _QuoteExportFormat _selectedFormat = _QuoteExportFormat.mp4;

  bool _styleSheetOpen = false;
  StateSetter? _activeSheetSetState;

  bool _busy = false;
  bool _translating = false;
  String? _statusMessage;
  String? _error;

  bool _previewPreparing = false;
  bool _previewPlaying = false;
  double _previewProgress = 0.0;
  Duration _previewElapsed = Duration.zero;
  Duration _previewTotal = Duration.zero;
  int _previewSession = 0;
  StreamSubscription<({bool playing, Duration position, Duration duration, bool failed})>? _previewSub;
  StreamSubscription<ChapterUpdateEvent>? _chapterSub;
  Timer? _previewSimTimer;
  String? _localeCode;

  AppServices get s => widget.services;
  Book get book => widget.book;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _localeCode = Localizations.maybeLocaleOf(context)?.languageCode;
  }

  String _resolvedLang(BuildContext context) =>
      widget.targetLang ??
      s.effectiveTranslationLanguage(_localeCode ?? 'en');

  bool _canTranslateBook(BuildContext context) {
    if (s.translator == null) return false;
    final viewMode = s.library.bookViewMode(book.id);
    if (viewMode != ViewMode.original || _bilingual || _translatedBlocks.isNotEmpty) return true;
    return _resolvedLang(context) != book.language;
  }

  bool get _primaryUseTranslation => _bilingual || _cardUsesTranslation;

  bool get _needsTranslation => _primaryUseTranslation || _audioSource == NarrationSource.translation;

  QuoteSpan get _span {
    if (_primaryUseTranslation) {
      return _transSpan ?? _origSpan;
    }
    return _origSpan;
  }

  bool get _translationReady {
    final active = _span;
    for (var b = active.startBlock; b <= active.endBlock && b < book.blocks.length; b++) {
      final orig = book.blocks[b];
      if (orig.isSpoken && orig.text.trim().isNotEmpty && !_translatedBlocks.containsKey(b)) {
        return false;
      }
    }
    return true;
  }

  bool _isRangeTranslated(QuoteSpan range) {
    for (var b = range.startBlock; b <= range.endBlock && b < book.blocks.length; b++) {
      final orig = book.blocks[b];
      if (orig.isSpoken && orig.text.trim().isNotEmpty && !_translatedBlocks.containsKey(b)) {
        return false;
      }
    }
    return true;
  }

  QuoteSpan _fullBlockSpanFor(int blockIndex, Map<int, Block> translated) {
    final len = (translated[blockIndex] ?? book.blocks[blockIndex]).text.length;
    return extractQuoteText(
      book,
      QuoteSpan(startBlock: blockIndex, startOffset: 0, endBlock: blockIndex, endOffset: len),
      translatedBlocks: translated,
    ).clampedSpan;
  }

  QuoteSpan _deriveTranslatedFromOriginal(QuoteSpan orig) {
    if (orig.startBlock == orig.endBlock && _translatedBlocks.containsKey(orig.startBlock)) {
      final origText = book.blocks[orig.startBlock].text;
      final transText = _translatedBlocks[orig.startBlock]!.text;
      final paired = pairBilingualQuote(
        primaryBlockText: origText,
        startOffset: orig.startOffset,
        endOffset: orig.endOffset,
        secondaryBlockText: transText,
      );
      return extractQuoteText(
        book,
        QuoteSpan(startBlock: orig.startBlock, startOffset: paired.start, endBlock: orig.startBlock, endOffset: paired.end),
        translatedBlocks: _translatedBlocks,
      ).clampedSpan;
    }
    return extractQuoteText(
      book,
      QuoteSpan(
        startBlock: orig.startBlock,
        startOffset: 0,
        endBlock: orig.endBlock,
        endOffset: (_translatedBlocks[orig.endBlock] ?? book.blocks[orig.endBlock]).text.length,
      ),
      translatedBlocks: _translatedBlocks,
    ).clampedSpan;
  }

  QuoteSpan _deriveOriginalFromTranslated(QuoteSpan trans) {
    if (trans.startBlock == trans.endBlock && _translatedBlocks.containsKey(trans.startBlock)) {
      final origText = book.blocks[trans.startBlock].text;
      final transText = _translatedBlocks[trans.startBlock]!.text;
      final paired = pairBilingualQuote(
        primaryBlockText: transText,
        startOffset: trans.startOffset,
        endOffset: trans.endOffset,
        secondaryBlockText: origText,
      );
      return extractQuoteText(
        book,
        QuoteSpan(startBlock: trans.startBlock, startOffset: paired.start, endBlock: trans.startBlock, endOffset: paired.end),
      ).clampedSpan;
    }
    return extractQuoteText(
      book,
      QuoteSpan(
        startBlock: trans.startBlock,
        startOffset: 0,
        endBlock: trans.endBlock,
        endOffset: book.blocks[trans.endBlock].text.length,
      ),
    ).clampedSpan;
  }

  @override
  void initState() {
    super.initState();
    _translatedBlocks = Map.of(widget.translatedBlocks);
    _translatedSpeech = Map.of(widget.translatedSpeech);
    final viewMode = s.library.bookViewMode(book.id);
    _bilingual = viewMode == ViewMode.bilingual;
    _cardUsesTranslation = widget.spanIsTranslated || _bilingual || viewMode == ViewMode.translation;
    _audioSource = s.library.bookNarrationSource(book.id);
    _initSpans();
    _chapterSub = s.translator?.onChapterUpdated.listen(_onChapterUpdated);
    if (_needsTranslation) {
      unawaited(_ensureParentTranslation());
    }
  }

  @override
  void dispose() {
    unawaited(_chapterSub?.cancel());
    _stopAudioPreview(updateUi: false);
    super.dispose();
  }

  void _onChapterUpdated(ChapterUpdateEvent e) {
    if (!mounted || e.bookId != book.id || e.targetLang != _resolvedLang(context)) return;
    if (e.invalidated) {
      final ch = book.chapters[e.chapterIndex];
      setState(() {
        for (var i = ch.firstBlock; i < ch.endBlock; i++) {
          _translatedBlocks.remove(i);
          _translatedSpeech.remove(i);
        }
        _transSpan = null;
      });
      if (_primaryUseTranslation || _audioSource == NarrationSource.translation) {
        unawaited(_ensureParentTranslation());
      }
      return;
    }
    final firstCh = book.chapterOf(_origSpan.startBlock);
    final lastCh = book.chapterOf(_origSpan.endBlock);
    if (e.chapterIndex >= firstCh && e.chapterIndex <= lastCh) {
      unawaited(_refreshQuoteChapterFromStore(e.chapterIndex, e.targetLang, e.generation));
    }
  }

  Future<void> _refreshQuoteChapterFromStore(int chapterIndex, String lang, int eventGen) async {
    final tr = s.translator;
    if (tr == null || !mounted) return;
    final ch = await tr.store.loadChapter(
      book.id,
      chapterIndex,
      targetLang: lang,
      parserVersion: book.parserVersion,
    );
    if (!mounted || ch == null || lang != _resolvedLang(context)) return;
    if (tr.chapterGenerationOf(book.id, lang, chapterIndex) != eventGen) return;
    setState(() {
      for (final entry in ch.blocks.entries) {
        final orig = book.blocks[entry.key];
        _translatedBlocks[entry.key] = Block(
          index: orig.index,
          kind: orig.kind,
          text: entry.value.displayText,
          spans: entry.value.spans,
          imageId: orig.imageId,
        );
        _translatedSpeech[entry.key] = entry.value.speechText;
      }
      if (_transSpan == null && _isRangeTranslated(_origSpan)) {
        _transSpan = widget.fullBlockSpan
            ? _fullBlockSpanFor(_origSpan.startBlock, _translatedBlocks)
            : _deriveTranslatedFromOriginal(_origSpan);
      }
    });
  }

  void _initSpans() {
    final norm = widget.initialSpan.normalized();
    if (widget.spanIsTranslated) {
      _transSpan = widget.fullBlockSpan
          ? _fullBlockSpanFor(norm.startBlock, _translatedBlocks)
          : extractQuoteText(book, norm, translatedBlocks: _translatedBlocks).clampedSpan;
      _origSpan = _deriveOriginalFromTranslated(_transSpan!);
    } else {
      _origSpan = widget.fullBlockSpan
          ? _fullBlockSpanFor(norm.startBlock, const {})
          : extractQuoteText(book, norm).clampedSpan;
      if (_isRangeTranslated(_origSpan)) {
        _transSpan = widget.fullBlockSpan
            ? _fullBlockSpanFor(_origSpan.startBlock, _translatedBlocks)
            : _deriveTranslatedFromOriginal(_origSpan);
      }
    }
  }

  Future<void> _ensureParentTranslation() async {
    final tr = s.translator;
    if (tr == null || !mounted || _translating) return;
    if (_translationReady) {
      if (_transSpan == null && mounted) {
        setState(() => _transSpan = _deriveTranslatedFromOriginal(_origSpan));
      }
      return;
    }
    final lang = _resolvedLang(context);
    final range = _span;
    setState(() {
      _translating = true;
      _error = null;
    });
    try {
      for (var b = range.startBlock; b <= range.endBlock && b < book.blocks.length; b++) {
        if (!book.blocks[b].isSpoken || _translatedBlocks.containsKey(b)) continue;
        final ch = await tr.ensureBlockTranslated(
          book,
          b,
          targetLang: lang,
          prefetchNextWindow: false,
          interactive: true,
        );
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
          if (_transSpan == null && _isRangeTranslated(_origSpan)) {
            _transSpan = widget.fullBlockSpan
                ? _fullBlockSpanFor(_origSpan.startBlock, _translatedBlocks)
                : _deriveTranslatedFromOriginal(_origSpan);
          } else if (_transSpan != null) {
            _transSpan = extractQuoteText(book, _transSpan!, translatedBlocks: _translatedBlocks).clampedSpan;
          }
        });
      }
    } on TranslationError catch (e) {
      if (mounted && e.reason != TranslationErrorReason.cancelled) {
        setState(() => _error = e.message);
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() => _translating = false);
        _activeSheetSetState?.call(() {});
      }
    }
  }

  QuoteSpan _effectiveSecondarySpan(QuoteSpan active) {
    if (_customSecondarySpan != null) return _customSecondarySpan!;
    if (_primaryUseTranslation) return _origSpan;
    return active;
  }

  String? _secondaryDisplayText(QuoteSpan active) {
    if (!_bilingual) return null;
    final secSpan = _effectiveSecondarySpan(active);
    final extracted = extractQuoteText(book, secSpan);
    return extracted.displayText.trim().isEmpty ? null : extracted.displayText;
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
      if (_primaryUseTranslation) return extracted.speechText;
      final tSpan = _transSpan ?? (_isRangeTranslated(_origSpan) ? _deriveTranslatedFromOriginal(_origSpan) : null);
      if (tSpan == null) return '';
      return extractQuoteText(
        book,
        tSpan,
        translatedBlocks: _translatedBlocks,
        translatedSpeechByBlock: _translatedSpeech,
      ).speechText;
    }
    if (!_primaryUseTranslation) return extracted.speechText;
    final secSpan = _effectiveSecondarySpan(active);
    return extractQuoteText(book, secSpan).speechText;
  }

  QuoteBuilderResult _resultForReader() {
    if (_primaryUseTranslation) {
      return (span: _span, isTranslated: _translationReady);
    }
    return (span: _origSpan, isTranslated: false);
  }

  _CardLayoutMetrics _computeCardMetrics({
    required String quoteText,
    required String? secondaryText,
  }) {
    final fit4x5 = _maxFittingFontSize(quoteText, secondaryText, QuoteAspect.portrait4x5);
    final resolvedAspect = switch (_aspectChoice) {
      QuoteAspectChoice.auto => fit4x5 >= 17.0 ? QuoteAspect.portrait4x5 : QuoteAspect.vertical9x16,
      QuoteAspectChoice.vertical9x16 => QuoteAspect.vertical9x16,
      QuoteAspectChoice.portrait4x5 => QuoteAspect.portrait4x5,
      QuoteAspectChoice.square1x1 => QuoteAspect.square1x1,
    };
    final maxFit = resolvedAspect == QuoteAspect.portrait4x5
        ? fit4x5
        : _maxFittingFontSize(quoteText, secondaryText, resolvedAspect);
    final effectiveSize = _manualFontSize == null
        ? maxFit
        : _manualFontSize!.clamp(_minFontSize, math.max(_minFontSize, maxFit.floorToDouble())).toDouble();
    final layout = _measureCardBody(quoteText, secondaryText, resolvedAspect, effectiveSize);
    final missingChars = layout.fits || quoteText.isEmpty
        ? 0
        : math.max(20, ((quoteText.length * ((layout.neededH - layout.availH) / layout.neededH)) / 10).round() * 10);
    return _CardLayoutMetrics(
      aspect: resolvedAspect,
      autoSize: maxFit,
      maxFitSize: maxFit,
      fontSize: effectiveSize,
      fits: layout.fits,
      centered: layout.centered,
      missingChars: missingChars,
      cardHeight: layout.cardHeight,
      padX: layout.padX,
      padTop: layout.padTop,
      padBottom: layout.padBottom,
    );
  }

  static double _maxFittingFontSize(String quoteText, String? secondaryText, QuoteAspect aspect) {
    for (var fs = _maxFontSize; fs >= _minFontSize; fs -= 0.5) {
      if (_measureCardBody(quoteText, secondaryText, aspect, fs).fits) return fs;
    }
    return _minFontSize;
  }

  static ({bool fits, bool centered, double neededH, double availH, double cardHeight, double padX, double padTop, double padBottom})
      _measureCardBody(String quoteText, String? secondaryText, QuoteAspect aspect, double fontSize) {
    const baseW = 360.0;
    final baseH = (baseW / aspect.ratio).roundToDouble();
    final padX = fontSize >= 22 ? 28.0 : (fontSize >= 16 ? 24.0 : 20.0);
    final padTop = fontSize >= 22 ? 30.0 : 24.0;
    final padBottom = aspect == QuoteAspect.square1x1 ? 6.0 : (aspect == QuoteAspect.portrait4x5 ? 8.0 : 10.0);
    // Reserve footer band around QuoteMediaExporter's animated waveform/progress strip (0.847..0.910).
    final footerH = math.max(80.0, (baseH * 0.22).roundToDouble());
    const bodyFooterGap = 8.0;
    final availW = baseW - padX * 2;
    final availH = baseH - padTop - padBottom - footerH - bodyFooterGap;

    var neededH = 0.0;
    final sec = secondaryText?.trim();
    if (sec != null && sec.isNotEmpty) {
      final secDir = flutterTextDirection(detectTextDirection(sec));
      final secTp = TextPainter(
        text: TextSpan(
          text: sec,
          style: TextStyle(
            fontFamily: bookFontFamily,
            fontSize: math.max(10.5, fontSize * 0.84),
            height: 1.34,
            fontStyle: FontStyle.italic,
          ),
        ),
        textDirection: secDir,
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: math.max(40.0, availW - 14.0));
      neededH += secTp.height + 14.0;
      secTp.dispose();
    }

    final trimmedMain = quoteText.trim();
    final mainDir = flutterTextDirection(detectTextDirection(trimmedMain));
    final mainTp = TextPainter(
      text: TextSpan(
        text: trimmedMain,
        style: TextStyle(
          fontFamily: bookFontFamily,
          fontSize: fontSize,
          height: 1.38,
        ),
      ),
      textDirection: mainDir,
      textScaler: TextScaler.noScaling,
    )..layout(maxWidth: availW);
    neededH += mainTp.height;
    mainTp.dispose();

    final fits = neededH <= availH + 0.5;
    final centered = fits && neededH <= availH * 0.72;
    return (
      fits: fits,
      centered: centered,
      neededH: neededH,
      availH: availH,
      cardHeight: baseH,
      padX: padX,
      padTop: padTop,
      padBottom: padBottom,
    );
  }

  void _refreshSheetUi() {
    _activeSheetSetState?.call(() {});
  }

  void _stopAudioPreview({bool updateUi = true}) {
    _previewSession++;
    _previewSub?.cancel();
    _previewSub = null;
    _previewSimTimer?.cancel();
    _previewSimTimer = null;
    unawaited(s.quotePreviewPlayer?.stop());
    if (!updateUi || !mounted) {
      _previewPreparing = false;
      _previewPlaying = false;
      _previewProgress = 0.0;
      _previewElapsed = Duration.zero;
      return;
    }
    setState(() {
      _previewPreparing = false;
      _previewPlaying = false;
      _previewProgress = 0.0;
      _previewElapsed = Duration.zero;
    });
    _refreshSheetUi();
  }

  Future<void> _toggleAudioPreview({
    required ExtractedQuote extracted,
    required QuoteSpan activeSpan,
  }) async {
    if (_previewPreparing) return;
    if (_previewPlaying) {
      _stopAudioPreview();
      return;
    }
    final resolver = s.quoteAudio;
    final speech = _speechTextForAudio(extracted, activeSpan);
    if (resolver == null || speech.isEmpty || (_audioSource == NarrationSource.translation && !_translationReady)) return;

    if (s.narration.isActive && s.narration.state != NarrationState.paused) {
      s.narration.pause();
    }
    s.sampler.stop();

    final session = ++_previewSession;
    setState(() {
      _previewPreparing = true;
      _error = null;
      _previewProgress = 0.0;
      _previewElapsed = Duration.zero;
    });
    _refreshSheetUi();

    try {
      final clip = await resolver.resolveQuoteAudio(
        book: book,
        speechText: speech,
        profile: _activeProfile(context),
      );
      if (!mounted || session != _previewSession) return;

      final player = s.quotePreviewPlayer;
      final path = clip.filePath;
      if (player != null && path != null && path.isNotEmpty) {
        _previewSub?.cancel();
        _previewSub = player.events.listen((event) {
          if (!mounted || session != _previewSession) return;
          if (!event.playing || event.failed) {
            _stopAudioPreview();
          } else {
            final total = event.duration > Duration.zero ? event.duration : _previewTotal;
            final frac = total.inMilliseconds > 0
                ? (event.position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0)
                : 0.0;
            setState(() {
              _previewElapsed = event.position;
              _previewTotal = total;
              _previewProgress = frac;
            });
            _refreshSheetUi();
          }
        });
        final total = await player.playFile(path, fallbackDuration: clip.duration);
        if (!mounted || session != _previewSession) return;
        setState(() {
          _previewPreparing = false;
          _previewPlaying = true;
          _previewElapsed = Duration.zero;
          _previewTotal = total;
        });
        _refreshSheetUi();
      } else {
        // Prototype / fake test fallback when no native audio file exists on disk.
        final total = clip.duration;
        setState(() {
          _previewPreparing = false;
          _previewPlaying = true;
          _previewElapsed = Duration.zero;
          _previewTotal = total;
        });
        _refreshSheetUi();
        const step = Duration(milliseconds: 100);
        _previewSimTimer = Timer.periodic(step, (_) {
          if (!mounted || session != _previewSession) return;
          final next = _previewElapsed + step;
          if (next >= total) {
            _stopAudioPreview();
            return;
          }
          setState(() {
            _previewElapsed = next;
            _previewProgress = (next.inMilliseconds / math.max(1, total.inMilliseconds)).clamp(0.0, 1.0);
          });
          _refreshSheetUi();
        });
      }
    } catch (e) {
      if (!mounted || session != _previewSession) return;
      setState(() {
        _previewPreparing = false;
        _previewPlaying = false;
        _error = e is PlatformException ? (e.message ?? e.code) : e.toString();
      });
      _refreshSheetUi();
    }
  }

  Future<List<int>> _captureCardPng(QuoteAspect aspect) async {
    final boundary = _cardBoundaryKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    final (w, _) = aspect.pixelSize;
    if (boundary == null) return const [];
    final ratio = w / math.max(1.0, boundary.size.width);
    final image = await boundary.toImage(pixelRatio: ratio);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return byteData?.buffer.asUint8List() ?? const [];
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
    setState(() => _statusMessage = context.l10n.quoteCopied);
  }

  Future<void> _export({
    required _QuoteExportFormat format,
    required ExtractedQuote quote,
    required String? secondaryText,
    required QuoteAspect aspect,
  }) async {
    if (format == _QuoteExportFormat.markdown) {
      await _copyMarkdown(quote, secondaryText);
      return;
    }
    final exporter = s.quoteExporter;
    if (exporter == null || _busy) return;
    if (format == _QuoteExportFormat.png) {
      setState(() {
        _busy = true;
        _error = null;
        _statusMessage = null;
      });
      try {
        final pngBytes = await _captureCardPng(aspect);
        final pngPath = await exporter.exportPng(
          cardPngBytes: pngBytes,
          outputName: 'quote_${DateTime.now().millisecondsSinceEpoch}.png',
        );
        if (!mounted) return;
        await exporter.shareFile(path: pngPath, mimeType: 'image/png', subject: book.title);
        if (mounted) {
          setState(() => _busy = false);
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _busy = false;
            _error = e is PlatformException ? (e.message ?? e.code) : e.toString();
          });
        }
      }
      return;
    }

    final resolver = s.quoteAudio;
    final needsAudio = _audioSource == NarrationSource.translation && !_translationReady;
    final needsCard = format == _QuoteExportFormat.mp4 && _primaryUseTranslation && !_translationReady;
    if (resolver == null || needsAudio || needsCard) return;
    _stopAudioPreview();
    setState(() {
      _busy = true;
      _error = null;
      _statusMessage = null;
    });
    try {
      final speech = _speechTextForAudio(quote, _span);
      final profile = _activeProfile(context);
      final accentColor = Theme.of(context).colorScheme.primary.toARGB32();
      final clip = await resolver.resolveQuoteAudio(book: book, speechText: speech, profile: profile);
      final audioPath = clip.filePath ?? '';
      if (format == _QuoteExportFormat.mp4) {
        final (w, h) = aspect.pixelSize;
        final pngBytes = await _captureCardPng(aspect);
        final mp4 = await exporter.exportMp4(
          cardPngBytes: pngBytes,
          audioPath: audioPath,
          outputName: 'quote_${DateTime.now().millisecondsSinceEpoch}.mp4',
          width: w,
          height: h,
          accentColor: accentColor,
        );
        if (!mounted) return;
        await exporter.shareFile(path: mp4, mimeType: 'video/mp4', subject: book.title);
      } else {
        final ogg = await exporter.exportOggOpus(
          audioPath: audioPath,
          outputName: 'quote_${DateTime.now().millisecondsSinceEpoch}.ogg',
        );
        if (!mounted) return;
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

  Future<void> _openFragmentPicker() async {
    _stopAudioPreview();
    setState(() => _statusMessage = null);
    final activeTranslations = _primaryUseTranslation ? _translatedBlocks : const <int, Block>{};
    final result = await Navigator.of(context).push<FragmentPickerResult>(
      MaterialPageRoute(
        builder: (_) => QuoteFragmentPickerScreen(
          book: book,
          initialPrimarySpan: _span,
          initialSecondarySpan: _bilingual ? _effectiveSecondarySpan(_span) : null,
          translatedBlocks: activeTranslations,
          useTranslationForPrimary: _primaryUseTranslation,
          bilingual: _bilingual,
        ),
      ),
    );
    if (!mounted || result == null) return;
    if (!result.primaryChanged && !result.secondaryChanged) return;
    setState(() {
      if (_primaryUseTranslation) {
        if (result.secondaryChanged && result.secondary != null && !result.primaryChanged) {
          _origSpan = extractQuoteText(book, result.secondary!).clampedSpan;
          _customSecondarySpan = _origSpan;
          _transSpan = _isRangeTranslated(_origSpan) ? _deriveTranslatedFromOriginal(_origSpan) : null;
        } else {
          _transSpan = extractQuoteText(book, result.primary, translatedBlocks: activeTranslations).clampedSpan;
          if (_bilingual && result.secondaryChanged && result.secondary != null) {
            _origSpan = extractQuoteText(book, result.secondary!).clampedSpan;
            _customSecondarySpan = _origSpan;
          } else {
            _origSpan = _deriveOriginalFromTranslated(_transSpan!);
            _customSecondarySpan = null;
          }
        }
      } else {
        if (result.secondaryChanged && result.secondary != null && !result.primaryChanged && _isRangeTranslated(result.secondary!)) {
          _transSpan = extractQuoteText(book, result.secondary!, translatedBlocks: _translatedBlocks).clampedSpan;
          _origSpan = _deriveOriginalFromTranslated(_transSpan!);
          _customSecondarySpan = null;
        } else {
          _origSpan = extractQuoteText(book, result.primary).clampedSpan;
          _transSpan = _isRangeTranslated(_origSpan) ? _deriveTranslatedFromOriginal(_origSpan) : null;
          _customSecondarySpan = null;
        }
      }
      _manualFontSize = null;
    });
    if (_needsTranslation) {
      unawaited(_ensureParentTranslation());
    }
  }

  Widget _styleOptions(List<Widget> options) => LayoutBuilder(
        builder: (context, c) {
          const gap = 8.0;
          final columns = c.maxWidth < 360 || MediaQuery.textScalerOf(context).scale(1) > 1.15 ? 2 : 4;
          final width = (c.maxWidth - gap * (columns - 1)) / columns;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [for (final option in options) SizedBox(width: width, child: option)],
          );
        },
      );

  Future<void> _openStyleSheet() async {
    setState(() {
      _statusMessage = null;
      _styleSheetOpen = true;
    });
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      barrierColor: Colors.black.withValues(alpha: 0.06),
      builder: (sheetCtx) => FreshLayerGuard(
        child: StatefulBuilder(
          builder: (context, setSheetState) {
            _activeSheetSetState = setSheetState;
            final theme = Theme.of(context);
            final scheme = theme.colorScheme;
            final l10n = context.l10n;
            final useTrans = _primaryUseTranslation;
            final extracted = extractQuoteText(
              book,
              _span,
              translatedBlocks: useTrans ? _translatedBlocks : const {},
              translatedSpeechByBlock: useTrans ? _translatedSpeech : const {},
            );
            final secText = _secondaryDisplayText(_span);
            final metrics = _computeCardMetrics(quoteText: extracted.displayText, secondaryText: secText);
            final sliderMax = math.max(_minFontSize, metrics.maxFitSize.floorToDouble());
            final currentRounded = metrics.fontSize.round();
            final sizeLabel = _manualFontSize == null
                ? l10n.quoteFontSizeAuto(l10n.quoteFontSizeValue(currentRounded))
                : currentRounded >= sliderMax.round() && sliderMax > _minFontSize
                    ? '${l10n.quoteFontSizeValue(currentRounded)} · ${l10n.quoteFontSizeMaxHint}'
                    : l10n.quoteFontSizeValue(currentRounded);

            final themeTiles = [
              (QuoteTheme.paper, l10n.quoteThemePaper, 'quote-theme-paper', const Color(0xFFFAF6EE), const Color(0xFF221D17)),
              (QuoteTheme.sepia, l10n.quoteThemeSepia, 'quote-theme-sepia', const Color(0xFFF0E4CC), const Color(0xFF3A2D1F)),
              (QuoteTheme.dark, l10n.quoteThemeDark, 'quote-theme-dark', const Color(0xFF16130F), const Color(0xFFE8E0D2)),
              (QuoteTheme.cover, l10n.quoteThemeCover, 'quote-theme-cover', const Color(0xFF2D231D), const Color(0xFFFAF5EC)),
            ];

            final aspectChoices = [
              (QuoteAspectChoice.auto, l10n.quoteAspectAuto, 'quote-aspect-auto'),
              (QuoteAspectChoice.vertical9x16, '9:16', 'quote-aspect-9x16'),
              (QuoteAspectChoice.portrait4x5, '4:5', 'quote-aspect-4x5'),
              (QuoteAspectChoice.square1x1, '1:1', 'quote-aspect-1x1'),
            ];

            return SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.quoteFontSizeLabel,
                            style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurface),
                          ),
                        ),
                        Text(sizeLabel, style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
                        if (_manualFontSize != null) ...[
                          const SizedBox(width: 8),
                          TextButton(
                            key: const Key('quote-font-reset'),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 32),
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () {
                              setState(() => _manualFontSize = null);
                              setSheetState(() {});
                            },
                            child: Text(l10n.quoteResetAuto),
                          ),
                        ],
                      ],
                    ),
                    Row(
                      children: [
                        Text('A', style: TextStyle(fontFamily: bookFontFamily, fontSize: 13, color: scheme.onSurfaceVariant)),
                        Expanded(
                          child: Slider(
                            key: const Key('quote-font-slider'),
                            value: metrics.fontSize.clamp(_minFontSize, sliderMax),
                            min: _minFontSize,
                            max: sliderMax,
                            divisions: math.max(1, (sliderMax - _minFontSize).round()),
                            // ignore: deprecated_member_use
                            year2023: false,
                            onChanged: sliderMax <= _minFontSize
                                ? null
                                : (v) {
                                    setState(() {
                                      if (_aspectChoice == QuoteAspectChoice.auto) {
                                        _aspectChoice = switch (metrics.aspect) {
                                          QuoteAspect.vertical9x16 => QuoteAspectChoice.vertical9x16,
                                          QuoteAspect.portrait4x5 => QuoteAspectChoice.portrait4x5,
                                          QuoteAspect.square1x1 => QuoteAspectChoice.square1x1,
                                        };
                                      }
                                      _manualFontSize = v.roundToDouble();
                                    });
                                    setSheetState(() {});
                                  },
                          ),
                        ),
                        Text('A', style: TextStyle(fontFamily: bookFontFamily, fontSize: 21, color: scheme.onSurface)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(l10n.quoteThemeLabel, style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurface)),
                    const SizedBox(height: 8),
                    _styleOptions([
                      for (final item in themeTiles)
                        InkWell(
                          key: Key(item.$3),
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            setState(() => _theme = item.$1);
                            setSheetState(() {});
                          },
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                constraints: const BoxConstraints(minHeight: 48),
                                decoration: BoxDecoration(
                                  color: item.$4,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: _theme == item.$1 ? scheme.primary : scheme.outlineVariant,
                                    width: _theme == item.$1 ? 2.5 : 1,
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  'Аа',
                                  style: TextStyle(
                                    fontFamily: bookFontFamily,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: item.$5,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                item.$2,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: _theme == item.$1 ? scheme.primary : scheme.onSurfaceVariant,
                                  fontWeight: _theme == item.$1 ? FontWeight.w700 : FontWeight.w400,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ]),
                    const SizedBox(height: 12),
                    Text(l10n.quoteAspectLabel, style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurface)),
                    const SizedBox(height: 8),
                    _styleOptions([
                      for (final item in aspectChoices)
                        OutlinedButton(
                          key: Key(item.$3),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            backgroundColor: _aspectChoice == item.$1
                                ? scheme.primaryContainer
                                : scheme.surfaceContainerLow,
                            foregroundColor: _aspectChoice == item.$1
                                ? scheme.onPrimaryContainer
                                : scheme.onSurface,
                            side: BorderSide(
                              color: _aspectChoice == item.$1 ? scheme.primary : scheme.outlineVariant,
                            ),
                          ),
                          onPressed: () {
                            setState(() => _aspectChoice = item.$1);
                            setSheetState(() {});
                          },
                          child: Text(item.$2, maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                    ]),
                    if (_canTranslateBook(context)) ...[
                      const Divider(height: 20),
                      SwitchListTile.adaptive(
                        key: const Key('quote-bilingual-switch'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(l10n.quoteBilingualToggle),
                        subtitle: Text(l10n.quoteBilingualHint),
                        value: _bilingual,
                        onChanged: (v) {
                          _stopAudioPreview();
                          setState(() {
                            _bilingual = v;
                            _customSecondarySpan = null;
                            if (v && _transSpan == null && _isRangeTranslated(_origSpan)) {
                              _transSpan = widget.fullBlockSpan
                                  ? _fullBlockSpanFor(_origSpan.startBlock, _translatedBlocks)
                                  : _deriveTranslatedFromOriginal(_origSpan);
                            }
                          });
                          setSheetState(() {});
                          if (v) unawaited(_ensureParentTranslation());
                        },
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    _activeSheetSetState = null;
    if (mounted) setState(() => _styleSheetOpen = false);
  }

  String _formatClock(Duration d) {
    final secs = d.inSeconds.clamp(0, 3599);
    final m = secs ~/ 60;
    final rem = secs % 60;
    return '$m:${rem.toString().padLeft(2, '0')}';
  }

  Future<void> _openShareSheet() async {
    setState(() => _statusMessage = null);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetCtx) => FreshLayerGuard(
        child: StatefulBuilder(
          builder: (context, setSheetState) {
            _activeSheetSetState = setSheetState;
            final theme = Theme.of(context);
            final scheme = theme.colorScheme;
            final l10n = context.l10n;
            final useTrans = _primaryUseTranslation;
            final needsTranslation = _audioSource == NarrationSource.translation && !_translationReady;
            final needsTextTranslation = useTrans && !_translationReady;
            final extracted = extractQuoteText(
              book,
              _span,
              translatedBlocks: useTrans ? _translatedBlocks : const {},
              translatedSpeechByBlock: useTrans ? _translatedSpeech : const {},
            );
            final secondaryText = _secondaryDisplayText(_span);
            final metrics = _computeCardMetrics(quoteText: extracted.displayText, secondaryText: secondaryText);
            final speech = _speechTextForAudio(extracted, _span);
            final cachedAudio = speech.isNotEmpty &&
                (s.quoteAudio?.hasCachedAudio(
                      bookId: book.id,
                      speechText: speech,
                      profile: _activeProfile(context),
                    ) ??
                    false);

            final formats = [
              (_QuoteExportFormat.mp4, l10n.quoteExportVideo, l10n.quoteExportVideoSub, 'quote-format-mp4'),
              (_QuoteExportFormat.ogg, l10n.quoteExportVoice, l10n.quoteExportVoiceSub, 'quote-format-ogg'),
              (_QuoteExportFormat.png, l10n.quoteExportImage, l10n.quoteExportImageSub, 'quote-format-png'),
              (_QuoteExportFormat.markdown, l10n.quoteExportMarkdown, l10n.quoteExportMarkdownSub, 'quote-format-md'),
            ];

            final isAudioFormat = _selectedFormat == _QuoteExportFormat.mp4 || _selectedFormat == _QuoteExportFormat.ogg;
            final isCardFormat = _selectedFormat == _QuoteExportFormat.mp4 || _selectedFormat == _QuoteExportFormat.png;
            final blockedByOverflow = isCardFormat && !metrics.fits;

            final canConfirm = !_busy &&
                !_previewPreparing &&
                !blockedByOverflow &&
                switch (_selectedFormat) {
                  _QuoteExportFormat.mp4 =>
                    speech.isNotEmpty && extracted.displayText.isNotEmpty && !needsTranslation && !needsTextTranslation,
                  _QuoteExportFormat.ogg => speech.isNotEmpty && !needsTranslation,
                  _QuoteExportFormat.png => extracted.displayText.isNotEmpty && !needsTextTranslation,
                  _QuoteExportFormat.markdown => extracted.displayText.isNotEmpty && !needsTextTranslation,
                };

            final ctaLabel = switch (_selectedFormat) {
              _QuoteExportFormat.mp4 || _QuoteExportFormat.ogg =>
                cachedAudio ? l10n.quoteShareConfirmReady : l10n.quoteShareConfirmAudio,
              _QuoteExportFormat.png => l10n.quoteShareConfirmImage,
              _QuoteExportFormat.markdown => l10n.quoteExportMarkdown,
            };

            final previewLabel = _previewPreparing
                ? l10n.quotePreviewPreparing
                : _previewPlaying
                    ? l10n.quotePreviewPlaying(_formatClock(_previewElapsed), _formatClock(_previewTotal))
                    : cachedAudio
                        ? l10n.quotePreviewCached
                        : l10n.quotePreviewPrepare;

            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(l10n.quoteShareButton, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final entry in formats) ...[
                              InkWell(
                                key: Key(entry.$4),
                                borderRadius: BorderRadius.circular(14),
                                onTap: () {
                                  setState(() => _selectedFormat = entry.$1);
                                  setSheetState(() {});
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: _selectedFormat == entry.$1
                                        ? scheme.primaryContainer.withValues(alpha: 0.45)
                                        : null,
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: _selectedFormat == entry.$1 ? scheme.primary : scheme.outlineVariant,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        _selectedFormat == entry.$1
                                            ? Icons.radio_button_checked
                                            : Icons.radio_button_off,
                                        size: 20,
                                        color: _selectedFormat == entry.$1 ? scheme.primary : scheme.onSurfaceVariant,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(entry.$2, style: theme.textTheme.titleSmall),
                                            Text(
                                              entry.$3,
                                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                            ],
                            if (isAudioFormat) ...[
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: scheme.surfaceContainerLow,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: scheme.outlineVariant),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    if (_canTranslateBook(context)) ...[
                                      Text(
                                        l10n.narrationSource,
                                        style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                                      ),
                                      const SizedBox(height: 4),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        children: [
                                          ChoiceChip(
                                            key: const Key('quote-audio-translation'),
                                            label: Text(l10n.viewTranslation),
                                            selected: _audioSource == NarrationSource.translation,
                                            onSelected: (_) {
                                              _stopAudioPreview();
                                              setState(() {
                                                _audioSource = NarrationSource.translation;
                                                if (_transSpan == null && _isRangeTranslated(_origSpan)) {
                                                  _transSpan = _deriveTranslatedFromOriginal(_origSpan);
                                                }
                                              });
                                              setSheetState(() {});
                                              unawaited(_ensureParentTranslation());
                                            },
                                          ),
                                          ChoiceChip(
                                            key: const Key('quote-audio-original'),
                                            label: Text(l10n.viewOriginal),
                                            selected: _audioSource == NarrationSource.original,
                                            onSelected: (_) {
                                              _stopAudioPreview();
                                              setState(() => _audioSource = NarrationSource.original);
                                              setSheetState(() {});
                                            },
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                    ],
                                    OutlinedButton.icon(
                                      key: const Key('quote-audio-preview'),
                                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                                      onPressed: speech.isEmpty || needsTranslation || _previewPreparing
                                          ? null
                                          : () => unawaited(_toggleAudioPreview(extracted: extracted, activeSpan: _span)),
                                      icon: _previewPreparing
                                          ? const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(strokeWidth: 2),
                                            )
                                          : Icon(_previewPlaying ? Icons.stop_rounded : Icons.play_arrow_rounded),
                                      label: Text(previewLabel),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 6),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (blockedByOverflow) ...[
                      const SizedBox(height: 6),
                      Text(
                        l10n.quoteOverflowExportHint,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                    const SizedBox(height: 8),
                    FilledButton(
                      key: const Key('quote-share-confirm'),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      onPressed: !canConfirm
                          ? null
                          : () {
                              Navigator.of(sheetCtx).pop();
                              unawaited(
                                _export(
                                  format: _selectedFormat,
                                  quote: extracted,
                                  secondaryText: secondaryText,
                                  aspect: metrics.aspect,
                                ),
                              );
                            },
                      child: Text(ctaLabel),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    _activeSheetSetState = null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final useTrans = _primaryUseTranslation;
    final extracted = extractQuoteText(
      book,
      _span,
      translatedBlocks: useTrans ? _translatedBlocks : const {},
      translatedSpeechByBlock: useTrans ? _translatedSpeech : const {},
    );
    final secondaryText = _secondaryDisplayText(_span);
    final metrics = _computeCardMetrics(quoteText: extracted.displayText, secondaryText: secondaryText);

    return PopScope<QuoteBuilderResult>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _stopAudioPreview(updateUi: false);
        Navigator.of(context).pop(_resultForReader());
      },
      child: Scaffold(
        backgroundColor: scheme.surface,
        appBar: AppBar(
          leading: IconButton(
            tooltip: l10n.back,
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () {
              _stopAudioPreview(updateUi: false);
              Navigator.of(context).pop(_resultForReader());
            },
          ),
          title: Text(l10n.quoteBuilderTitle),
        ),
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ColoredBox(
                  color: scheme.surfaceContainerLow,
                  child: AnimatedPadding(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    padding: EdgeInsets.fromLTRB(20, _styleSheetOpen ? 8 : 12, 20, _styleSheetOpen ? 8 : 12),
                    child: Align(
                      alignment: _styleSheetOpen ? Alignment.topCenter : Alignment.center,
                      child: FittedBox(
                        fit: BoxFit.contain,
                        child: Stack(
                          children: [
                            RepaintBoundary(
                              key: _cardBoundaryKey,
                              child: SizedBox(
                                width: 360,
                                height: metrics.cardHeight,
                                child: _QuoteCardPreview(
                                  theme: _theme,
                                  bookTitle: book.title,
                                  author: book.author,
                                  quoteText: extracted.displayText,
                                  secondaryText: secondaryText,
                                  watermark: l10n.quoteWatermark,
                                  metrics: metrics,
                                  overflowBadgeText:
                                      metrics.fits ? null : l10n.quoteOverflowBadge(metrics.missingChars),
                                  coverImage: s.library.shelf.where((e) => e.id == book.id).firstOrNull?.cover,
                                ),
                              ),
                            ),
                            Positioned(
                              left: 0,
                              right: 0,
                              top: metrics.cardHeight * 0.847,
                              height: metrics.cardHeight * 0.068,
                              child: GestureDetector(
                                key: const Key('quote-wave-toggle'),
                                behavior: HitTestBehavior.opaque,
                                onTap: _busy || _translating || _previewPreparing || (_needsTranslation && !_translationReady)
                                    ? null
                                    : () => _toggleAudioPreview(extracted: extracted, activeSpan: _span),
                                child: _QuoteWaveOverlay(
                                  theme: _theme,
                                  progress: _previewPlaying ? _previewProgress : 0.0,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (!metrics.fits)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    border: Border(top: BorderSide(color: scheme.outlineVariant)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.quoteOverflowBanner,
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          key: const Key('quote-overflow-fix'),
                          style: FilledButton.styleFrom(minimumSize: const Size(0, 36)),
                          onPressed: () {
                            if (metrics.aspect != QuoteAspect.vertical9x16) {
                              setState(() {
                                _aspectChoice = QuoteAspectChoice.vertical9x16;
                                _manualFontSize = null;
                              });
                            } else {
                              unawaited(_openFragmentPicker());
                            }
                          },
                          child: Text(
                            metrics.aspect != QuoteAspect.vertical9x16
                                ? l10n.quoteSwitchVertical
                                : l10n.quoteTrimFragmentAction,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (_busy || _translating) const LinearProgressIndicator(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  child: Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
                ),
              if (_statusMessage != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  child: Text(_statusMessage!, style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary)),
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
                      ButtonPair(
                        labels: [l10n.quoteFragmentButton, l10n.quoteStyleButton],
                        first: OutlinedButton.icon(
                          key: const Key('quote-open-fragment'),
                          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                          onPressed: _busy ? null : _openFragmentPicker,
                          icon: const Icon(Icons.content_cut_rounded, size: 18),
                          label: Text(l10n.quoteFragmentButton),
                        ),
                        second: OutlinedButton.icon(
                          key: const Key('quote-open-style'),
                          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                          onPressed: _busy ? null : _openStyleSheet,
                          icon: Text(
                            'Aa',
                            style: TextStyle(
                              fontFamily: bookFontFamily,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                          label: Text(l10n.quoteStyleButton),
                        ),
                      ),
                      const SizedBox(height: 10),
                      FilledButton(
                        key: const Key('quote-open-share'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        onPressed: _busy ? null : _openShareSheet,
                        child: Text(l10n.quoteShareButton),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CardLayoutMetrics {
  const _CardLayoutMetrics({
    required this.aspect,
    required this.autoSize,
    required this.maxFitSize,
    required this.fontSize,
    required this.fits,
    required this.centered,
    required this.missingChars,
    required this.cardHeight,
    required this.padX,
    required this.padTop,
    required this.padBottom,
  });

  final QuoteAspect aspect;
  final double autoSize;
  final double maxFitSize;
  final double fontSize;
  final bool fits;
  final bool centered;
  final int missingChars;
  final double cardHeight;
  final double padX;
  final double padTop;
  final double padBottom;
}

class _QuoteCardPreview extends StatelessWidget {
  const _QuoteCardPreview({
    required this.theme,
    required this.bookTitle,
    required this.author,
    required this.quoteText,
    required this.watermark,
    required this.metrics,
    this.secondaryText,
    this.overflowBadgeText,
    this.coverImage,
  });

  final QuoteTheme theme;
  final String bookTitle;
  final String author;
  final String quoteText;
  final String watermark;
  final _CardLayoutMetrics metrics;
  final String? secondaryText;
  final String? overflowBadgeText;
  final ImageProvider? coverImage;

  @override
  Widget build(BuildContext context) {
    final (bg, fadeBg, badgeBg, fg, muted, accent, line) = switch (theme) {
      QuoteTheme.paper => (
        const Color(0xFFFAF6EE),
        const Color(0xFFFAF6EE),
        const Color(0xFFEDE5D7),
        const Color(0xFF221D17),
        const Color(0xFF675E54),
        const Color(0xFFA8431F),
        const Color(0xFFE3DBCE),
      ),
      QuoteTheme.sepia => (
        const Color(0xFFF0E4CC),
        const Color(0xFFF0E4CC),
        const Color(0xFFE6D6B8),
        const Color(0xFF3A2D1F),
        const Color(0xFF6B5A45),
        const Color(0xFF9A3D1B),
        const Color(0xFFDCCBAE),
      ),
      QuoteTheme.dark => (
        const Color(0xFF16130F),
        const Color(0xFF16130F),
        const Color(0xFF26211B),
        const Color(0xFFE8E0D2),
        const Color(0xFFA09584),
        const Color(0xFFE08A5B),
        const Color(0xFF383029),
      ),
      QuoteTheme.cover => (
        const Color(0xFF231B16),
        const Color(0xFF1B1613),
        const Color(0xFF2C231D),
        const Color(0xFFFAF5EC),
        const Color(0xFFC5B8A8),
        const Color(0xFFE08A5B),
        const Color(0x28FAF5EC),
      ),
    };

    final footerH = math.max(80.0, (metrics.cardHeight * 0.22).roundToDouble());
    final sec = secondaryText?.trim();

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
      // The style is reset so that Material's letter spacing and line height stay out of the card: the body is
      // measured separately with TextPainter. The family is still set because the card is exported as an image and
      // must not depend on the device's default font.
      child: DefaultTextStyle(
        style: const TextStyle(fontFamily: uiFontFamily),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (theme == QuoteTheme.cover)
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF2D231D), Color(0xFF191411)],
                    ),
                  ),
                )
              else
                ColoredBox(color: bg),
              if (theme == QuoteTheme.cover && coverImage != null)
                Opacity(
                  opacity: 0.24,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                    child: Image(image: coverImage!, fit: BoxFit.cover),
                  ),
                ),
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: theme == QuoteTheme.dark || theme == QuoteTheme.cover
                        ? const Color(0x1AFFFFFF)
                        : const Color(0x1A000000),
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(metrics.padX, metrics.padTop, metrics.padX, metrics.padBottom),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: ClipRect(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (metrics.centered)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: _buildTextBody(sec, fg, muted, accent),
                                  )
                                else
                                  SingleChildScrollView(
                                    physics: const NeverScrollableScrollPhysics(),
                                    child: _buildTextBody(sec, fg, muted, accent),
                                  ),
                                if (!metrics.fits)
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    bottom: 0,
                                    height: 34,
                                    child: IgnorePointer(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: [fadeBg.withValues(alpha: 0), fadeBg.withValues(alpha: 0.92)],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                if (overflowBadgeText != null)
                                  Positioned(
                                    right: 0,
                                    bottom: 2,
                                    child: IgnorePointer(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: badgeBg,
                                          borderRadius: BorderRadius.circular(999),
                                          border: Border.all(color: line),
                                        ),
                                        child: Text(
                                          overflowBadgeText!,
                                          textScaler: TextScaler.noScaling,
                                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w500, color: muted),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Container(
                        height: footerH,
                        padding: const EdgeInsets.only(top: 6),
                        decoration: BoxDecoration(border: Border(top: BorderSide(color: line))),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              author.isEmpty ? bookTitle : '$author · $bookTitle',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textScaler: TextScaler.noScaling,
                              style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w500, color: fg),
                            ),
                            Text(
                              watermark,
                              key: const Key('quote-watermark'),
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textScaler: TextScaler.noScaling,
                              style: TextStyle(
                                fontSize: 9.5,
                                height: 1.2,
                                color: muted.withValues(alpha: 0.85),
                                letterSpacing: 0.15,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTextBody(String? sec, Color fg, Color muted, Color accent) {
    final trimmedQuote = quoteText.trim();
    final mainDir = flutterTextDirection(detectTextDirection(trimmedQuote));
    final secDir = sec != null && sec.isNotEmpty
        ? flutterTextDirection(detectTextDirection(sec, fallback: detectTextDirection(trimmedQuote)))
        : mainDir;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sec != null && sec.isNotEmpty) ...[
          Directionality(
            textDirection: secDir,
            child: Container(
              padding: const EdgeInsetsDirectional.only(start: 10),
              decoration: BoxDecoration(
                border: BorderDirectional(start: BorderSide(color: accent.withValues(alpha: 0.5), width: 2)),
              ),
              child: Text(
                sec,
                textDirection: secDir,
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontFamily: bookFontFamily,
                  fontSize: math.max(10.5, metrics.fontSize * 0.84),
                  height: 1.34,
                  color: muted,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],
        Text(
          trimmedQuote,
          textDirection: mainDir,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            fontFamily: bookFontFamily,
            fontSize: metrics.fontSize,
            height: 1.38,
            color: fg,
          ),
        ),
      ],
    );
  }
}

class _QuoteWaveOverlay extends StatelessWidget {
  const _QuoteWaveOverlay({required this.theme, required this.progress});

  final QuoteTheme theme;
  final double progress;

  @override
  Widget build(BuildContext context) {
    const barHeights = [6.0, 11.0, 15.0, 9.0, 17.0, 13.0, 8.0, 16.0, 12.0, 18.0, 10.0, 14.0, 7.0, 16.0, 11.0, 15.0, 9.0, 13.0, 17.0, 10.0, 14.0, 8.0];
    final (accent, muted) = switch (theme) {
      QuoteTheme.paper => (const Color(0xFFA8431F), const Color(0xFF675E54)),
      QuoteTheme.sepia => (const Color(0xFF9A3D1B), const Color(0xFF6B5A45)),
      QuoteTheme.dark => (const Color(0xFFE08A5B), const Color(0xFFA09584)),
      QuoteTheme.cover => (const Color(0xFFE08A5B), const Color(0xFFC5B8A8)),
    };
    final activeBars = (progress * barHeights.length).round().clamp(0, barHeights.length);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < barHeights.length; i++)
          Container(
            width: 3,
            height: barHeights[i],
            margin: const EdgeInsets.symmetric(horizontal: 2.5),
            decoration: BoxDecoration(
              color: i < activeBars ? accent : muted.withValues(alpha: 0.32),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
      ],
    );
  }
}
