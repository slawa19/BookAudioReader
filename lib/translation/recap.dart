// Spoiler-free AI chapter recap engine, pure-Dart store, and coordinator (Spec 004, FR-6). Pure Dart, no Flutter/dart:io.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../book/model.dart';
import 'engine.dart';
import 'memory.dart';
import 'store.dart';

class CachedChapterSummary {
  const CachedChapterSummary({
    required this.chapterIndex,
    required this.parserVersion,
    required this.targetLang,
    required this.model,
    required this.endBlock,
    required this.summary,
  });

  final int chapterIndex;
  final int parserVersion;
  final String targetLang;
  final String model;

  /// Exclusive block index boundary (`book.chapters[chapterIndex].endBlock`).
  /// A cached summary is valid for [currentBlock] only when `endBlock <= currentBlock` (FR-6).
  final int endBlock;
  final String summary;

  Map<String, Object?> toJson() => {
    'chapterIndex': chapterIndex,
    'parserVersion': parserVersion,
    'targetLang': targetLang,
    'model': model,
    'endBlock': endBlock,
    'summary': summary,
  };

  factory CachedChapterSummary.fromJson(Map<String, Object?> json) => CachedChapterSummary(
    chapterIndex: json['chapterIndex']! as int,
    parserVersion: json['parserVersion']! as int,
    targetLang: json['targetLang']! as String,
    model: json['model'] as String? ?? defaultTranslationModel,
    endBlock: json['endBlock']! as int,
    summary: json['summary']! as String,
  );
}

class RecapDocument {
  const RecapDocument({
    required this.parserVersion,
    required this.targetLang,
    this.chapters = const {},
  });

  final int parserVersion;
  final String targetLang;
  final Map<int, CachedChapterSummary> chapters;

  Map<String, Object?> toJson() => {
    'parserVersion': parserVersion,
    'targetLang': targetLang,
    'chapters': {for (final e in chapters.entries) '${e.key}': e.value.toJson()},
  };

  factory RecapDocument.fromJson(Map<String, Object?> json) {
    final raw = json['chapters'] as Map<String, Object?>? ?? const {};
    return RecapDocument(
      parserVersion: json['parserVersion']! as int,
      targetLang: json['targetLang']! as String,
      chapters: {
        for (final e in raw.entries)
          int.parse(e.key): CachedChapterSummary.fromJson(e.value! as Map<String, Object?>),
      },
    );
  }
}

class RecapRequest {
  const RecapRequest({
    required this.sourceLang,
    required this.targetLang,
    required this.chapterTitle,
    required this.text,
    required this.memorySubset,
    required this.isPartialPrefix,
    this.model = defaultTranslationModel,
  });

  final String sourceLang;
  final String targetLang;
  final String chapterTitle;
  final String text;
  final TranslationMemoryDelta memorySubset;
  final bool isPartialPrefix;
  final String model;
}

class RecapResponse {
  const RecapResponse({
    required this.summary,
    this.usage = const TranslationUsage(inputTokens: 0, outputTokens: 0),
  });

  final String summary;
  final TranslationUsage usage;
}

abstract interface class RecapEngine {
  Future<RecapResponse> summarize(RecapRequest request, {Duration? timeout});
}

class FakeRecapCall {
  FakeRecapCall(this.request);
  final RecapRequest request;
}

class FakeRecapEngine implements RecapEngine {
  FakeRecapEngine({this.onSummarize});

  final RecapResponse Function(RecapRequest request)? onSummarize;
  final calls = <FakeRecapCall>[];
  final List<Object> _queued = [];

  void enqueueError(TranslationError error) => _queued.add(error);

  void enqueueResponse(RecapResponse response) => _queued.add(response);

  @override
  Future<RecapResponse> summarize(RecapRequest request, {Duration? timeout}) async {
    calls.add(FakeRecapCall(request));
    if (_queued.isNotEmpty) {
      final next = _queued.removeAt(0);
      if (next is TranslationError) throw next;
      if (next is RecapResponse) return next;
    }
    if (onSummarize != null) return onSummarize!(request);
    final snippet = request.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final short = snippet.length > 90 ? '${snippet.substring(0, 90)}…' : snippet;
    return RecapResponse(
      summary: '[${request.targetLang}] ${request.chapterTitle.isEmpty ? "Section" : request.chapterTitle}: $short',
      usage: TranslationUsage(
        inputTokens: request.text.length ~/ 4 + 30,
        outputTokens: short.length ~/ 4 + 20,
      ),
    );
  }
}

class GeminiRecapEngine implements RecapEngine {
  GeminiRecapEngine({
    required String apiKey,
    required http.Client transport,
    this.timeout = const Duration(seconds: 60),
  }) : // Kept explicit so field stays private.
       // ignore: prefer_initializing_formals
       _apiKey = apiKey,
       // ignore: prefer_initializing_formals
       _transport = transport;

  final String _apiKey;
  final http.Client _transport;
  final Duration timeout;

  String _clean(String message) {
    if (_apiKey.isEmpty) return message;
    return message.replaceAll(_apiKey, '[REDACTED]').replaceAll(Uri.encodeComponent(_apiKey), '[REDACTED]');
  }

  @override
  Future<RecapResponse> summarize(RecapRequest request, {Duration? timeout}) async {
    if (_apiKey.isEmpty) {
      throw const TranslationError('Missing API key', reason: TranslationErrorReason.invalidKey);
    }
    final uri = Uri.https('generativelanguage.googleapis.com', '/v1beta/models/${request.model}:generateContent');
    final glossary = formatGlossarySection(request.memorySubset);
    final system = '''You write concise, spoiler-free story recaps in "${request.targetLang}".
Rules:
1. Summarize ONLY events, facts, and character actions explicitly present in the provided excerpt.
2. Never speculate, extrapolate, or mention future events beyond the excerpt.
3. Preserve canonical character and term names from the glossary if present.
${glossary.isEmpty ? '' : '\n[KNOWN GLOSSARY SO FAR]\n$glossary'}''';

    final body = jsonEncode({
      'system_instruction': {
        'parts': [
          {'text': system},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {
              'text':
                  'Chapter: "${request.chapterTitle}" (${request.isPartialPrefix ? "in-progress prefix up to reading position" : "completed section"}).\n\n${request.text}',
            },
          ],
        },
      ],
      'generationConfig': {
        'temperature': 0.2,
        'responseMimeType': 'application/json',
        'responseSchema': {
          'type': 'OBJECT',
          'properties': {
            'summary': {'type': 'STRING'},
          },
          'required': ['summary'],
        },
      },
    });

    final http.Response res;
    try {
      res = await _transport
          .post(
            uri,
            headers: {
              'content-type': 'application/json',
              'x-goog-api-key': _apiKey,
            },
            body: body,
          )
          .timeout(timeout ?? this.timeout);
    } on TimeoutException catch (e) {
      throw TemporaryTranslationError(_clean(e.toString()), reason: TranslationErrorReason.timeout);
    } catch (e) {
      throw TemporaryTranslationError(_clean(e.toString()), reason: TranslationErrorReason.network);
    }

    if (res.statusCode == 408 || res.statusCode == 429 || res.statusCode >= 500) {
      throw TemporaryTranslationError(
        _clean('HTTP ${res.statusCode}: ${res.body}'),
        reason: TranslationErrorReason.temporaryHttp,
        statusCode: res.statusCode,
      );
    }
    if (res.statusCode >= 400) {
      throw TranslationError(
        _clean('HTTP ${res.statusCode}: ${res.body}'),
        reason: res.statusCode == 401 || res.statusCode == 403
            ? TranslationErrorReason.invalidKey
            : res.statusCode == 402
            ? TranslationErrorReason.paymentRequired
            : TranslationErrorReason.invalidRequest,
        statusCode: res.statusCode,
      );
    }

    try {
      final decoded = jsonDecode(res.body) as Map<String, Object?>;
      final usageMeta = decoded['usageMetadata'] as Map<String, Object?>?;
      final usage = TranslationUsage(
        inputTokens: usageMeta?['promptTokenCount'] as int? ?? 0,
        outputTokens: usageMeta?['candidatesTokenCount'] as int? ?? 0,
        cachedInputTokens: usageMeta?['cachedContentTokenCount'] as int? ?? 0,
      );
      final candidates = decoded['candidates'] as List<Object?>? ?? const [];
      if (candidates.isEmpty) {
        throw TranslationError('Empty candidates', reason: TranslationErrorReason.invalidResponse, usage: usage);
      }
      final cand = candidates.first! as Map<String, Object?>;
      final finishReason = cand['finishReason'] as String?;
      if (finishReason == 'SAFETY' || finishReason == 'RECITATION') {
        throw TranslationError(
          'Blocked ($finishReason)',
          reason: finishReason == 'SAFETY' ? TranslationErrorReason.safety : TranslationErrorReason.recitation,
          usage: usage,
        );
      }
      final content = cand['content']! as Map<String, Object?>;
      final parts = content['parts']! as List<Object?>;
      final text = [for (final p in parts) (p! as Map<String, Object?>)['text'] as String? ?? ''].join();
      final payload = jsonDecode(text) as Map<String, Object?>;
      final summary = (payload['summary'] as String? ?? '').trim();
      if (summary.isEmpty) {
        throw TranslationError('Empty recap summary', reason: TranslationErrorReason.invalidResponse, usage: usage);
      }
      return RecapResponse(summary: summary, usage: usage);
    } on TranslationError {
      rethrow;
    } catch (e) {
      throw TranslationError(_clean(e.toString()), reason: TranslationErrorReason.invalidResponse);
    }
  }
}

abstract interface class RecapStore {
  Future<RecapDocument?> loadRecap(
    String bookId, {
    required String targetLang,
    required int parserVersion,
  });

  Future<void> saveChapterSummary(
    String bookId,
    CachedChapterSummary summary, {
    bool Function()? cancelled,
  });

  Future<void> deleteBook(String bookId);
}

class MemoryRecapStore implements RecapStore {
  final Map<String, RecapDocument> _docs = {};

  String _key(String bookId, String lang) => '$bookId::${safeLangSegment(lang)}';

  @override
  Future<RecapDocument?> loadRecap(
    String bookId, {
    required String targetLang,
    required int parserVersion,
  }) async {
    final doc = _docs[_key(bookId, targetLang)];
    if (doc == null || doc.parserVersion != parserVersion || doc.targetLang != targetLang) return null;
    return doc;
  }

  @override
  Future<void> saveChapterSummary(
    String bookId,
    CachedChapterSummary summary, {
    bool Function()? cancelled,
  }) async {
    if (cancelled != null && cancelled()) return;
    final key = _key(bookId, summary.targetLang);
    final existing = _docs[key];
    final validExisting = existing != null &&
            existing.parserVersion == summary.parserVersion &&
            existing.targetLang == summary.targetLang
        ? existing.chapters
        : const <int, CachedChapterSummary>{};
    _docs[key] = RecapDocument(
      parserVersion: summary.parserVersion,
      targetLang: summary.targetLang,
      chapters: {...validExisting, summary.chapterIndex: summary},
    );
  }

  @override
  Future<void> deleteBook(String bookId) async {
    final prefix = '$bookId::';
    _docs.removeWhere((k, _) => k.startsWith(prefix));
  }
}

class RecapSection {
  const RecapSection({
    required this.chapterIndex,
    required this.title,
    required this.summary,
    required this.isLivePrefix,
  });

  final int chapterIndex;
  final String title;
  final String summary;
  final bool isLivePrefix;
}

class RecapResult {
  const RecapResult({
    required this.targetLang,
    required this.sections,
    required this.knownCharacters,
    required this.usage,
    this.truncatedOldChapters = false,
  });

  final String targetLang;
  final List<RecapSection> sections;
  final List<EntityEntry> knownCharacters;
  final TranslationUsage usage;
  final bool truncatedOldChapters;

  bool get isEmpty => sections.isEmpty && knownCharacters.isEmpty;
}

/// Filters [TranslationMemory] strictly to entries first seen at or before [maxBlock] (FR-6).
TranslationMemory filterMemoryUpTo(TranslationMemory source, int maxBlock) => TranslationMemory(
  entities: [for (final e in source.entities) if (e.firstSeenBlock <= maxBlock) e],
  terms: [for (final t in source.terms) if (t.firstSeenBlock <= maxBlock) t],
  actionsIdioms: [for (final a in source.actionsIdioms) if (a.firstSeenBlock <= maxBlock) a],
  styleCard: source.styleCard,
);

class RecapCoordinator {
  RecapCoordinator({
    required this.engine,
    required this.store,
    this.model = defaultTranslationModel,
    this.maxColdStartBatches = 8,
    this.batchCharTarget = 5000,
    this.onUsage,
  });

  final RecapEngine engine;
  final RecapStore store;
  final String model;
  final int maxColdStartBatches;
  final int batchCharTarget;
  final void Function(TranslationUsage usage, String model)? onUsage;

  final Map<String, int> _generations = {};
  final Set<String> _deletedBooks = {};

  int _genOf(String bookId) => _generations[bookId] ?? 0;

  void cancelBook(String bookId) {
    _generations[bookId] = _genOf(bookId) + 1;
  }

  Future<void> deleteBook(String bookId) async {
    _deletedBooks.add(bookId);
    cancelBook(bookId);
    await store.deleteBook(bookId);
  }

  void restoreBook(String bookId) {
    _deletedBooks.remove(bookId);
  }

  Future<RecapResult> recapUpTo(
    Book book, {
    required int currentBlock,
    required String targetLang,
    required bool preferTranslation,
    TranslationStore? translationStore,
    void Function(int doneSteps, int totalSteps)? onProgress,
  }) async {
    final safeBlock = currentBlock.clamp(0, book.blocks.length - 1);
    final gen = _genOf(book.id);
    bool cancelled() => _genOf(book.id) != gen || _deletedBooks.contains(book.id);

    final doc = await store.loadRecap(
      book.id,
      targetLang: targetLang,
      parserVersion: book.parserVersion,
    );
    final memory = translationStore == null
        ? TranslationMemory()
        : filterMemoryUpTo(
            await translationStore.loadMemory(
              book.id,
              targetLang: targetLang,
              parserVersion: book.parserVersion,
            ),
            safeBlock,
          );
    final knownCharacters = memory.entities;

    final completedIndices = <int>[
      for (var c = 0; c < book.chapters.length; c++)
        if (book.chapters[c].endBlock <= safeBlock) c,
    ];
    final currentChapter = book.chapterOf(safeBlock);

    Future<String> chapterTextForRange(int chapterIdx, int fromBlock, int inclusiveToBlock) async {
      ChapterTranslation? tr;
      if (preferTranslation && translationStore != null) {
        tr = await translationStore.loadChapter(
          book.id,
          chapterIdx,
          targetLang: targetLang,
          parserVersion: book.parserVersion,
        );
      }
      final parts = <String>[];
      for (var b = fromBlock; b <= inclusiveToBlock; b++) {
        final blk = book.blocks[b];
        if (!blk.isSpoken) continue;
        final text = (tr?.blocks[b]?.displayText ?? blk.text).trim();
        if (text.isNotEmpty) parts.add(text);
      }
      return parts.join('\n');
    }

    // Partition completed chapters into cached (valid endBlock <= safeBlock) vs uncached.
    final cachedByChapter = <int, CachedChapterSummary>{};
    final uncachedItems = <({int index, String title, int endBlock, String text})>[];
    for (final c in completedIndices) {
      final ch = book.chapters[c];
      final cached = doc?.chapters[c];
      // Strict spoiler check: cached chapter summary is usable ONLY if `endBlock <= safeBlock` (FR-6).
      if (cached != null &&
          cached.parserVersion == book.parserVersion &&
          cached.targetLang == targetLang &&
          cached.endBlock == ch.endBlock &&
          cached.endBlock <= safeBlock) {
        cachedByChapter[c] = cached;
        continue;
      }
      final text = await chapterTextForRange(c, ch.firstBlock, ch.endBlock - 1);
      if (text.isEmpty) continue;
      uncachedItems.add((index: c, title: ch.title, endBlock: ch.endBlock, text: text));
    }

    // Keep per-chapter summaries whenever <= 6 chapters need work; only coalesce tiny chapters on deep cold starts.
    final uncachedBatches = <List<({int index, String title, int endBlock, String text})>>[];
    if (uncachedItems.length <= 6) {
      for (final item in uncachedItems) {
        uncachedBatches.add([item]);
      }
    } else {
      var currentBatch = <({int index, String title, int endBlock, String text})>[];
      var batchChars = 0;
      for (final item in uncachedItems) {
        final contiguous = currentBatch.isEmpty || currentBatch.last.index + 1 == item.index;
        if (currentBatch.isNotEmpty && (!contiguous || batchChars + item.text.length > batchCharTarget)) {
          uncachedBatches.add(currentBatch);
          currentBatch = [];
          batchChars = 0;
        }
        currentBatch.add(item);
        batchChars += item.text.length;
      }
      if (currentBatch.isNotEmpty) uncachedBatches.add(currentBatch);
    }

    final truncatedOld = uncachedBatches.length > maxColdStartBatches;
    final batchesToRun = truncatedOld
        ? uncachedBatches.sublist(uncachedBatches.length - maxColdStartBatches)
        : uncachedBatches;

    final chNow = book.chapters[currentChapter];
    final liveText = await chapterTextForRange(
      currentChapter,
      chNow.firstBlock,
      safeBlock < chNow.endBlock ? safeBlock : chNow.endBlock - 1,
    );

    final totalSteps = batchesToRun.length + (liveText.isNotEmpty ? 1 : 0);
    var doneSteps = 0;
    var totalUsage = const TranslationUsage(inputTokens: 0, outputTokens: 0);
    onProgress?.call(doneSteps, totalSteps);

    for (final batch in batchesToRun) {
      if (cancelled()) {
        throw const TranslationError('Recap cancelled', reason: TranslationErrorReason.cancelled);
      }
      final combinedText = [
        for (final item in batch)
          if (item.title.trim().isNotEmpty) '${item.title}\n${item.text}' else item.text,
      ].join('\n\n');
      final last = batch.last;
      final title = batch.length == 1
          ? last.title
          : '${batch.first.title} – ${last.title}';
      final subset = memory.selectPromptSubset(chapterText: combinedText);
      final resp = await engine.summarize(
        RecapRequest(
          sourceLang: book.language,
          targetLang: targetLang,
          chapterTitle: title,
          text: combinedText,
          memorySubset: subset,
          isPartialPrefix: false,
          model: model,
        ),
      );
      totalUsage = totalUsage + resp.usage;
      onUsage?.call(resp.usage, model);
      if (cancelled()) {
        throw const TranslationError('Recap cancelled', reason: TranslationErrorReason.cancelled);
      }
      final summary = CachedChapterSummary(
        chapterIndex: last.index,
        parserVersion: book.parserVersion,
        targetLang: targetLang,
        model: model,
        endBlock: last.endBlock,
        summary: resp.summary,
      );
      await store.saveChapterSummary(book.id, summary, cancelled: cancelled);
      cachedByChapter[last.index] = summary;
      doneSteps++;
      onProgress?.call(doneSteps, totalSteps);
    }

    final sections = <RecapSection>[];
    for (final c in completedIndices) {
      final cached = cachedByChapter[c];
      if (cached == null || cached.summary.trim().isEmpty) continue;
      sections.add(
        RecapSection(
          chapterIndex: c,
          title: book.chapters[c].title,
          summary: cached.summary,
          isLivePrefix: false,
        ),
      );
    }

    // Current in-progress chapter prefix [firstBlock .. currentBlock] is ALWAYS live and NEVER written to disk cache.
    if (liveText.isNotEmpty) {
      if (cancelled()) {
        throw const TranslationError('Recap cancelled', reason: TranslationErrorReason.cancelled);
      }
      final subset = memory.selectPromptSubset(chapterText: liveText);
      final resp = await engine.summarize(
        RecapRequest(
          sourceLang: book.language,
          targetLang: targetLang,
          chapterTitle: chNow.title,
          text: liveText,
          memorySubset: subset,
          isPartialPrefix: true,
          model: model,
        ),
      );
      totalUsage = totalUsage + resp.usage;
      onUsage?.call(resp.usage, model);
      sections.add(
        RecapSection(
          chapterIndex: currentChapter,
          title: chNow.title,
          summary: resp.summary,
          isLivePrefix: true,
        ),
      );
      doneSteps++;
      onProgress?.call(doneSteps, totalSteps);
    }

    return RecapResult(
      targetLang: targetLang,
      sections: sections,
      knownCharacters: knownCharacters,
      usage: totalUsage,
      truncatedOldChapters: truncatedOld,
    );
  }
}
