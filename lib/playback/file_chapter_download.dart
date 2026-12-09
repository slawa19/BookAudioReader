import 'dart:async';

import '../book/model.dart';
import '../library/library.dart';
import '../library/settings.dart';
import '../translation/coordinator.dart';
import '../translation/engine.dart';
import '../translation/store.dart';
import '../translation/windows.dart';
import '../tts/engine.dart';
import '../tts/segments.dart';
import '../tts/voices.dart';
import 'chapter_download.dart';
import 'screen_awake.dart';
import 'synthesis_queue.dart';
import 'tariffs.dart';

const defaultChapterDownloadRetryBudget = Duration(minutes: 15);
const defaultChapterDownloadMaxConsecutiveFailures = 30;
const defaultChapterDownloadMaxAttemptCharge = Duration(seconds: 90);

/// One consumer of the shared queue, independent of the listening session.
/// The assembly root provides the models of open books: the screens' synchronous contract does no I/O.
/// Readiness is read from AudioStore every time; there is no separate "narrated" registry.
class FileChapterDownloads extends ChapterDownloads {
  FileChapterDownloads({
    required this.queue,
    required this.tariffs,
    required this.bookFor,
    required this.screenAwake,
    this.translator,
    this.translationLanguage,
    this.maxActiveRetryTime = defaultChapterDownloadRetryBudget,
    this.maxConsecutiveFailures = defaultChapterDownloadMaxConsecutiveFailures,
    this.maxSingleAttemptCharge = defaultChapterDownloadMaxAttemptCharge,
  }) {
    queue.settings.addListener(profileChanged);
    queue.library.addListener(profileChanged);
    queue.audio.addListener(_refresh);
    _chapterSub = translator?.onChapterUpdated.listen((e) {
      final key = _cacheKey(e.bookId, e.targetLang, e.chapterIndex);
      _hydrateVersions[key] = (_hydrateVersions[key] ?? 0) + 1;
      _cachedChapters.remove(key);
      _hydratedKeys.remove(key);
      if (e.invalidated) {
        if (_task != null &&
            _task!.bookId == e.bookId &&
            _task!.chapter == e.chapterIndex &&
            _taskSource == NarrationSource.translation &&
            _taskLang == e.targetLang) {
          if (_task!.status == DownloadStatus.running) {
            _taskGeneration++;
            _translating = false;
            _consumer?.dispose();
            _consumer = null;
            _task!.readySeconds = 0;
            if (_foreground) {
              unawaited(_prepareAndRefresh());
            } else {
              notifyListeners();
            }
          } else {
            notifyListeners();
          }
        } else {
          notifyListeners();
        }
        return;
      }
      if (_task != null &&
          !_translating &&
          _task!.status == DownloadStatus.running &&
          _task!.bookId == e.bookId &&
          _task!.chapter == e.chapterIndex) {
        unawaited(_prepareAndRefresh());
      } else {
        final targetBook = _cachedBookOrNull(e.bookId);
        if (targetBook != null) {
          unawaited(_hydrateChapter(targetBook, e.targetLang, e.chapterIndex));
        }
        notifyListeners();
      }
    });
  }

  final SynthesisQueue queue;
  final Tariffs tariffs;
  final Book Function(String bookId) bookFor;
  final ScreenAwakePort screenAwake;
  final TranslationCoordinator? translator;
  final String Function()? translationLanguage;
  final Duration maxActiveRetryTime;
  final int maxConsecutiveFailures;
  final Duration maxSingleAttemptCharge;
  StreamSubscription<ChapterUpdateEvent>? _chapterSub;
  final Map<String, ChapterTranslation> _cachedChapters = {};
  final Map<String, int> _hydrateVersions = {};
  final Set<String> _hydratedKeys = {};
  final Set<String> _hydratingKeys = {};
  Completer<void>? _bgSuspendSignal;
  ChapterDownloadTask? _task;
  Book? _book;
  NarrationSource? _taskSource;
  String? _taskLang;
  SynthesisTask? _consumer;
  bool _foreground = true, _awake = false, _disposed = false;
  bool _translating = false;
  int _taskGeneration = 0;
  int _consecutiveFailures = 0, _lastReadyChars = 0;
  Duration _activeRetryTime = Duration.zero;

  @override
  ChapterDownloadTask? get task => _task;

  String _resolvedLang(Book book) => resolveTranslationLanguage(
    translationLanguage?.call() ?? queue.settings.translationLanguage,
    queue.settings.language ?? book.language,
  );

  @override
  VoiceProfile profileFor(String bookId) {
    final book = bookFor(bookId);
    return bookVoiceProfile(
      book,
      queue.library,
      queue.settings,
      translationLanguage: _resolvedLang(book),
    );
  }

  String _cacheKey(String bookId, String lang, int chapter) => '$bookId::$lang::$chapter';

  List<SpeechSegment> _segments(Book book, int chapter) {
    final ch = book.chapters[chapter];
    if (queue.library.bookNarrationSource(book.id) == NarrationSource.translation && translator != null) {
      final cached = _cachedChapters[_cacheKey(book.id, _resolvedLang(book), chapter)];
      if (cached == null) return const [];
      final blocks = <Block>[
        for (var i = ch.firstBlock; i < ch.endBlock; i++)
          if (!isTranslatableBlock(book.blocks[i]))
            book.blocks[i]
          else if (cached.blocks.containsKey(i))
            Block(
              index: book.blocks[i].index,
              kind: book.blocks[i].kind,
              text: cached.blocks[i]!.speechText,
              imageId: book.blocks[i].imageId,
            ),
      ];
      return chapterSegments(blocks);
    }
    return chapterSegments(book.blocks.sublist(ch.firstBlock, ch.endBlock));
  }

  Book? _cachedBookOrNull(String bookId) {
    try {
      return bookFor(bookId);
    } catch (_) {
      return null;
    }
  }

  Future<void> _hydrateChapter(Book book, String lang, int chapter) async {
    final tr = translator;
    if (tr == null || _disposed) return;
    final key = _cacheKey(book.id, lang, chapter);
    if (!_hydratingKeys.add(key)) return;
    final startVer = _hydrateVersions[key] ?? 0;
    try {
      final loaded = await tr.store.loadChapter(
        book.id,
        chapter,
        targetLang: lang,
        parserVersion: book.parserVersion,
      );
      if (_disposed || (_hydrateVersions[key] ?? 0) != startVer) return;
      _hydratedKeys.add(key);
      if (loaded != null) {
        _cachedChapters[key] = loaded;
      }
      notifyListeners();
    } catch (_) {
      // Background hydration ignores transient store errors; start/_prepareAndRefresh handles failures.
    } finally {
      _hydratingKeys.remove(key);
      if (!_disposed && (_hydrateVersions[key] ?? 0) != startVer) {
        final targetBook = _cachedBookOrNull(book.id);
        if (targetBook != null) {
          unawaited(_hydrateChapter(targetBook, lang, chapter));
        }
      }
    }
  }

  bool _chapterReadyInTranslation(Book book, int chapter) {
    if (queue.library.bookNarrationSource(book.id) != NarrationSource.translation || translator == null) {
      return true;
    }
    final lang = _resolvedLang(book);
    final key = _cacheKey(book.id, lang, chapter);
    final cached = _cachedChapters[key];
    if (cached == null) {
      if (!_hydratedKeys.contains(key) && !_hydratingKeys.contains(key)) {
        unawaited(_hydrateChapter(book, lang, chapter));
      }
      return false;
    }
    final ch = book.chapters[chapter];
    for (var i = ch.firstBlock; i < ch.endBlock; i++) {
      if (isTranslatableBlock(book.blocks[i]) && !cached.blocks.containsKey(i)) return false;
    }
    return true;
  }

  SegmentReadiness _readiness(
    SpeechSegment segment,
    String bookId,
    VoiceProfile profile, {
    bool pending = false,
  }) => segmentReadiness(
    segment,
    profile,
    queue.audio.formatId,
    (key) =>
        queue.audio.has(key, bookId: bookId) ||
        (pending && queue.isPending(key, bookId: bookId)),
  );

  @override
  bool isVoiced(String bookId, int chapter, VoiceProfile profile) {
    final book = bookFor(bookId);
    if (!_chapterReadyInTranslation(book, chapter)) return false;
    return _segments(book, chapter).every((s) => _readiness(s, bookId, profile).ready);
  }

  List<SynthesisUnit> _missing(Book book, int chapter, VoiceProfile profile) {
    final unique = <String, SynthesisUnit>{};
    for (final segment in _segments(book, chapter)) {
      // Parts in flight determine the readiness scheme but still count toward the price of the remainder.
      for (final unit in _readiness(
        segment,
        book.id,
        profile,
        pending: true,
      ).units) {
        if (!queue.audio.has(unit.fingerprint, bookId: book.id)) {
          unique.putIfAbsent(unit.fingerprint, () => unit);
        }
      }
    }
    return unique.values.toList();
  }

  @override
  DownloadEstimate estimate(Book book, int chapter, VoiceProfile profile) {
    if (queue.library.bookNarrationSource(book.id) == NarrationSource.translation &&
        !_chapterReadyInTranslation(book, chapter)) {
      final ch = book.chapters[chapter];
      final sourceSegments = chapterSegments(book.blocks.sublist(ch.firstBlock, ch.endBlock));
      final chars = sourceSegments.fold<int>(0, (sum, s) => sum + s.text.length);
      final seconds = chars * secondsPerChar;
      return DownloadEstimate(
        seconds,
        seconds / 3600 * tariffs.dollarsPerHour(TtsModel.byId(profile.model)),
      );
    }
    final chars = _missing(
      book,
      chapter,
      profile,
    ).fold(0, (sum, unit) => sum + unit.text.length);
    final seconds = chars * secondsPerChar;
    return DownloadEstimate(
      seconds,
      seconds / 3600 * tariffs.dollarsPerHour(TtsModel.byId(profile.model)),
    );
  }

  @override
  void start(Book book, int chapter, VoiceProfile profile) {
    _detach();
    _taskGeneration++;
    _translating = false;
    final prevPause = _bgSuspendSignal;
    if (prevPause != null && !prevPause.isCompleted) prevPause.complete();
    _bgSuspendSignal = _foreground ? Completer<void>() : null;
    _consecutiveFailures = 0;
    _activeRetryTime = Duration.zero;
    _lastReadyChars = 0;
    _book = book;
    _taskSource = queue.library.bookNarrationSource(book.id);
    _taskLang = _taskSource == NarrationSource.translation ? _resolvedLang(book) : null;
    final ch = book.chapters[chapter];
    final baseSegments = _chapterReadyInTranslation(book, chapter)
        ? _segments(book, chapter)
        : chapterSegments(book.blocks.sublist(ch.firstBlock, ch.endBlock));
    _task = ChapterDownloadTask(
      bookId: book.id,
      chapter: chapter,
      profile: profile,
      totalSeconds:
          baseSegments.fold(0, (sum, s) => sum + s.text.length) *
          secondsPerChar,
    );
    if (queue.library.bookNarrationSource(book.id) == NarrationSource.translation &&
        translator != null &&
        !_chapterReadyInTranslation(book, chapter)) {
      if (_foreground) {
        unawaited(_prepareAndRefresh());
      }
      notifyListeners();
      return;
    }
    _refresh();
  }

  Future<void> _prepareAndRefresh() async {
    if (_translating || !_foreground) return;
    final t = _task;
    final book = _book;
    final tr = translator;
    if (t == null || book == null || tr == null || _disposed) return;
    final gen = _taskGeneration;
    final lang = _resolvedLang(book);
    _bgSuspendSignal ??= Completer<void>();
    final pauseSignal = _bgSuspendSignal!.future;
    _translating = true;
    _setAwake(_foreground);
    try {
      final cached = await tr.translateChapterAhead(
        book,
        t.chapter,
        targetLang: lang,
        shouldContinue: () =>
            !_disposed && _foreground && gen == _taskGeneration && _task != null && _task!.status == DownloadStatus.running,
        pauseSignal: pauseSignal,
        maxRetryTime: maxActiveRetryTime,
        maxFailures: maxConsecutiveFailures,
      );
      if (_disposed || gen != _taskGeneration || _task == null) return;
      _translating = false;
      if (!_foreground) {
        _setAwake(false);
        notifyListeners();
        return;
      }
      final key = _cacheKey(book.id, lang, t.chapter);
      _cachedChapters[key] = cached;
      _hydratedKeys.add(key);
      t.totalSeconds =
          _segments(book, t.chapter).fold(0, (sum, s) => sum + s.text.length) * secondsPerChar;
      _refresh();
    } on TranslationError catch (e) {
      if (_disposed || gen != _taskGeneration || _task == null) return;
      _translating = false;
      if (e.reason == TranslationErrorReason.cancelled) {
        stop();
        return;
      }
      _failed(
        TtsError(e.message, reason: switch (e.reason) {
          TranslationErrorReason.paymentRequired => TtsErrorReason.paymentRequired,
          TranslationErrorReason.invalidKey => TtsErrorReason.invalidKey,
          _ => TtsErrorReason.other,
        }, model: t.profile.model),
        translationReason: e.reason,
      );
    } catch (e) {
      if (_disposed || gen != _taskGeneration || _task == null) return;
      _translating = false;
      _failed(TtsError(e.toString(), model: t.profile.model), translationReason: TranslationErrorReason.other);
    }
  }

  bool _onTemporaryError(
    SynthesisRequest request,
    TemporaryTtsError error,
    Duration attemptElapsed,
    Duration nextBackoff,
  ) {
    // OS Doze or background suspension does not consume the active foreground retry budget (FR-0).
    if (!_foreground) return true;
    _consecutiveFailures++;
    final chargedAttempt = attemptElapsed > maxSingleAttemptCharge
        ? maxSingleAttemptCharge
        : attemptElapsed;
    final afterAttempt = _activeRetryTime + chargedAttempt;
    if (_consecutiveFailures >= maxConsecutiveFailures ||
        afterAttempt + nextBackoff >= maxActiveRetryTime) {
      return false;
    }
    _activeRetryTime = afterAttempt + nextBackoff;
    return true;
  }

  Duration _timeoutFor(SynthesisRequest request) {
    final remaining = maxActiveRetryTime - _activeRetryTime;
    return remaining > Duration.zero ? remaining : const Duration(milliseconds: 1);
  }

  void _setAwake(bool value) {
    if (_awake == value) return;
    _awake = value;
    screenAwake.setEnabled(value);
  }

  void _detach() {
    _consumer?.dispose();
    _consumer = null;
    _setAwake(false);
  }

  void _refresh() {
    final t = _task;
    final book = _book;
    if (t == null || book == null) {
      notifyListeners();
      return;
    }
    if (_translating || !_chapterReadyInTranslation(book, t.chapter)) {
      if (_foreground && t.status == DownloadStatus.running && !_translating) {
        unawaited(_prepareAndRefresh());
      } else if (_translating && t.status == DownloadStatus.running) {
        _setAwake(_foreground);
      }
      notifyListeners();
      return;
    }
    var readyChars = 0;
    var complete = true;
    for (final segment in _segments(book, t.chapter)) {
      final ready = _readiness(segment, book.id, t.profile);
      complete = complete && ready.ready;
      for (final unit in ready.units) {
        if (queue.audio.has(unit.fingerprint, bookId: book.id)) {
          readyChars += unit.text.length;
        }
      }
    }
    t.readySeconds = readyChars * secondsPerChar;
    if (readyChars > _lastReadyChars) {
      _lastReadyChars = readyChars;
      _consecutiveFailures = 0;
      _activeRetryTime = Duration.zero;
    }
    if (t.status == DownloadStatus.running) {
      if (complete) {
        stop();
        return;
      }
      if (_foreground) {
        _consumer ??= queue.task(
          changed: _refresh,
          failed: _failed,
          onTemporaryError: _onTemporaryError,
          timeoutFor: _timeoutFor,
        );
        _consumer!.update([
          for (final unit in _missing(book, t.chapter, t.profile))
            queue.request(unit.text, t.profile, bookId: book.id),
        ], active: true);
        _setAwake(true);
      }
    }
    notifyListeners();
  }

  void _failed(TtsError error, {TranslationErrorReason? translationReason}) {
    final t = _task;
    if (t == null) return;
    t.status = DownloadStatus.failed;
    t.error = error;
    t.translationErrorReason = translationReason;
    t.googleMessage = error.message;
    _detach();
    notifyListeners();
  }

  /// The assembly root reports leaving the screen and returning. Late responses are kept,
  /// but there are no new requests or retries in the background. The intent to continue lives until stop.
  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (!foreground) {
      final sig = _bgSuspendSignal;
      if (sig != null && !sig.isCompleted) sig.complete();
      // Keep interest in a permanent error of an already started request, but not in retries.
      final t = _task;
      final book = _book;
      if (t != null && book != null) {
        _consumer?.update([
          for (final unit in _missing(book, t.chapter, t.profile))
            queue.request(unit.text, t.profile, bookId: book.id),
        ], active: false);
      }
      _setAwake(false);
    } else {
      _bgSuspendSignal = Completer<void>();
    }
    _refresh();
  }

  /// The same signal as in the fake implementation; the subscriptions cover the settings and the book's voice.
  void profileChanged() {
    final t = _task;
    if (t == null) {
      notifyListeners();
      return;
    }
    final source = queue.library.bookNarrationSource(t.bookId);
    final lang = source == NarrationSource.translation ? _resolvedLang(bookFor(t.bookId)) : null;
    if (t.profile != profileFor(t.bookId) || source != _taskSource || lang != _taskLang) {
      stop();
    } else {
      notifyListeners();
    }
  }

  @override
  void stop() {
    final prevBook = _book;
    final prevSource = _taskSource;
    _taskGeneration++;
    _translating = false;
    final sig = _bgSuspendSignal;
    if (sig != null && !sig.isCompleted) sig.complete();
    _bgSuspendSignal = null;
    if (prevBook != null && prevSource == NarrationSource.translation) {
      translator?.cancelBook(prevBook.id);
    }
    _detach();
    _task = null;
    _book = null;
    _taskSource = null;
    _taskLang = null;
    notifyListeners();
  }

  @override
  void forget({String? bookId}) {
    if (bookId == null) {
      for (final k in _hydrateVersions.keys.toList()) {
        _hydrateVersions[k] = _hydrateVersions[k]! + 1;
      }
      _cachedChapters.clear();
      _hydratedKeys.clear();
    } else {
      for (final k in _hydrateVersions.keys.where((k) => k.startsWith('$bookId::')).toList()) {
        _hydrateVersions[k] = _hydrateVersions[k]! + 1;
      }
      _cachedChapters.removeWhere((k, _) => k.startsWith('$bookId::'));
      _hydratedKeys.removeWhere((k) => k.startsWith('$bookId::'));
    }
    if (bookId == null || _task?.bookId == bookId) stop();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final sig = _bgSuspendSignal;
    if (sig != null && !sig.isCompleted) sig.complete();
    _bgSuspendSignal = null;
    unawaited(_chapterSub?.cancel() ?? Future<void>.value());
    queue.settings.removeListener(profileChanged);
    queue.library.removeListener(profileChanged);
    queue.audio.removeListener(_refresh);
    _detach();
    super.dispose();
  }
}
