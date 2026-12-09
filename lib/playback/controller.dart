import 'dart:async';
import 'dart:math' as math;

import '../book/model.dart';
import '../book/speech_text.dart';
import '../library/library.dart';
import '../library/settings.dart';
import '../translation/coordinator.dart';
import '../translation/engine.dart';
import '../translation/recap.dart';
import '../translation/store.dart';
import '../translation/windows.dart';
import '../tts/engine.dart';
import '../tts/segments.dart';
import '../tts/voices.dart';
import 'chapter_download.dart';
import 'clock.dart';
import 'narration.dart';
import 'player.dart';
import 'quote_audio.dart';
import 'synthesis_queue.dart';
import 'voice_sample.dart';

/// The first three seconds of a block count as its start for the "back" command.
const blockStartWindow = Duration(seconds: 3);

class _Segment {
  _Segment(this.speech, this.chapter);
  final SpeechSegment speech;
  final int chapter;
}

class _Unit {
  _Unit(this.speech, this.segment, this.request);
  final SpeechSegment speech;
  final int segment;
  final SynthesisRequest request;
  PlayerItem? item;
  Duration? duration;
}

/// The real listening logic; the platform adapter receives only files and commands.
class FileNarrationController extends NarrationController {
  FileNarrationController({
    required this.library,
    required this.settings,
    required this.queue,
    required this.player,
    required this.sampler,
    this.downloads,
    this.clock = const SystemPlaybackClock(),
    this.translator,
    this.recap,
    this.translationLanguage,
    this.quoteAudio,
  }) {
    _subscription = player.events.listen(_event);
    _chapterSub = translator?.onChapterUpdated.listen(_onChapterUpdated);
    player.setSpeed(settings.speed);
  }
  final Library library;
  final AppSettings settings;
  final SynthesisQueue queue;
  final PlayerPort player;
  final VoiceSampler sampler;
  final ChapterDownloads? downloads;
  final PlaybackClock clock;
  final TranslationCoordinator? translator;
  final RecapCoordinator? recap;
  final String Function()? translationLanguage;
  final QuoteAudioResolver? quoteAudio;
  late final StreamSubscription<PlayerEvent> _subscription;
  NarrationState _state = NarrationState.idle;
  StopReason? _reason;
  NarrationError? _error;
  Book? _book;
  VoiceProfile? _profile;
  NarrationSource _narrationSource = NarrationSource.original;
  late final StreamSubscription<ChapterUpdateEvent>? _chapterSub;
  String _targetLang = '';
  int? _pendingTranslationBlock;
  int _pendingTranslationOffset = 0;
  PageRange? _pendingListenPage;
  ReadingPosition? _pendingListenSaved;
  Future<void>? _translationInFlight;
  bool _translationExhausted = false;
  ReadingPosition? _start, _position;
  SleepTimer? _sleep;
  Timer? _sleepAlarm;
  SynthesisTask? _task;
  List<_Segment> _segments = [];
  List<_Unit> _units = [];
  int _nextChapter = 0, _nextSegment = 0;
  PlayerItem? _current;
  final _requested = <String>{};
  final _repaired = <String>{};
  _Unit? _badUnit;
  Object? _visible;
  int _session = 0, _commands = 0, _cursor = 0, _appended = 0, _segment = 0;
  int _playerGeneration = 0;
  int _refreshingSession = 0;
  bool _intent = false,
      _heard = false,
      _again = false,
      _disposed = false;
  TtsError? _failure;
  TranslationErrorReason? _failureTranslationReason;
  @override
  NarrationState get state => _state;
  @override
  StopReason? get stopReason => _reason;
  @override
  NarrationError? get error => _error;
  @override
  String? get bookId => _book?.id;
  @override
  int? get block => _position?.block;
  @override
  ReadingPosition? get sounding => _position;
  @override
  double get blockProgress {
    final book = _book;
    final pos = _position;
    if (book == null || pos == null) return 0;
    var blockLen = book.blocks[pos.block].text.length;
    if (_narrationSource == NarrationSource.translation && _units.isNotEmpty && _cursor < _units.length) {
      for (final m in _units[_cursor].speech.mappings) {
        if (m.block == pos.block && m.blockEnd > blockLen) blockLen = m.blockEnd;
      }
    }
    return (pos.offset / math.max(1, blockLen)).clamp(0.0, 1.0);
  }
  @override
  ReadingPosition? get unitStart => _start;
  @override
  double get speed => settings.speed;
  @override
  SleepTimer? get sleepTimer => _sleep;
  @override
  DateTime now() => clock.now();
  @override
  int get commandRevision => _commands;
  int get session => _session;

  @override
  void notifyListeners() {
    // The step is half a percent of the block or eight characters for a long paragraph.
    // An identical snapshot does not rebuild the screen and the notification on every tick.
    final visible = (
      _state,
      _reason,
      _error,
      bookId,
      block,
      (blockProgress * 200).floor(),
      (_position?.offset ?? 0) ~/ 8,
      _start,
      speed,
      _sleep,
      _commands,
    );
    if (visible == _visible) return;
    _visible = visible;
    super.notifyListeners();
  }

  String _resolvedTargetLang(Book book) {
    final override = translationLanguage?.call();
    if (override != null && override.isNotEmpty) return override;
    final global = settings.translationLanguage;
    if (global != null && global.isNotEmpty) return global;
    return settings.language ?? book.language;
  }

  VoiceProfile profileFor(Book book) => bookVoiceProfile(
    book,
    library,
    settings,
    translationLanguage: _resolvedTargetLang(book),
  );

  void _command() {
    _commands++;
    if (_sleep?.kind == SleepKind.minutes &&
        _sleep!.remaining(now()) == Duration.zero) {
      _sleepAlarm?.cancel();
      _sleep = null;
    }
  }

  @override
  void listen(Book book, PageRange page) {
    if (!settings.hasApiKey) return;
    _command();
    final source = library.bookNarrationSource(book.id);
    if (source == NarrationSource.translation && translator != null) {
      final priorSaved = library.listeningPositionOf(book.id);
      final at = page.offsetInTranslation ? page.start : ReadingPosition(page.start.block, 0);
      _begin(
        book,
        at,
        true,
        listenPage: page.offsetInTranslation ? page : null,
        listenSaved: page.offsetInTranslation ? priorSaved : null,
      );
      return;
    }
    final at = page.offsetInTranslation
        ? ReadingPosition(page.start.block, 0)
        : listenStart(book, page, library.listeningPositionOf(book.id));
    _begin(book, at, true);
  }

  ReadingPosition _first(SpeechSegment s) =>
      ReadingPosition(s.mappings.first.block, s.mappings.first.blockStart);
  void _begin(
    Book book,
    ReadingPosition at,
    bool intent, {
    PageRange? listenPage,
    ReadingPosition? listenSaved,
  }) {
    if (_book?.id != book.id) {
      _sleepAlarm?.cancel();
      _sleep = null;
    }
    _session++;
    _task?.dispose();
    player.clear(++_playerGeneration);
    player.setSpeed(speed);
    _book = book;
    _narrationSource = library.bookNarrationSource(book.id);
    _targetLang = _resolvedTargetLang(book);
    _profile = profileFor(book);
    _pendingTranslationBlock = null;
    _pendingTranslationOffset = 0;
    _pendingListenPage = null;
    _pendingListenSaved = null;
    _translationInFlight = null;
    _translationExhausted = false;
    _failure = null;
    _failureTranslationReason = null;
    _error = null;
    _reason = null;
    _intent = intent;
    _heard = false;
    _cursor = _appended = _segment = 0;
    _current = null;
    _requested.clear();
    _repaired.clear();
    _badUnit = null;
    _segments = [];
    _units = [];
    _nextSegment = 0;
    _nextChapter = book.chapterOf(at.block);
    if (_narrationSource == NarrationSource.translation && translator != null) {
      final spoken = spokenBlockFrom(book, at.block, forward: true) ?? at.block;
      final initialOffset = spoken == at.block ? at.offset : 0;
      _pendingTranslationBlock = spoken;
      _pendingTranslationOffset = initialOffset;
      _pendingListenPage = listenPage;
      _pendingListenSaved = listenSaved;
      _start = _position = ReadingPosition(spoken, initialOffset);
      _state = intent ? NarrationState.preparing : NarrationState.paused;
      _save(listening: true);
      final session = _session;
      _task = queue.task(
        canStart: _canStart,
        changed: () {
          if (session == _session) _refresh();
        },
        failed: (e) {
          if (session == _session) _fatal(e);
        },
      );
      notifyListeners();
      _refresh();
      return;
    }
    _loadChapter(at: at);
    _ensureUnits();
    _start = _position = _segments.isEmpty
        ? at
        : _first(_segments.first.speech);
    _state = intent ? NarrationState.preparing : NarrationState.paused;
    _save(listening: true);
    final session = _session;
    _task = queue.task(
      canStart: _canStart,
      changed: () {
        if (session == _session) _refresh();
      },
      failed: (e) {
        if (session == _session) _fatal(e);
      },
    );
    notifyListeners();
    _refresh();
  }

  bool _hasOpenTrailingGroup(List<Block> prefixBlocks, List<SpeechSegment> canonical) {
    if (canonical.isEmpty) return false;
    final lastBlockIdx = canonical.last.mappings.last.block;
    final lastBlock = prefixBlocks.lastWhere((b) => b.index == lastBlockIdx);
    if (lastBlock.kind == BlockKind.heading) return false;
    return speechText(lastBlock).text.length < minimumGroupLength;
  }

  Future<void> _ensureTranslationSlice() async {
    final active = _translationInFlight;
    if (active != null) {
      try {
        await active;
      } catch (_) {
        // Ignored here; the initiating call handles session-matching errors cleanly.
      }
      return;
    }
    final book = _book;
    final trCoord = translator;
    final targetBlock = _pendingTranslationBlock;
    if (book == null || trCoord == null || targetBlock == null || _translationExhausted) return;
    final session = _session;
    final lang = _targetLang;

    final future = () async {
      var cursor = targetBlock;
      var cursorOffset = _pendingTranslationOffset;
      _pendingTranslationOffset = 0;
      final listenPage = _pendingListenPage;
      final listenSaved = _pendingListenSaved;
      _pendingListenPage = null;
      _pendingListenSaved = null;
      var resolvedListen = listenPage == null;
      while (cursor < book.blocks.length) {
        final c = book.chapterOf(cursor);
        final ch = book.chapters[c];
        ChapterTranslation? cached = await trCoord.store.loadChapter(
          book.id,
          c,
          targetLang: lang,
          parserVersion: book.parserVersion,
        );
        if (_disposed || session != _session || !isActive) return;

        var fetchedInChapter = false;
        while (true) {
          // Determine contiguous missing boundary ahead of cursor.
          var firstMissing = -1;
          for (var i = cursor; i < ch.endBlock; i++) {
            final b = book.blocks[i];
            if (!isTranslatableBlock(b)) continue;
            if (!(cached?.blocks.containsKey(i) ?? false)) {
              firstMissing = i;
              break;
            }
          }

          if (firstMissing == cursor && !fetchedInChapter) {
            cached = await trCoord.ensureBlockTranslated(
              book,
              firstMissing,
              targetLang: lang,
              interactive: true,
            );
            if (_disposed || session != _session || !isActive) return;
            fetchedInChapter = true;
            continue;
          }

          if (!resolvedListen && listenPage != null) {
            resolvedListen = true;
            final startChBlocks = [
              for (var i = 0; i < book.blocks.length; i++)
                (i >= ch.firstBlock && i < ch.endBlock && isTranslatableBlock(book.blocks[i]) && (cached?.blocks.containsKey(i) ?? false))
                    ? Block(
                        index: book.blocks[i].index,
                        kind: book.blocks[i].kind,
                        text: cached!.blocks[i]!.speechText,
                        imageId: book.blocks[i].imageId,
                      )
                    : book.blocks[i],
            ];
            final resolved = listenStartBlocks(startChBlocks, listenPage, listenSaved);
            final spoken = spokenBlockFrom(book, resolved.block, forward: true) ?? resolved.block;
            final oldCursor = cursor;
            cursor = spoken;
            cursorOffset = spoken == resolved.block ? resolved.offset : 0;
            _start = _position = ReadingPosition(cursor, cursorOffset);
            _save(listening: true);
            if (cursor != oldCursor) {
              // Recalculate chapter / missing boundary if listenStartBlocks advanced to another block.
              if (book.chapterOf(cursor) != c) {
                break;
              }
              continue;
            }
          }

          // Anchor segmentation at chapter start (or earliest contiguous ready prefix)
          // so short-block grouping and synthesis fingerprints stay canonical with offline pre-download.
          var anchorStart = cursor;
          while (anchorStart > ch.firstBlock) {
            final prev = book.blocks[anchorStart - 1];
            if (isTranslatableBlock(prev) && !(cached?.blocks.containsKey(anchorStart - 1) ?? false)) {
              break;
            }
            anchorStart--;
          }

          final prefixEnd = firstMissing >= 0 ? firstMissing : ch.endBlock;
          final prefixBlocks = <Block>[
            for (var i = anchorStart; i < prefixEnd; i++)
              isTranslatableBlock(book.blocks[i])
                  ? Block(
                      index: book.blocks[i].index,
                      kind: book.blocks[i].kind,
                      text: cached!.blocks[i]!.speechText,
                      imageId: book.blocks[i].imageId,
                    )
                  : book.blocks[i],
          ];

          final canonical = chapterSegments(prefixBlocks);
          final eligible = prefixBlocks.isEmpty
              ? const <SpeechSegment>[]
              : segmentsFrom(prefixBlocks, block: cursor, offset: cursorOffset);

          if (eligible.isEmpty) {
            if (firstMissing >= 0) {
              cursor = firstMissing;
              cursorOffset = 0;
              if (!fetchedInChapter) {
                cached = await trCoord.ensureBlockTranslated(
                  book,
                  firstMissing,
                  targetLang: lang,
                  interactive: true,
                );
                if (_disposed || session != _session || !isActive) return;
                fetchedInChapter = true;
                continue;
              }
              _pendingTranslationBlock = firstMissing;
              _nextChapter = c;
              return;
            }
            // Nothing left in this chapter; advance cleanly to the next chapter.
            cursor = ch.endBlock;
            cursorOffset = 0;
            _nextChapter = c + 1;
            _pendingTranslationBlock = cursor < book.blocks.length ? cursor : null;
            break;
          }

          final openTrailing = prefixEnd < ch.endBlock && _hasOpenTrailingGroup(prefixBlocks, canonical);
          if (openTrailing && eligible.length == 1 && firstMissing >= 0 && !fetchedInChapter) {
            // Only an open short-block group remains before an untranslated boundary:
            // translate the next window first so it can join its canonical group,
            // flushing the cached trailing group if extending fails.
            try {
              cached = await trCoord.ensureBlockTranslated(
                book,
                firstMissing,
                targetLang: lang,
                interactive: true,
              );
              if (_disposed || session != _session || !isActive) return;
            } on TranslationError catch (e) {
              if (e.reason == TranslationErrorReason.cancelled || _disposed || session != _session || !isActive) {
                rethrow;
              }
            }
            fetchedInChapter = true;
            continue;
          }

          // Hold back trailing open short group when earlier complete segments can be emitted;
          // if only the open group exists after an extension attempt, flush it as fallback.
          final holdBackOpen = openTrailing && eligible.length > 1;
          final emitSegments = holdBackOpen ? eligible.sublist(0, eligible.length - 1) : eligible;
          for (final s in emitSegments) {
            _segments.add(_Segment(s, c));
          }
          cursorOffset = 0;

          if (holdBackOpen) {
            _pendingTranslationBlock = canonical.last.mappings.first.block;
            _nextChapter = c;
            return;
          }
          if (firstMissing >= 0) {
            _pendingTranslationBlock = firstMissing;
            _nextChapter = c;
            return;
          }
          // Finished this chapter cleanly; advance to next chapter if any.
          cursor = ch.endBlock;
          _nextChapter = c + 1;
          _pendingTranslationBlock = cursor < book.blocks.length ? cursor : null;
          if (emitSegments.isNotEmpty) return;
          break;
        }
      }
      _pendingTranslationBlock = null;
      _translationExhausted = true;
    }();

    late final Future<void> tracked;
    tracked = future.whenComplete(() {
      if (session == _session && identical(_translationInFlight, tracked)) {
        _translationInFlight = null;
      }
    });
    _translationInFlight = tracked;
    try {
      await tracked;
    } on TranslationError catch (e) {
      if (!_disposed && session == _session && e.reason != TranslationErrorReason.cancelled) {
        _fatalTranslation(e);
      }
    } catch (e) {
      if (!_disposed && session == _session) {
        _fatalTranslation(TranslationError('$e', reason: TranslationErrorReason.other));
      }
    }
  }

  void _fatalTranslation(TranslationError e) {
    _failureTranslationReason = e.reason;
    _failure = TtsError(
      e.message,
      reason: switch (e.reason) {
        TranslationErrorReason.paymentRequired => TtsErrorReason.paymentRequired,
        TranslationErrorReason.invalidKey => TtsErrorReason.invalidKey,
        _ => TtsErrorReason.other,
      },
      model: _profile?.model,
    );
    if (_state == NarrationState.paused) {
      _stopError();
      return;
    }
    _refresh();
  }

  bool _loadChapter({ReadingPosition? at}) {
    final book = _book!;
    while (_nextChapter < book.chapters.length) {
      final c = _nextChapter++;
      final ch = book.chapters[c];
      final blocks = book.blocks.sublist(ch.firstBlock, ch.endBlock);
      final canonical = chapterSegments(blocks);
      final exact = at == null
          ? -1
          : canonical.indexWhere((s) => _first(s) == at);
      // The canonical part of a long sentence already has an exact boundary.
      // Normalizing again to the sentence start would take us back to a different segment.
      final list = at == null
          ? canonical
          : exact >= 0
          ? canonical.sublist(exact)
          : segmentsFrom(blocks, block: at.block, offset: at.offset);
      _segments.addAll(list.map((s) => _Segment(s, c)));
      if (list.isNotEmpty) return true;
      at = null;
    }
    return false;
  }

  double get _target {
    var seconds = reserveTarget.inSeconds.toDouble();
    if (_sleep?.kind == SleepKind.minutes) {
      seconds = math.min(
        seconds,
        _sleep!.remaining(now()).inMicroseconds / 1000000,
      );
    }
    return seconds;
  }

  double _seconds(_Unit u) =>
      (u.duration?.inMicroseconds.toDouble() ??
          u.speech.text.length * secondsPerChar * 1000000) /
      1000000 /
      speed;

  double get _elapsed =>
      _current == null ? 0 : player.position.inMicroseconds / 1000000 / speed;

  // Readiness and fingerprints are checked only for the reserve window; chapters are split as needed.
  void _ensureUnits() {
    var ahead = -_elapsed;
    for (var i = _cursor; i < _units.length; i++) {
      ahead += _seconds(_units[i]);
    }
    while (ahead < _target || _units.length <= _cursor) {
      if (_nextSegment >= _segments.length) {
        if (_narrationSource == NarrationSource.translation && translator != null) break;
        if (!_loadChapter()) break;
      }
      final i = _nextSegment++;
      final ready = segmentReadiness(
        _segments[i].speech,
        _profile!,
        queue.audio.formatId,
        (key) =>
            queue.audio.has(key, bookId: bookId) ||
            queue.isPending(key, bookId: bookId),
        startup: i == 0,
      );
      for (final u in ready.units) {
        _units.add(
          _Unit(
            u.segment,
            i,
            queue.request(
              u.text,
              _profile!,
              bookId: bookId,
              narrationSource: _narrationSource,
              sessionGeneration: _session,
            ),
          ),
        );
        ahead += _seconds(_units.last);
      }
    }
  }

  bool _canStart(SynthesisRequest request) {
    if (!_intent || _failure != null || !isActive) return false;
    if (_requested.contains(request.fingerprint)) return true;
    var bought = -_elapsed;
    for (var i = _cursor; i < _boundary; i++) {
      final u = _units[i];
      if (_requested.contains(u.request.fingerprint) ||
          queue.audio.has(u.request.fingerprint, bookId: bookId) ||
          queue.isPending(u.request.fingerprint, bookId: bookId)) {
        bought += _seconds(u);
      }
    }
    if (bought >= _target) return false;
    _requested.add(request.fingerprint);
    return true;
  }

  @override
  void resume() {
    final book = _book;
    if (book == null ||
        !settings.hasApiKey ||
        (_state != NarrationState.paused && _state != NarrationState.stopped)) {
      return;
    }
    _command();
    if (_state == NarrationState.stopped) {
      _begin(book, library.positionOf(book.id) ?? _start!, true);
      return;
    }
    _intent = true;
    _state = _current == null
        ? NarrationState.preparing
        : NarrationState.playing;
    notifyListeners();
    if (_cursor < _appended) player.play();
    _refresh();
  }

  @override
  void pause() {
    if (!isActive) return;
    _intent = false;
    player.pause();
    _updatePosition();
    _state = NarrationState.paused;
    _task?.update(
      _units.skip(_cursor).map((u) => u.request).toList(),
      active: false,
    );
    _save();
    _flush();
    notifyListeners();
  }

  @override
  void readFrom(Book book, int block) {
    if (!settings.hasApiKey) return;
    _command();
    _begin(
      book,
      ReadingPosition(block, 0),
      _book?.id == book.id && isActive ? _intent : true,
    );
  }

  @override
  void moveIfListening(Book book, int block) {
    if (_book?.id != book.id || !isActive) return;
    _command();
    _begin(book, ReadingPosition(block, 0), _intent);
  }

  void _step(bool forward) {
    final book = _book;
    if (book == null || !isActive || _position == null) return;
    _updatePosition();
    final current = _position!.block;
    // This is an estimate of the place, not the time of the current file: one paragraph may occupy several files.
    final seconds = _position!.offset * secondsPerChar / speed;
    // A pause in the middle of a paragraph does not count as its start: "back" returns to the start of this paragraph.
    final atStart = !_heard || seconds < blockStartWindow.inMilliseconds / 1000;
    final from = forward ? current + 1 : atStart ? current - 1 : current;
    final target = spokenBlockFrom(book, from, forward: forward);
    if (target == null) return;
    _command();
    // The canonical start/parts come from the cache; segmentsFrom is needed only for the tail of the group.
    _begin(book, ReadingPosition(target, 0), _intent);
  }

  @override
  void next() => _step(true);
  @override
  void previous() => _step(false);

  void _onChapterUpdated(ChapterUpdateEvent e) {
    if (_disposed || !isActive || _book == null) return;
    if (e.bookId != _book!.id || e.targetLang != _targetLang) return;
    if (_narrationSource != NarrationSource.translation || translator == null) return;
    if (e.invalidated) {
      final affectsActive =
          _segments.any((s) => s.chapter == e.chapterIndex) ||
          (_pendingTranslationBlock != null && _book!.chapterOf(_pendingTranslationBlock!) == e.chapterIndex);
      if (!affectsActive) return;
      _updatePosition();
      final anchorBlock = (_position ?? _start)?.block ?? 0;
      queue.invalidateBook(_book!.id);
      _begin(_book!, ReadingPosition(anchorBlock, 0), _intent);
      return;
    }
    if (_pendingTranslationBlock != null && !_translationExhausted) {
      _refresh();
    }
  }

  @override
  void restartSession() {
    if (!isActive || _book == null || _start == null) return;
    final nextProfile = profileFor(_book!);
    final nextSource = library.bookNarrationSource(_book!.id);
    final nextLang = _resolvedTargetLang(_book!);
    if (nextProfile == _profile && nextSource == _narrationSource && nextLang == _targetLang) {
      return;
    }
    _updatePosition();
    queue.invalidateBook(_book!.id);
    translator?.cancelBook(_book!.id);
    final sameText = nextSource == _narrationSource && nextLang == _targetLang;
    final anchorBlock = (_position ?? _start!).block;
    _begin(_book!, sameText ? _start! : ReadingPosition(anchorBlock, 0), _intent);
  }

  int get _boundary {
    if (_sleep?.kind != SleepKind.endOfChapter || _segments.isEmpty) {
      return _units.length;
    }
    final chapter = _segments[_segment].chapter;
    final index = _units.indexWhere(
      (u) => _segments[u.segment].chapter > chapter,
    );
    return index < 0 ? _units.length : index;
  }

  void _refresh() {
    if (_disposed || !isActive) return;
    _again = true;
    if (_refreshingSession == _session) return;
    unawaited(_refreshLoop(_session));
  }

  Future<void> _refreshLoop(int session) async {
    _refreshingSession = session;
    try {
      while (_again && !_disposed && isActive && session == _session) {
        _again = false;
        if (_narrationSource == NarrationSource.translation &&
            translator != null &&
            _pendingTranslationBlock != null &&
            !_translationExhausted &&
            _failure == null &&
            _units.length <= _cursor) {
          await _ensureTranslationSlice();
          if (_disposed || session != _session || !isActive) break;
        }
        _ensureUnits();
        var ahead = -_elapsed;
        // Only the reserve window is tried. Files beyond the gap count toward the purchase,
        // but only the contiguous prefix reaches the player.
        for (var i = _cursor; i < _boundary && ahead < _target; i++) {
          final u = _units[i];
          final file = queue.audio.file(u.request.fingerprint, bookId: bookId);
          if (file != null && u.duration == null) {
            try {
              u.duration = await player.duration(file);
              if (u.duration! <= Duration.zero) throw const FormatException();
            } catch (e) {
              if (!_disposed && session == _session && isActive) {
                _repairFile(u, '${e.runtimeType}');
              }
            }
          }
          if (_disposed || session != _session || !isActive) break;
          if (i >= _boundary) break;
          if (i == _appended &&
              u.duration != null &&
              queue.audio.has(u.request.fingerprint, bookId: bookId)) {
            final item = PlayerItem(
              file: file!,
              segment: u.segment,
              duration: u.duration!,
            );
            u.item = item;
            _appended++;
            player.append(item);
            // The first audio does not wait for the probes of the remaining files.
            if (_intent) {
              player.play();
            }
          }
          ahead += _seconds(u);
        }
        if (_disposed || session != _session || !isActive) continue;
        if (_intent && _cursor < _appended) {
          if (_current != null) _state = NarrationState.playing;
          player.play();
        }
        final requests = _units
            .skip(_cursor)
            .take(math.max(0, _boundary - _cursor))
            .map((u) => u.request)
            .toList();
        // A pause keeps interest in a response already in flight and its permanent error.
        _task?.update(requests, active: _intent && _failure == null);
        if (_narrationSource == NarrationSource.translation &&
            translator != null &&
            _pendingTranslationBlock != null &&
            !_translationExhausted &&
            _failure == null &&
            _nextSegment >= _segments.length &&
            _translationInFlight == null) {
          unawaited(
            _ensureTranslationSlice().then((_) {
              if (!_disposed && session == _session && isActive) _refresh();
            }),
          );
        }
        if (_cursor >= _appended) _exhausted();
        if (!_disposed) notifyListeners();
      }
    } finally {
      if (_refreshingSession == session) {
        _refreshingSession = 0;
        if (_again && !_disposed && isActive) {
          unawaited(_refreshLoop(_session));
        }
      }
    }
  }

  void _event(PlayerEvent event) {
    if (_disposed || event.generation != _playerGeneration || !isActive) return;
    switch (event.kind) {
      case PlayerEventKind.failed:
        final index = _units.indexWhere((u) => identical(u.item, event.item));
        if (index < _cursor) return;
        _cursor = index;
        _current = null;
        // The list is replaced, the synthesis session stays. The old drained has no right to
        // complete the already restored list.
        player.clear(++_playerGeneration);
        _appended = index;
        for (final u in _units.skip(index)) {
          u.item = null;
        }
        _repairFile(_units[index], 'PlayerError');
        _refresh();
      case PlayerEventKind.interrupted:
        pause();
      case PlayerEventKind.started:
        final index = _units.indexWhere((u) => identical(u.item, event.item));
        if (index < 0) return;
        _cursor = index;
        _current = event.item;
        if (_intent) _state = NarrationState.playing;
        _segment = _units[index].segment;
        _heard = true;
        _start = _first(_segments[_segment].speech);
        final oldBlock = block;
        _updatePosition();
        if (oldBlock != block) _save();
        library.saveListeningPosition(bookId!, _start!);
        notifyListeners();
      case PlayerEventKind.progress:
        final oldBlock = block;
        _updatePosition();
        if (oldBlock != block) _save();
        notifyListeners();
        _refresh();
      case PlayerEventKind.drained:
        _current = null;
        _cursor = _appended;
        _exhausted();
        _refresh();
    }
  }

  void _updatePosition() {
    if (_cursor >= _units.length || _current == null) return;
    final u = _units[_cursor];
    final fraction =
        player.position.inMicroseconds /
        math.max(1, _current!.duration.inMicroseconds);
    final offset = (fraction * u.speech.text.length).floor().clamp(
      0,
      u.speech.text.length - 1,
    );
    final mapping =
        u.speech.mappings.where((m) => m.end > offset).firstOrNull ??
        u.speech.mappings.last;
    _position = ReadingPosition(
      mapping.block,
      mapping.blockStart +
          (offset - mapping.start).clamp(
            0,
            mapping.blockEnd - mapping.blockStart - 1,
          ),
    );
  }

  void _save({bool listening = false}) {
    if (_book == null || _position == null) return;
    library.savePosition(_book!.id, _position!);
    if (listening && _start != null) {
      library.saveListeningPosition(_book!.id, _start!);
    }
  }

  void _flush() {
    unawaited(
      library.flush().catchError((Object error) {
        if (!_disposed) library.recordFileFailure('state.json / settings.json', error);
      }),
    );
  }

  void _repairFile(_Unit u, String type) {
    final file = queue.audio.file(u.request.fingerprint, bookId: bookId);
    u.duration = null;
    u.item = null;
    try {
      if (file != null) file.deleteSync();
    } catch (e) {
      _badUnit = u;
      _failure = TtsError('${e.runtimeType}: audio file removal failed');
    }
    if (!_repaired.add(u.request.fingerprint)) {
      _badUnit = u;
      _failure = TtsError('$type: audio file unreadable');
    } else {
      // Replacing an already paid file keeps its place in the reserve, like a retry
      // of a temporary error; far-away ready audio must not lock this gap.
      _requested.add(u.request.fingerprint);
    }
    if (_failure != null && !_intent) _stopError();
  }

  void _fatal(TtsError error) {
    _failureTranslationReason = null;
    _failure = error;
    if (_state == NarrationState.paused) {
      _stopError();
      return;
    }
    _refresh();
  }

  void _stopError() {
    final e = _failure!;
    // The first not-yet-published place, not the place of the last ready far-away file.
    final missing =
        _badUnit ??
        _units
            .skip(_cursor)
            .where(
              (u) => !queue.audio.has(u.request.fingerprint, bookId: bookId),
            )
            .firstOrNull;
    if (missing != null) _start = _position = _first(missing.speech);
    _error = NarrationError(
      switch (e.reason) {
        TtsErrorReason.paymentRequired => NarrationErrorKind.payment,
        TtsErrorReason.modelNotFound => NarrationErrorKind.modelNotFound,
        TtsErrorReason.invalidKey => NarrationErrorKind.badKey,
        _ => NarrationErrorKind.other,
      },
      e.message,
      modelId: e.model,
      translationReason: _failureTranslationReason,
    );
    _stop(StopReason.error);
  }

  void _stop(StopReason reason) {
    _intent = false;
    player.pause();
    _task?.dispose();
    _state = NarrationState.stopped;
    _reason = reason;
    _save(listening: true);
    _flush();
    notifyListeners();
  }

  void _exhausted() {
    if (!_intent || _cursor < _appended) return;
    if (_failure != null) {
      _stopError();
      return;
    }
    // The end of the materialized window does not yet mean the end of the chapter or the book.
    // First open the following segments, then check the real boundary.
    if (_cursor >= _units.length) _ensureUnits();
    final more =
        _nextSegment < _segments.length ||
        _nextChapter < _book!.chapters.length ||
        (_narrationSource == NarrationSource.translation && _pendingTranslationBlock != null && !_translationExhausted);
    if (_cursor >= _units.length && !more) {
      if (_sleep?.kind == SleepKind.endOfChapter) {
        _sleepAlarm?.cancel();
        _sleep = null;
      }
      library.setFinished(bookId!, true);
      _stop(StopReason.endOfBook);
    } else if (_cursor < _units.length && _cursor >= _boundary && _sleep?.kind == SleepKind.endOfChapter) {
      final at = _first(_units[_cursor].speech);
      _sleepAlarm?.cancel();
      _sleep = null;
      _begin(_book!, at, false);
    } else {
      _state = _heard ? NarrationState.waiting : NarrationState.preparing;
    }
  }

  @override
  void setSpeed(double speed) {
    if (!speeds.contains(speed)) throw ArgumentError.value(speed);
    settings.speed = speed;
    player.setSpeed(speed);
    notifyListeners();
    // The reserve is recomputed on the next event/response; the command itself makes no requests.
  }

  @override
  void setSleepTimer(SleepTimer? timer) {
    _sleepAlarm?.cancel();
    _sleep = timer;
    if (timer?.kind == SleepKind.minutes) {
      _sleepAlarm = clock.schedule(timer!.remaining(now()), () {
        _sleep = null;
        if (_state == NarrationState.playing ||
            _state == NarrationState.preparing ||
            _state == NarrationState.waiting) {
          pause();
        } else {
          notifyListeners();
        }
      });
    }
    if (timer?.kind == SleepKind.endOfChapter && _units.isNotEmpty) {
      final boundary = _boundary;
      if (boundary < _units.length) {
        player.retainThrough(_units[boundary].segment - 1);
        _appended = math.min(_appended, boundary);
      }
    }
    notifyListeners();
    _refresh();
  }

  @override
  void close({ReadingPosition? screenPosition}) {
    final book = _book;
    _updatePosition();
    final position = screenPosition ?? (isActive ? _position : null);
    _session++;
    _task?.dispose();
    _task = null;
    player.clear(++_playerGeneration);
    _current = null;
    _sleepAlarm?.cancel();
    _sleep = null;
    _intent = false;
    _pendingTranslationBlock = null;
    _pendingTranslationOffset = 0;
    _pendingListenPage = null;
    _pendingListenSaved = null;
    _state = NarrationState.idle;
    _reason = null;
    _error = null;
    _failure = null;
    _failureTranslationReason = null;
    _book = null;
    _start = _position = null;
    if (book != null && position != null) {
      library.savePosition(book.id, position);
    }
    _flush();
    notifyListeners();
  }

  @override
  void clearAllNarration() {
    downloads?.forget();
    close();
    queue.invalidateAll();
    sampler.clearCache();
    queue.audio.clearAll();
    quoteAudio?.clearAllCache();
  }

  @override
  void deleteBookNarration(String bookId) {
    downloads?.forget(bookId: bookId);
    if (this.bookId == bookId) close();
    queue.invalidateBook(bookId);
    queue.audio.removeBook(bookId);
    quoteAudio?.removeBookCache(bookId);
  }

  @override
  void deleteBook(String bookId) {
    final title = library.entry(bookId).title;
    deleteBookNarration(bookId);
    queue.invalidateBook(bookId, deleted: true);
    unawaited(translator?.deleteBook(bookId) ?? Future<void>.value());
    unawaited(recap?.deleteBook(bookId) ?? Future<void>.value());
    unawaited(
      library.deleteBook(bookId).catchError((Object error) {
        if (library.shelf.any((book) => book.id == bookId)) {
          queue.restoreBook(bookId);
          translator?.restoreBook(bookId);
          recap?.restoreBook(bookId);
        }
        library.recordFileFailure(title, error);
      }),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _session++;
    _task?.dispose();
    _sleepAlarm?.cancel();
    player.clear(++_playerGeneration);
    unawaited(_subscription.cancel());
    unawaited(_chapterSub?.cancel());
    super.dispose();
  }
}
