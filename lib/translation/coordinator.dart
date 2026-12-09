// Single-flight sliding-window translation coordinator with bisection, finite retry budget, and cancellation
// (Spec 004, FR-1–FR-4). Pure Dart, no Flutter.

import 'dart:async';
import 'dart:math' as math;

import '../book/model.dart';
import 'engine.dart';
import 'markup.dart';
import 'memory.dart';
import 'store.dart';
import 'validator.dart';
import 'windows.dart';

typedef ChapterUpdateEvent = ({
  String bookId,
  String targetLang,
  int chapterIndex,
  int generation,
  bool invalidated,
});

const defaultTranslationRetryBudget = Duration(minutes: 15);
const defaultTranslationMaxFailures = 30;
const defaultTranslationMaxAttemptCharge = Duration(seconds: 90);
const defaultInteractiveRetryBudget = Duration(seconds: 30);
const defaultInteractiveMaxFailures = 3;

class TranslationCoordinator {
  TranslationCoordinator({
    required this.engine,
    required this.store,
    this.model = defaultTranslationModel,
    this.translatorVersion = currentTranslatorVersion,
    this.speechCleanupVersion = currentSpeechCleanupVersion,
    this.maxActiveRetryTime = defaultTranslationRetryBudget,
    this.maxConsecutiveFailures = defaultTranslationMaxFailures,
    this.maxSingleAttemptCharge = defaultTranslationMaxAttemptCharge,
    this.interactiveRetryBudget = defaultInteractiveRetryBudget,
    this.interactiveMaxFailures = defaultInteractiveMaxFailures,
    this.onUsage,
    this.redactSecret,
    DateTime Function()? now,
    Future<void> Function(Duration)? wait,
  }) : _now = now ?? DateTime.now,
       _wait = wait ?? Future<void>.delayed;

  final TranslationEngine engine;
  final TranslationStore store;
  final String model;
  final int translatorVersion;
  final int speechCleanupVersion;
  final Duration maxActiveRetryTime;
  final int maxConsecutiveFailures;
  final Duration maxSingleAttemptCharge;
  final Duration interactiveRetryBudget;
  final int interactiveMaxFailures;
  final void Function(TranslationUsage usage, String model)? onUsage;
  final String Function(String message)? redactSecret;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _wait;

  final Map<String, Future<void>> _queues = {};
  final Map<String, int> _bookGenerations = {};
  final Map<String, int> _chapterGenerations = {};
  final Map<String, Completer<void>> _cancelSignals = {};
  final Map<String, int> _prefetchGenerations = {};
  final Map<String, Completer<void>> _prefetchCancelSignals = {};
  final Set<Future<void>> _activePrefetches = {};
  final Set<String> _deletedBooks = {};
  final Map<String, Future<ChapterTranslation>> _inFlightChapters = {};
  final Map<String, Future<TranslatedNote>> _inFlightNotes = {};
  final StreamController<ChapterUpdateEvent> _chapterUpdates =
      StreamController<ChapterUpdateEvent>.broadcast();
  bool _disposed = false;

  Stream<ChapterUpdateEvent> get onChapterUpdated => _chapterUpdates.stream;

  /// Test-only hook to wait for any detached background lookahead prefetches to settle.
  Future<void> waitForPrefetches() =>
      _activePrefetches.isEmpty ? Future.value() : Future.wait(_activePrefetches.toList());

  void dispose() {
    _disposed = true;
    cancelAll();
    _cancelSignals.clear();
    _prefetchCancelSignals.clear();
    _chapterUpdates.close();
  }

  int _generationOf(String bookId) => _bookGenerations[bookId] ?? 0;

  String _chGenKey(String bookId, String targetLang, int chapterIndex) =>
      '$bookId::$targetLang::$chapterIndex';

  int chapterGenerationOf(String bookId, String targetLang, int chapterIndex) =>
      _chapterGenerations[_chGenKey(bookId, targetLang, chapterIndex)] ?? 0;

  Completer<void> _cancelSignalOf(String bookId) =>
      _cancelSignals.putIfAbsent(bookId, () => Completer<void>());

  int _prefetchGenOf(String key) => _prefetchGenerations[key] ?? 0;

  Completer<void> _prefetchSignalOf(String key) =>
      _prefetchCancelSignals.putIfAbsent(key, () => Completer<void>());

  void _yieldPrefetch(String bookId, String targetLang) {
    final key = '$bookId::$targetLang';
    _prefetchGenerations[key] = _prefetchGenOf(key) + 1;
    final prev = _prefetchCancelSignals.remove(key);
    if (prev != null && !prev.isCompleted) {
      prev.complete();
    }
  }

  bool _isCancelled(
    String bookId,
    int expectedGeneration, {
    String? prefetchKey,
    int? expectedPrefetchGen,
    String? chGenKey,
    int? expectedChGen,
  }) =>
      _disposed ||
      _deletedBooks.contains(bookId) ||
      _generationOf(bookId) != expectedGeneration ||
      (prefetchKey != null && expectedPrefetchGen != null && _prefetchGenOf(prefetchKey) != expectedPrefetchGen) ||
      (chGenKey != null && expectedChGen != null && (_chapterGenerations[chGenKey] ?? 0) != expectedChGen);

  String _sanitize(String msg) => redactSecret == null ? msg : redactSecret!(msg);

  TranslationError _safeError(TranslationError e) => TranslationError(
    _sanitize(e.message),
    reason: e.reason,
    usage: e.usage,
    statusCode: e.statusCode,
  );

  /// Cancels in-flight translation for [bookId] immediately without waiting for active HTTP/backoff timers.
  void cancelBook(String bookId) {
    _bookGenerations[bookId] = _generationOf(bookId) + 1;
    final prev = _cancelSignals.remove(bookId);
    if (prev != null && !prev.isCompleted) {
      prev.complete();
    }
    final prefix = '$bookId::';
    for (final key in _prefetchCancelSignals.keys.where((k) => k.startsWith(prefix)).toList()) {
      _prefetchGenerations[key] = _prefetchGenOf(key) + 1;
      final p = _prefetchCancelSignals.remove(key);
      if (p != null && !p.isCompleted) p.complete();
    }
  }

  /// Cancels all active book translations (e.g. on global target-language switch during silent reading).
  void cancelAll() {
    final ids = <String>{..._bookGenerations.keys, ..._cancelSignals.keys};
    for (final id in ids) {
      cancelBook(id);
    }
  }

  /// Marks [bookId] as deleted so late responses cannot commit or recreate deleted files.
  Future<void> deleteBook(String bookId) async {
    _deletedBooks.add(bookId);
    cancelBook(bookId);
    await store.deleteBook(bookId);
  }

  void restoreBook(String bookId) {
    _deletedBooks.remove(bookId);
  }

  Future<T> _serialize<T>(String key, Future<T> Function() action) {
    final prev = _queues[key] ?? Future.value();
    final completer = Completer<void>();
    final next = completer.future;
    _queues[key] = next;
    return prev.then((_) => action()).whenComplete(() {
      if (identical(_queues[key], next)) {
        _queues.remove(key);
      }
      completer.complete();
    });
  }

  /// Ensures the window containing [blockIndex] is translated and persisted before returning.
  /// If [prefetchNextWindow] is true, schedules the next window asynchronously off the critical path.
  Future<ChapterTranslation> ensureBlockTranslated(
    Book book,
    int blockIndex, {
    required String targetLang,
    bool prefetchNextWindow = true,
    bool interactive = false,
  }) {
    final chapterIndex = book.chapterOf(blockIndex);
    final gen = _generationOf(book.id);
    final chGenKey = _chGenKey(book.id, targetLang, chapterIndex);
    final chGen = chapterGenerationOf(book.id, targetLang, chapterIndex);
    // Foreground demand pre-empts any stalled background lookahead prefetch on this lane.
    _yieldPrefetch(book.id, targetLang);
    final coalesceKey =
        '${book.id}::$targetLang::$gen::$chGen::$chapterIndex::$blockIndex::$prefetchNextWindow::$interactive';
    final existingFlight = _inFlightChapters[coalesceKey];
    if (existingFlight != null) return existingFlight;

    late final Future<ChapterTranslation> future;
    future = _serialize('${book.id}::$targetLang', () async {
      if (_isCancelled(book.id, gen, chGenKey: chGenKey, expectedChGen: chGen)) {
        throw const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled);
      }
      return _translateWindowAndPrefetch(
        book: book,
        chapterIndex: chapterIndex,
        targetBlockIndex: blockIndex,
        targetLang: targetLang,
        expectedGen: gen,
        chGenKey: chGenKey,
        expectedChGen: chGen,
        prefetchNextWindow: prefetchNextWindow,
        interactive: interactive,
      );
    }).whenComplete(() {
      if (identical(_inFlightChapters[coalesceKey], future)) {
        _inFlightChapters.remove(coalesceKey);
      }
    });

    _inFlightChapters[coalesceKey] = future;
    return future;
  }

  /// Translates an entire chapter ahead (e.g. user-triggered "Translate chapter ahead", FR-1),
  /// skipping blocks already cached on disk. Serializes per window to prevent blocking interactive playback.
    Future<ChapterTranslation> translateChapterAhead(
    Book book,
    int chapterIndex, {
    required String targetLang,
    void Function(int readyBlocks, int totalBlocks)? onProgress,
    bool Function()? shouldContinue,
    Future<void>? pauseSignal,
    int? expectedChapterGen,
    int? supersedeFromBlock,
    int? supersedeToBlock,
    Duration? maxRetryTime,
    int? maxFailures,
  }) async {
    final gen = _generationOf(book.id);
    final chGenKey = _chGenKey(book.id, targetLang, chapterIndex);
    final chGen = expectedChapterGen ?? chapterGenerationOf(book.id, targetLang, chapterIndex);
    _yieldPrefetch(book.id, targetLang);

    final windows = buildChapterWindows(book, chapterIndex);
    var existing = await store.loadChapter(
      book.id,
      chapterIndex,
      targetLang: targetLang,
      parserVersion: book.parserVersion,
    );
    final totalTranslatable = windows.fold<int>(0, (s, w) => s + w.blocks.length);
    final initialReady = windows.fold<int>(
      0,
      (s, w) => s + w.blocks.where((b) => existing?.blocks.containsKey(b.index) ?? false).length,
    );
    onProgress?.call(initialReady, totalTranslatable);

    ChapterTranslation emptyFallback() =>
        existing ??
        ChapterTranslation(
          chapterIndex: chapterIndex,
          parserVersion: book.parserVersion,
          targetLang: targetLang,
          translatorVersion: translatorVersion,
          model: model,
          blocks: const {},
        );

    if (windows.isEmpty) return emptyFallback();

    var purgedForReplacement = false;
    var intraDelta = const TranslationMemoryDelta();
    for (final w in windows) {
      if (_isCancelled(book.id, gen, chGenKey: chGenKey, expectedChGen: chGen)) {
        throw const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled);
      }
      if (shouldContinue != null && !shouldContinue()) {
        return emptyFallback();
      }
      var suspended = false;
      await _serialize('${book.id}::$targetLang', () async {
        if (_isCancelled(book.id, gen, chGenKey: chGenKey, expectedChGen: chGen)) {
          throw const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled);
        }
        if (shouldContinue != null && !shouldContinue()) {
          suspended = true;
          return;
        }
        existing = await store.loadChapter(
          book.id,
          chapterIndex,
          targetLang: targetLang,
          parserVersion: book.parserVersion,
        );
        final missing = [
          for (final b in w.blocks)
            if (!(existing?.blocks.containsKey(b.index) ?? false)) b,
        ];
        if (missing.isNotEmpty) {
          final memory = await store.loadMemory(
            book.id,
            targetLang: targetLang,
            parserVersion: book.parserVersion,
          );
          final promptMemory = memory.copy();
          if (!purgedForReplacement && supersedeFromBlock != null && supersedeToBlock != null) {
            promptMemory.purgeBlockRange(supersedeFromBlock, supersedeToBlock);
          }
          final chapterText = windows.expand((win) => win.blocks).map((b) => b.text).join('\n');
          final staticGlossary = promptMemory.selectPromptSubset(chapterText: chapterText);
          final systemInstruction = buildChapterSystemInstruction(
            book: book,
            targetLang: targetLang,
            chapterGlossarySubset: staticGlossary,
          );
          try {
            final committed = await _translateAndCommitSlice(
              book: book,
              chapterIndex: chapterIndex,
              blocks: missing,
              targetLang: targetLang,
              expectedGen: gen,
              chGenKey: chGenKey,
              expectedChGen: chGen,
              systemInstruction: systemInstruction,
              memory: memory,
              intraDelta: intraDelta,
              existingBlocks: existing?.blocks ?? const {},
              supersedeFromBlock: supersedeFromBlock,
              supersedeToBlock: supersedeToBlock,
              onPrepareMemoryForCommit: (supersedeFromBlock != null && supersedeToBlock != null)
                  ? (m) {
                      if (!purgedForReplacement) {
                        m.purgeBlockRange(supersedeFromBlock, supersedeToBlock);
                        purgedForReplacement = true;
                      }
                    }
                  : null,
              shouldContinue: shouldContinue,
              pauseSignal: pauseSignal,
              maxRetryTime: maxRetryTime,
              maxFailures: maxFailures,
            );
            intraDelta = _mergeDeltas(intraDelta, committed.addedDelta);
            existing = committed.chapter;
          } on _TranslationPausedSignal {
            suspended = true;
            return;
          }
        }
      });
      if (suspended) return emptyFallback();
      final doneCount = windows.fold<int>(
        0,
        (s, win) => s + win.blocks.where((b) => existing?.blocks.containsKey(b.index) ?? false).length,
      );
      onProgress?.call(doneCount, totalTranslatable);
    }
    return emptyFallback();
  }

  /// Explicit user-triggered "Re-translate chapter" (D5, R9): invalidates cache atomically with generation bump,
  /// releases the serialization queue so playback can restart immediately, then re-translates per window.
  Future<ChapterTranslation> retranslateChapter(
    Book book,
    int chapterIndex, {
    required String targetLang,
    void Function(int readyBlocks, int totalBlocks)? onProgress,
  }) async {
    final gen = _generationOf(book.id);
    _yieldPrefetch(book.id, targetLang);
    late final int nextChGen;
    await _serialize('${book.id}::$targetLang', () async {
      if (_isCancelled(book.id, gen)) {
        throw const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled);
      }
      final k = _chGenKey(book.id, targetLang, chapterIndex);
      nextChGen = (_chapterGenerations[k] ?? 0) + 1;
      _chapterGenerations[k] = nextChGen;
      // Preserve TranslationMemory canon until replacement commits cleanly (R9).
      await store.deleteChapter(
        book.id,
        chapterIndex,
        targetLang: targetLang,
      );
      if (!_chapterUpdates.isClosed && !_isCancelled(book.id, gen)) {
        _chapterUpdates.add((
          bookId: book.id,
          targetLang: targetLang,
          chapterIndex: chapterIndex,
          generation: nextChGen,
          invalidated: true,
        ));
      }
    });
    final ch = book.chapters[chapterIndex];
    return translateChapterAhead(
      book,
      chapterIndex,
      targetLang: targetLang,
      onProgress: onProgress,
      expectedChapterGen: nextChGen,
      supersedeFromBlock: ch.firstBlock,
      supersedeToBlock: ch.endBlock,
    );
  }

  /// Translates a footnote lazily outside the chapter write queue and caches under `(bookId, parserVersion, targetLang, noteId)`.
  Future<TranslatedNote> translateNote(
    Book book,
    String noteId, {
    required String targetLang,
    bool interactive = true,
  }) {
    final gen = _generationOf(book.id);
    final coalesceKey = '${book.id}::$targetLang::$gen::note::$noteId::$interactive';
    final inFlight = _inFlightNotes[coalesceKey];
    if (inFlight != null) return inFlight;

    Future<TranslatedNote> run() async {
      if (_isCancelled(book.id, gen)) {
        throw const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled);
      }
      final cached = await store.loadNote(
        book.id,
        noteId,
        targetLang: targetLang,
        parserVersion: book.parserVersion,
      );
      if (cached != null) return cached;

      final sourceNote = book.notes[noteId];
      if (sourceNote == null) {
        throw TranslationError('Footnote $noteId not found', reason: TranslationErrorReason.invalidRequest);
      }
      final memory = await store.loadMemory(
        book.id,
        targetLang: targetLang,
        parserVersion: book.parserVersion,
      );
      final noteText = sourceNote.blocks.map((b) => b.text).join('\n');
      final glossary = memory.selectPromptSubset(chapterText: noteText);
      final systemInstruction = buildChapterSystemInstruction(
        book: book,
        targetLang: targetLang,
        chapterGlossarySubset: glossary,
      );
      final encoded = [for (final b in sourceNote.blocks) encodeBlockForTranslation(b)];
      final userPrompt = buildWindowUserPrompt(
        encodedBlocks: encoded,
        previousContext: (isTranslated: false, snippets: const [], sourceSnippets: const []),
        lookaheadSource: const [],
        intraChapterDelta: const TranslationMemoryDelta(),
      );
      final request = TranslationWindowRequest(
        sourceLang: book.language,
        targetLang: targetLang,
        systemInstruction: systemInstruction,
        userPrompt: userPrompt,
        blocks: [for (final e in encoded) TranslationBlockInput(id: e.index, text: e.encodedText)],
        model: model,
      );
      final response = await _executeWithRetryBudget(
        request,
        bookId: book.id,
        expectedGen: gen,
        interactive: interactive,
      );
      final decoded = validateAndDecodeWindow(
        sourceBlocks: sourceNote.blocks,
        encodedBlocks: encoded,
        translatedById: response.blocks,
        sourceLang: book.language,
        targetLang: targetLang,
        contextSnippets: const [],
        memory: memory,
        speechCleanupVersion: speechCleanupVersion,
      );
      if (!decoded.validation.ok) {
        throw TranslationError(
          decoded.validation.hardErrors.join('; '),
          reason: TranslationErrorReason.validationExhausted,
        );
      }
      final note = TranslatedNote(
        noteId: noteId,
        parserVersion: book.parserVersion,
        targetLang: targetLang,
        translatorVersion: translatorVersion,
        model: model,
        blocks: [for (final b in sourceNote.blocks) decoded.blocks[b.index]!],
      );
      await store.saveNote(book.id, note, cancelled: () => _isCancelled(book.id, gen));
      return note;
    }

    late final Future<TranslatedNote> future;
    future = run().whenComplete(() {
      if (identical(_inFlightNotes[coalesceKey], future)) {
        _inFlightNotes.remove(coalesceKey);
      }
    });

    _inFlightNotes[coalesceKey] = future;
    return future;
  }

  Future<ChapterTranslation> _translateWindowAndPrefetch({
    required Book book,
    required int chapterIndex,
    required int targetBlockIndex,
    required String targetLang,
    required int expectedGen,
    required String chGenKey,
    required int expectedChGen,
    required bool prefetchNextWindow,
    bool interactive = false,
  }) async {
    final windows = buildChapterWindows(book, chapterIndex);
    var chapter = await store.loadChapter(
      book.id,
      chapterIndex,
      targetLang: targetLang,
      parserVersion: book.parserVersion,
    );
    if (windows.isEmpty) {
      return chapter ??
          ChapterTranslation(
            chapterIndex: chapterIndex,
            parserVersion: book.parserVersion,
            targetLang: targetLang,
            translatorVersion: translatorVersion,
            model: model,
            blocks: const {},
          );
    }

    var targetWindowIdx = windows.indexWhere(
      (w) => w.blocks.any((b) => b.index == targetBlockIndex),
    );
    if (targetWindowIdx < 0) {
      targetWindowIdx = windows.indexWhere((w) => w.lastBlock >= targetBlockIndex);
      if (targetWindowIdx < 0) targetWindowIdx = windows.length - 1;
    }

    final memory = await store.loadMemory(
      book.id,
      targetLang: targetLang,
      parserVersion: book.parserVersion,
    );
    final baseSnapshot = memory.copy();
    final chapterText = windows.expand((w) => w.blocks).map((b) => b.text).join('\n');
    final staticGlossary = baseSnapshot.selectPromptSubset(chapterText: chapterText);
    final systemInstruction = buildChapterSystemInstruction(
      book: book,
      targetLang: targetLang,
      chapterGlossarySubset: staticGlossary,
    );
    var intraDelta = const TranslationMemoryDelta();

    final win = windows[targetWindowIdx];
    final missing = [
      for (final b in win.blocks)
        if (!(chapter?.blocks.containsKey(b.index) ?? false)) b,
    ];
    if (missing.isNotEmpty) {
      final res = await _translateAndCommitSlice(
        book: book,
        chapterIndex: chapterIndex,
        blocks: missing,
        targetLang: targetLang,
        expectedGen: expectedGen,
        chGenKey: chGenKey,
        expectedChGen: expectedChGen,
        systemInstruction: systemInstruction,
        memory: memory,
        intraDelta: intraDelta,
        existingBlocks: chapter?.blocks ?? const {},
        interactive: interactive,
      );
      intraDelta = _mergeDeltas(intraDelta, res.addedDelta);
      chapter = res.chapter;
    }

    if (prefetchNextWindow && targetWindowIdx + 1 < windows.length) {
      _scheduleWindowPrefetch(
        book: book,
        chapterIndex: chapterIndex,
        nextWindow: windows[targetWindowIdx + 1],
        targetLang: targetLang,
        expectedGen: expectedGen,
        chGenKey: chGenKey,
        expectedChGen: expectedChGen,
        systemInstruction: systemInstruction,
        initialIntraDelta: intraDelta,
      );
    }

    return chapter!;
  }

  void _scheduleWindowPrefetch({
    required Book book,
    required int chapterIndex,
    required TranslationWindow nextWindow,
    required String targetLang,
    required int expectedGen,
    required String chGenKey,
    required int expectedChGen,
    required String systemInstruction,
    required TranslationMemoryDelta initialIntraDelta,
  }) {
    final prefetchKey = '${book.id}::$targetLang';
    final expectedPrefetchGen = _prefetchGenOf(prefetchKey);
    late final Future<void> task;
    task = _serialize(prefetchKey, () async {
      if (_isCancelled(
        book.id,
        expectedGen,
        prefetchKey: prefetchKey,
        expectedPrefetchGen: expectedPrefetchGen,
        chGenKey: chGenKey,
        expectedChGen: expectedChGen,
      )) {
        return;
      }
      final chapter = await store.loadChapter(
        book.id,
        chapterIndex,
        targetLang: targetLang,
        parserVersion: book.parserVersion,
      );
      final missing = [
        for (final b in nextWindow.blocks)
          if (!(chapter?.blocks.containsKey(b.index) ?? false)) b,
      ];
      if (missing.isEmpty) return;
      final memory = await store.loadMemory(
        book.id,
        targetLang: targetLang,
        parserVersion: book.parserVersion,
      );
      await _translateAndCommitSlice(
        book: book,
        chapterIndex: chapterIndex,
        blocks: missing,
        targetLang: targetLang,
        expectedGen: expectedGen,
        prefetchKey: prefetchKey,
        expectedPrefetchGen: expectedPrefetchGen,
        chGenKey: chGenKey,
        expectedChGen: expectedChGen,
        systemInstruction: systemInstruction,
        memory: memory,
        intraDelta: initialIntraDelta,
        existingBlocks: chapter?.blocks ?? const {},
        interactive: true,
      );
    }).catchError((Object _) {
      // Off-critical-path lookahead never aborts already-committed active windows (Spec 006 R5).
    }).whenComplete(() {
      _activePrefetches.remove(task);
    });
    _activePrefetches.add(task);
    unawaited(task);
  }

  Future<({ChapterTranslation chapter, TranslationMemoryDelta addedDelta})> _translateAndCommitSlice({
    required Book book,
    required int chapterIndex,
    required List<Block> blocks,
    required String targetLang,
    required int expectedGen,
    String? prefetchKey,
    int? expectedPrefetchGen,
    String? chGenKey,
    int? expectedChGen,
    required String systemInstruction,
    required TranslationMemory memory,
    required TranslationMemoryDelta intraDelta,
    required Map<int, TranslatedBlock> existingBlocks,
    bool interactive = false,
    int? supersedeFromBlock,
    int? supersedeToBlock,
    void Function(TranslationMemory)? onPrepareMemoryForCommit,
    bool Function()? shouldContinue,
    Future<void>? pauseSignal,
    Duration? maxRetryTime,
    int? maxFailures,
  }) async {
    final encoded = [for (final b in blocks) encodeBlockForTranslation(b)];
    final prevCtx = buildPreviousContext(book, chapterIndex, blocks.first.index, existingBlocks);
    final lookahead = buildLookaheadSource(book, chapterIndex, blocks.last.index);
    final contextSnippets = [...prevCtx.snippets, ...lookahead];
    final sourceContextSnippets = [...prevCtx.sourceSnippets, ...lookahead];
    final userPrompt = buildWindowUserPrompt(
      encodedBlocks: encoded,
      previousContext: prevCtx,
      lookaheadSource: lookahead,
      intraChapterDelta: intraDelta,
    );
    final request = TranslationWindowRequest(
      sourceLang: book.language,
      targetLang: targetLang,
      systemInstruction: systemInstruction,
      userPrompt: userPrompt,
      blocks: [for (final e in encoded) TranslationBlockInput(id: e.index, text: e.encodedText)],
      model: model,
    );

    // Try window once; on validation or invalidResponse (e.g. MAX_TOKENS), retry once then bisect (FR-4, R3).
    for (var validationAttempt = 0; validationAttempt < 2; validationAttempt++) {
      TranslationResponse? response;
      TranslationError? protocolError;
      try {
        response = await _executeWithRetryBudget(
          request,
          bookId: book.id,
          expectedGen: expectedGen,
          prefetchKey: prefetchKey,
          expectedPrefetchGen: expectedPrefetchGen,
          chGenKey: chGenKey,
          expectedChGen: expectedChGen,
          interactive: interactive,
          shouldContinue: shouldContinue,
          pauseSignal: pauseSignal,
          maxRetryTime: maxRetryTime,
          maxFailures: maxFailures,
        );
      } on TranslationError catch (e) {
        if (e.reason != TranslationErrorReason.invalidResponse) rethrow;
        protocolError = e;
      }

      if (_isCancelled(
        book.id,
        expectedGen,
        prefetchKey: prefetchKey,
        expectedPrefetchGen: expectedPrefetchGen,
        chGenKey: chGenKey,
        expectedChGen: expectedChGen,
      )) {
        throw const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled);
      }

      DecodedWindowResult? decoded;
      if (response != null) {
        decoded = validateAndDecodeWindow(
          sourceBlocks: blocks,
          encodedBlocks: encoded,
          translatedById: response.blocks,
          sourceLang: book.language,
          targetLang: targetLang,
          contextSnippets: contextSnippets,
          sourceContextSnippets: sourceContextSnippets,
          memory: memory,
          speechCleanupVersion: speechCleanupVersion,
        );
        if (decoded.validation.ok) {
          onPrepareMemoryForCommit?.call(memory);
          final allowRefine = memory.styleCard.trim().isEmpty || (chapterIndex == 0 && blocks.first.index < 8);
          final added = memory.merge(
            response.memoryDelta,
            firstSeenBlock: blocks.last.index,
            allowStyleRefinement: allowRefine,
            supersedeFromBlock: supersedeFromBlock,
            supersedeToBlock: supersedeToBlock,
          );
          await store.commitWindow(
            bookId: book.id,
            chapterIndex: chapterIndex,
            parserVersion: book.parserVersion,
            targetLang: targetLang,
            translatorVersion: translatorVersion,
            model: model,
            newBlocks: decoded.blocks,
            memory: memory,
            cancelled: () => _isCancelled(
              book.id,
              expectedGen,
              prefetchKey: prefetchKey,
              expectedPrefetchGen: expectedPrefetchGen,
              chGenKey: chGenKey,
              expectedChGen: expectedChGen,
            ),
          );
          if (!_chapterUpdates.isClosed &&
              !_isCancelled(
                book.id,
                expectedGen,
                prefetchKey: prefetchKey,
                expectedPrefetchGen: expectedPrefetchGen,
                chGenKey: chGenKey,
                expectedChGen: expectedChGen,
              )) {
            _chapterUpdates.add((
              bookId: book.id,
              targetLang: targetLang,
              chapterIndex: chapterIndex,
              generation: chapterGenerationOf(book.id, targetLang, chapterIndex),
              invalidated: false,
            ));
          }
          final updated = await store.loadChapter(
            book.id,
            chapterIndex,
            targetLang: targetLang,
            parserVersion: book.parserVersion,
          );
          return (
            chapter: updated ??
                ChapterTranslation(
                  chapterIndex: chapterIndex,
                  parserVersion: book.parserVersion,
                  targetLang: targetLang,
                  translatorVersion: translatorVersion,
                  model: model,
                  blocks: {...existingBlocks, ...decoded.blocks},
                ),
            addedDelta: added,
          );
        }
      }

      if (validationAttempt == 0) continue;

      if (blocks.length == 1) {
        if (protocolError != null) throw protocolError;
        throw TranslationError(
          decoded!.validation.hardErrors.join('; '),
          reason: TranslationErrorReason.validationExhausted,
        );
      }

      // Recursive bisection: preserves already-committed first half if second half fails (FR-4).
      final mid = blocks.length ~/ 2;
      final left = await _translateAndCommitSlice(
        book: book,
        chapterIndex: chapterIndex,
        blocks: blocks.sublist(0, mid),
        targetLang: targetLang,
        expectedGen: expectedGen,
        prefetchKey: prefetchKey,
        expectedPrefetchGen: expectedPrefetchGen,
        chGenKey: chGenKey,
        expectedChGen: expectedChGen,
        systemInstruction: systemInstruction,
        memory: memory,
        intraDelta: intraDelta,
        existingBlocks: existingBlocks,
        interactive: interactive,
        supersedeFromBlock: supersedeFromBlock,
        supersedeToBlock: supersedeToBlock,
        onPrepareMemoryForCommit: onPrepareMemoryForCommit,
        shouldContinue: shouldContinue,
        pauseSignal: pauseSignal,
        maxRetryTime: maxRetryTime,
        maxFailures: maxFailures,
      );
      final right = await _translateAndCommitSlice(
        book: book,
        chapterIndex: chapterIndex,
        blocks: blocks.sublist(mid),
        targetLang: targetLang,
        expectedGen: expectedGen,
        prefetchKey: prefetchKey,
        expectedPrefetchGen: expectedPrefetchGen,
        chGenKey: chGenKey,
        expectedChGen: expectedChGen,
        systemInstruction: systemInstruction,
        memory: memory,
        intraDelta: _mergeDeltas(intraDelta, left.addedDelta),
        existingBlocks: left.chapter.blocks,
        interactive: interactive,
        supersedeFromBlock: supersedeFromBlock,
        supersedeToBlock: supersedeToBlock,
        onPrepareMemoryForCommit: onPrepareMemoryForCommit,
        shouldContinue: shouldContinue,
        pauseSignal: pauseSignal,
        maxRetryTime: maxRetryTime,
        maxFailures: maxFailures,
      );
      return (
        chapter: right.chapter,
        addedDelta: _mergeDeltas(left.addedDelta, right.addedDelta),
      );
    }

    throw const TranslationError(
      'Validation retry loop exhausted',
      reason: TranslationErrorReason.validationExhausted,
    );
  }

  Future<TranslationResponse> _executeWithRetryBudget(
    TranslationWindowRequest request, {
    required String bookId,
    required int expectedGen,
    String? prefetchKey,
    int? expectedPrefetchGen,
    String? chGenKey,
    int? expectedChGen,
    bool interactive = false,
    bool Function()? shouldContinue,
    Future<void>? pauseSignal,
    Duration? maxRetryTime,
    int? maxFailures,
  }) async {
    var consecutiveFailures = 0;
    var activeRetryTime = Duration.zero;
    final budget = maxRetryTime ?? (interactive ? interactiveRetryBudget : maxActiveRetryTime);
    final failureLimit = maxFailures ?? (interactive ? interactiveMaxFailures : maxConsecutiveFailures);

    while (true) {
      if (_isCancelled(
        bookId,
        expectedGen,
        prefetchKey: prefetchKey,
        expectedPrefetchGen: expectedPrefetchGen,
        chGenKey: chGenKey,
        expectedChGen: expectedChGen,
      )) {
        throw const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled);
      }
      if (shouldContinue != null && !shouldContinue()) {
        throw const _TranslationPausedSignal();
      }
      final cancelSignal = _cancelSignalOf(bookId);
      final prefetchSignal = prefetchKey != null ? _prefetchSignalOf(prefetchKey) : null;
      final remainingBudget = budget - activeRetryTime;
      final startedAt = _now();
      try {
        final callFuture = engine.translateWindow(request, timeout: remainingBudget).then(
          (res) {
            onUsage?.call(res.usage, request.model);
            return res;
          },
          onError: (Object err, StackTrace st) {
            if (err is TranslationError && err.usage != null) {
              onUsage?.call(err.usage!, request.model);
            }
            Error.throwWithStackTrace(err, st);
          },
        );
        final race = Completer<TranslationResponse>();
        void cancelRace() {
          callFuture.ignore();
          if (!race.isCompleted) {
            race.completeError(
              const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled),
            );
          }
        }

        cancelSignal.future.then((_) => cancelRace());
        prefetchSignal?.future.then((_) => cancelRace());
        callFuture.then(
          (res) {
            if (!race.isCompleted) race.complete(res);
          },
          onError: (Object err, StackTrace st) {
            if (!race.isCompleted) race.completeError(err, st);
          },
        );
        return await race.future;
      } on TemporaryTranslationError catch (e) {
        if (_isCancelled(
          bookId,
          expectedGen,
          prefetchKey: prefetchKey,
          expectedPrefetchGen: expectedPrefetchGen,
          chGenKey: chGenKey,
          expectedChGen: expectedChGen,
        )) {
          throw const TranslationError('Translation cancelled', reason: TranslationErrorReason.cancelled);
        }
        if (shouldContinue != null && !shouldContinue()) {
          throw const _TranslationPausedSignal();
        }
        final finishedAt = _now();
        final rawElapsed = finishedAt.difference(startedAt);
        final attemptElapsed = rawElapsed.isNegative
            ? Duration.zero
            : (rawElapsed > maxSingleAttemptCharge ? maxSingleAttemptCharge : rawElapsed);
        final backoff = Duration(seconds: math.min(30, 1 << consecutiveFailures.clamp(0, 5)));
        consecutiveFailures++;
        final afterAttempt = activeRetryTime + attemptElapsed;
        if (consecutiveFailures >= failureLimit || afterAttempt + backoff >= budget) {
          throw _safeError(e);
        }
        activeRetryTime = afterAttempt + backoff;
        await Future.any<void>([
          _wait(backoff),
          cancelSignal.future,
          if (prefetchSignal != null) prefetchSignal.future,
          ?pauseSignal,
        ]);
        if (shouldContinue != null && !shouldContinue()) {
          throw const _TranslationPausedSignal();
        }
      } on TranslationError catch (e) {
        throw _safeError(e);
      }
    }
  }
}

class _TranslationPausedSignal implements Exception {
  const _TranslationPausedSignal();
}

TranslationMemoryDelta _mergeDeltas(TranslationMemoryDelta a, TranslationMemoryDelta b) => TranslationMemoryDelta(
  entities: [...a.entities, ...b.entities],
  terms: [...a.terms, ...b.terms],
  actionsIdioms: [...a.actionsIdioms, ...b.actionsIdioms],
  styleCard: b.styleCard ?? a.styleCard,
);
