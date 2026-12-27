// Spoiler-free AI chapter recap engine, pure-Dart store, and coordinator (Spec 004, FR-6). Pure Dart, no Flutter/dart:io.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../book/bidi.dart';
import '../book/model.dart';
import 'engine.dart';
import 'memory.dart';
import 'store.dart';

const int recapSummarySchemaVersion = 2;

class CachedChapterSummary {
  const CachedChapterSummary({
    required this.chapterIndex,
    int? startChapterIndex,
    this.schemaVersion = recapSummarySchemaVersion,
    this.title = '',
    this.localizedTitle,
    this.preferTranslation,
    required this.parserVersion,
    required this.targetLang,
    required this.model,
    required this.endBlock,
    required this.summary,
    this.chapterGenerations = const {},
  }) : startChapterIndex = startChapterIndex ?? chapterIndex;

  final int chapterIndex;
  final int startChapterIndex;
  final int schemaVersion;
  final String title;
  final String? localizedTitle;
  final bool? preferTranslation;
  final int parserVersion;
  final String targetLang;
  final String model;

  /// Exclusive block index boundary (`book.chapters[chapterIndex].endBlock`).
  /// A cached summary is valid for reading boundary ONLY when `endBlock <= boundaryBlock` (FR-6).
  final int endBlock;
  final String summary;
  final Map<int, int> chapterGenerations;

  Map<String, Object?> toJson() => {
    'chapterIndex': chapterIndex,
    'startChapterIndex': startChapterIndex,
    'schemaVersion': schemaVersion,
    if (title.isNotEmpty) 'title': title,
    if (localizedTitle != null) 'localizedTitle': localizedTitle,
    if (preferTranslation != null) 'preferTranslation': preferTranslation,
    'parserVersion': parserVersion,
    'targetLang': targetLang,
    'model': model,
    'endBlock': endBlock,
    'summary': summary,
    if (chapterGenerations.isNotEmpty)
      'chapterGenerations': {for (final e in chapterGenerations.entries) '${e.key}': e.value},
  };

  factory CachedChapterSummary.fromJson(Map<String, Object?> json) {
    final chapterIndex = json['chapterIndex']! as int;
    final rawGens = json['chapterGenerations'] as Map<String, Object?>?;
    return CachedChapterSummary(
      chapterIndex: chapterIndex,
      startChapterIndex: json['startChapterIndex'] as int? ?? chapterIndex,
      schemaVersion: json['schemaVersion'] as int? ?? 1,
      title: json['title'] as String? ?? '',
      localizedTitle: json['localizedTitle'] is String ? json['localizedTitle']! as String : null,
      preferTranslation: json['preferTranslation'] is bool ? json['preferTranslation']! as bool : null,
      parserVersion: json['parserVersion']! as int,
      targetLang: json['targetLang']! as String,
      model: json['model'] as String? ?? defaultTranslationModel,
      endBlock: json['endBlock']! as int,
      summary: json['summary']! as String,
      chapterGenerations: rawGens == null
          ? const {}
          : {for (final e in rawGens.entries) int.parse(e.key): (e.value! as num).toInt()},
    );
  }
}

class RecapDocument {
  const RecapDocument({
    required this.parserVersion,
    required this.targetLang,
    this.chapters = const {},
    this.originalChapters = const {},
  });

  final int parserVersion;
  final String targetLang;
  final Map<int, CachedChapterSummary> chapters;

  /// Mode-specific cache for `preferTranslation == false` so Original and Translation never overwrite each other
  /// when `uiLang == translationTargetLang`. Legacy entries (`preferTranslation == null`) remain in [chapters].
  final Map<int, CachedChapterSummary> originalChapters;

  RecapDocument withSummary(CachedChapterSummary summary) =>
      summary.preferTranslation == false
          ? RecapDocument(
              parserVersion: summary.parserVersion,
              targetLang: summary.targetLang,
              chapters: chapters,
              originalChapters: {...originalChapters, summary.chapterIndex: summary},
            )
          : RecapDocument(
              parserVersion: summary.parserVersion,
              targetLang: summary.targetLang,
              chapters: {...chapters, summary.chapterIndex: summary},
              originalChapters: originalChapters,
            );

  Map<String, Object?> toJson() => {
    'parserVersion': parserVersion,
    'targetLang': targetLang,
    'chapters': {for (final e in chapters.entries) '${e.key}': e.value.toJson()},
    if (originalChapters.isNotEmpty)
      'originalChapters': {for (final e in originalChapters.entries) '${e.key}': e.value.toJson()},
  };

  factory RecapDocument.fromJson(Map<String, Object?> json) {
    final raw = json['chapters'] as Map<String, Object?>? ?? const {};
    final rawOrig = json['originalChapters'] as Map<String, Object?>? ?? const {};
    return RecapDocument(
      parserVersion: json['parserVersion']! as int,
      targetLang: json['targetLang']! as String,
      chapters: {
        for (final e in raw.entries)
          int.parse(e.key): CachedChapterSummary.fromJson(e.value! as Map<String, Object?>),
      },
      originalChapters: {
        for (final e in rawOrig.entries)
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
    this.title,
    this.usage = const TranslationUsage(inputTokens: 0, outputTokens: 0),
  });

  final String summary;
  final String? title;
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
1. Return "title": a concise translation of the provided "Chapter:" header into "${request.targetLang}" without inventing headings; return "" if the input "Chapter:" header is empty; preserve numbers, Roman numerals (e.g. "IV."), and canonical glossary names.
2. Return "summary": concise recap summarizing ONLY events, facts, and character actions explicitly present in the provided excerpt.
3. Never speculate, extrapolate, or mention future events beyond the excerpt.
4. Preserve canonical character and term names from the glossary if present.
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
            'title': {'type': 'STRING'},
            'summary': {'type': 'STRING'},
          },
          'required': ['title', 'summary'],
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
      final rawTitle = payload['title'];
      final title = rawTitle is String && rawTitle.trim().isNotEmpty ? rawTitle.trim() : null;
      return RecapResponse(summary: summary, title: title, usage: usage);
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
        ? existing
        : RecapDocument(parserVersion: summary.parserVersion, targetLang: summary.targetLang);
    _docs[key] = validExisting.withSummary(summary);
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

/// Filters [TranslationMemory] strictly to entries, aliases, and contrast hints
/// first seen at or before [maxBlock] (FR-6, Spec 006 R19).
TranslationMemory filterMemoryUpTo(TranslationMemory source, int maxBlock) {
  if (maxBlock < 0) return TranslationMemory(styleCard: source.styleCard);
  return TranslationMemory(
    entities: [
      for (final e in source.entities)
        if (e.firstSeenBlock <= maxBlock)
          EntityEntry(
            source: e.source,
            target: e.target,
            aliases: [
              for (final a in e.aliases)
                if ((e.aliasBlocks[a] ?? e.firstSeenBlock) <= maxBlock) a,
            ],
            aliasBlocks: {
              for (final b in e.aliasBlocks.entries)
                if (b.value <= maxBlock) b.key: b.value,
            },
            genderNote: (e.genderBlock ?? e.firstSeenBlock) <= maxBlock ? e.genderNote : '',
            genderBlock: (e.genderBlock ?? e.firstSeenBlock) <= maxBlock ? e.genderBlock : null,
            firstSeenBlock: e.firstSeenBlock,
          ),
    ],
    terms: [
      for (final t in source.terms)
        if (t.firstSeenBlock <= maxBlock)
          TermEntry(
            source: t.source,
            target: t.target,
            contrastWith: [
              for (final c in t.contrastWith)
                if ((t.contrastBlocks[c] ?? t.firstSeenBlock) <= maxBlock) c,
            ],
            contrastBlocks: {
              for (final b in t.contrastBlocks.entries)
                if (b.value <= maxBlock) b.key: b.value,
            },
            firstSeenBlock: t.firstSeenBlock,
          ),
    ],
    actionsIdioms: [for (final a in source.actionsIdioms) if (a.firstSeenBlock <= maxBlock) a],
    styleCard: source.styleCard,
  );
}

String _baseLang(String lang) => lang.trim().toLowerCase().split(RegExp(r'[-_]')).first;

String _composeChapterTitle(String first, String last, {required bool single}) {
  final f = first.trim();
  final l = last.trim();
  if (single) return l;
  if (f.isEmpty) return l;
  if (l.isEmpty) return f;
  return '$f – $l';
}

class RecapCoordinator {
  RecapCoordinator({
    required this.engine,
    required this.store,
    this.model = defaultTranslationModel,
    this.maxColdStartBatches = 8,
    this.batchCharTarget = 5000,
    this.supportsLocalizedTitle = false,
    this.onUsage,
  });

  final RecapEngine engine;
  final RecapStore store;
  final String model;
  final int maxColdStartBatches;
  final int batchCharTarget;
  final bool supportsLocalizedTitle;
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
    int? currentOffset,
    bool boundaryInOriginal = true,
    required String targetLang,
    required bool preferTranslation,
    TranslationStore? translationStore,
    int Function(int chapterIndex)? chapterGeneration,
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

    final currentChapter = book.chapterOf(safeBlock);
    final currentChapterCache = translationStore == null
        ? null
        : await translationStore.loadChapter(
            book.id,
            currentChapter,
            targetLang: targetLang,
            parserVersion: book.parserVersion,
          );

    var memoryMaxBlock = safeBlock;
    var liveInclusiveEndBlock = safeBlock;
    String? partialOriginalLastBlockText;
    if (currentOffset != null) {
      if (currentOffset <= 0) {
        liveInclusiveEndBlock = safeBlock - 1;
        memoryMaxBlock = safeBlock - 1;
      } else if (boundaryInOriginal) {
        final origText = book.blocks[safeBlock].text;
        if (currentOffset >= origText.length) {
          liveInclusiveEndBlock = safeBlock;
          memoryMaxBlock = safeBlock;
        } else {
          final safeEnd = clampToGraphemeBoundary(origText, currentOffset, roundDown: true);
          final slice = origText.substring(0, safeEnd).trim();
          partialOriginalLastBlockText = slice.isEmpty ? null : slice;
          liveInclusiveEndBlock = safeBlock - 1;
          memoryMaxBlock = safeBlock - 1;
        }
      } else {
        final trLen = currentChapterCache?.blocks[safeBlock]?.displayText.length;
        if (trLen != null && currentOffset >= trLen) {
          liveInclusiveEndBlock = safeBlock;
          memoryMaxBlock = safeBlock;
        } else {
          // Uncertain cross-language alignment for partial translated block: exclude conservatively (R19).
          liveInclusiveEndBlock = safeBlock - 1;
          memoryMaxBlock = safeBlock - 1;
        }
      }
    }

    final fullMemory = translationStore == null
        ? TranslationMemory()
        : await translationStore.loadMemory(
            book.id,
            targetLang: targetLang,
            parserVersion: book.parserVersion,
          );
    final memory = filterMemoryUpTo(fullMemory, memoryMaxBlock);
    final knownCharacters = memory.entities;

    final completedIndices = <int>[
      for (var c = 0; c < book.chapters.length; c++)
        if (book.chapters[c].endBlock <= safeBlock) c,
    ];
    final completedSet = completedIndices.toSet();

    final chapterTrCache = <int, ChapterTranslation?>{
      if (translationStore != null) currentChapter: currentChapterCache,
    };

    Future<ChapterTranslation?> loadChapterTranslation(int chapterIdx) async {
      if (translationStore == null) return null;
      if (chapterTrCache.containsKey(chapterIdx)) return chapterTrCache[chapterIdx];
      final loaded = await translationStore.loadChapter(
        book.id,
        chapterIdx,
        targetLang: targetLang,
        parserVersion: book.parserVersion,
      );
      chapterTrCache[chapterIdx] = loaded;
      return loaded;
    }

    Future<String?> translatedHeadingFor(int chapterIdx) async {
      if (translationStore == null || chapterIdx < 0 || chapterIdx >= book.chapters.length) return null;
      final ch = book.chapters[chapterIdx];
      if (ch.firstBlock < 0 || ch.firstBlock >= book.blocks.length) return null;
      if (book.blocks[ch.firstBlock].kind != BlockKind.heading) return null;
      final tr = await loadChapterTranslation(chapterIdx);
      final text = tr?.blocks[ch.firstBlock]?.displayText.trim();
      return text != null && text.isNotEmpty ? text : null;
    }

    Future<String?> translatedRangeHeading(int startIdx, int endIdx) async {
      if (startIdx == endIdx) return translatedHeadingFor(endIdx);
      final firstLoc = await translatedHeadingFor(startIdx);
      final lastLoc = await translatedHeadingFor(endIdx);
      if (firstLoc == null || lastLoc == null) return null;
      return '$firstLoc – $lastLoc';
    }

    Future<String> chapterTextForRange(int chapterIdx, int fromBlock, int inclusiveToBlock) async {
      if (inclusiveToBlock < fromBlock) return '';
      ChapterTranslation? tr;
      if (preferTranslation && translationStore != null) {
        tr = await loadChapterTranslation(chapterIdx);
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

    // Partition completed chapters into valid cached ranges (strict coverage & endBlock <= safeBlock) vs uncached.
    final validByStart = <int, List<CachedChapterSummary>>{};
    final candidateEntries = doc == null
        ? const <CachedChapterSummary>[]
        : preferTranslation
            ? doc.chapters.values
            : [
                ...doc.originalChapters.values,
                for (final c in doc.chapters.values)
                  if (c.preferTranslation == null) c,
              ];
    for (final cached in candidateEntries) {
      if (cached.schemaVersion < recapSummarySchemaVersion) continue;
      if (cached.parserVersion != book.parserVersion || cached.targetLang != targetLang) continue;
      if (cached.preferTranslation != null && cached.preferTranslation != preferTranslation) continue;
      if (cached.startChapterIndex < 0 ||
          cached.startChapterIndex > cached.chapterIndex ||
          cached.chapterIndex >= book.chapters.length) {
        continue;
      }
      if (cached.endBlock != book.chapters[cached.chapterIndex].endBlock || cached.endBlock > safeBlock) {
        continue;
      }
      var allValid = true;
      for (var c = cached.startChapterIndex; c <= cached.chapterIndex; c++) {
        if (!completedSet.contains(c)) {
          allValid = false;
          break;
        }
        if (chapterGeneration != null && (cached.chapterGenerations[c] ?? 0) != chapterGeneration(c)) {
          allValid = false;
          break;
        }
      }
      if (!allValid) continue;
      final rawTitle = cached.title.trim().isNotEmpty
          ? cached.title.trim()
          : _composeChapterTitle(
              book.chapters[cached.startChapterIndex].title,
              book.chapters[cached.chapterIndex].title,
              single: cached.startChapterIndex == cached.chapterIndex,
            );
      if (supportsLocalizedTitle &&
          cached.localizedTitle == null &&
          rawTitle.isNotEmpty &&
          _baseLang(book.language) != _baseLang(targetLang)) {
        final localHeading = await translatedRangeHeading(cached.startChapterIndex, cached.chapterIndex);
        if (localHeading == null) continue;
      }
      validByStart.putIfAbsent(cached.startChapterIndex, () => []).add(cached);
    }

    final cachedByStart = <int, CachedChapterSummary>{};
    final uncachedItems = <({int index, String title, int endBlock, String text})>[];
    for (var pos = 0; pos < completedIndices.length;) {
      final c = completedIndices[pos];
      final candidates = validByStart[c];
      CachedChapterSummary? best;
      if (candidates != null && candidates.isNotEmpty) {
        for (final cand in candidates) {
          if (best == null || cand.chapterIndex > best.chapterIndex) {
            best = cand;
          }
        }
      }
      if (best != null) {
        cachedByStart[c] = best;
        while (pos < completedIndices.length && completedIndices[pos] <= best.chapterIndex) {
          pos++;
        }
        continue;
      }
      final ch = book.chapters[c];
      final text = await chapterTextForRange(c, ch.firstBlock, ch.endBlock - 1);
      if (text.isNotEmpty) {
        uncachedItems.add((index: c, title: ch.title, endBlock: ch.endBlock, text: text));
      }
      pos++;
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
    final wholeLiveEnd = math.min(liveInclusiveEndBlock, chNow.endBlock - 1);
    final wholeLiveText = await chapterTextForRange(
      currentChapter,
      chNow.firstBlock,
      wholeLiveEnd,
    );
    final liveParts = <String>[
      if (wholeLiveText.isNotEmpty) wholeLiveText,
      if (partialOriginalLastBlockText != null &&
          safeBlock >= chNow.firstBlock &&
          safeBlock < chNow.endBlock &&
          book.blocks[safeBlock].isSpoken)
        partialOriginalLastBlockText,
    ];
    final liveText = liveParts.join('\n');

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
      final first = batch.first;
      final last = batch.last;
      final title = _composeChapterTitle(first.title, last.title, single: batch.length == 1);
      final batchGens = chapterGeneration == null
          ? const <int, int>{}
          : {for (final item in batch) item.index: chapterGeneration(item.index)};
      final batchMemory = filterMemoryUpTo(fullMemory, last.endBlock - 1);
      final subset = batchMemory.selectPromptSubset(chapterText: combinedText);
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
      final staleBatch = chapterGeneration != null &&
          batch.any((item) => chapterGeneration(item.index) != batchGens[item.index]);
      if (staleBatch) continue;
      final trimmedRespTitle = resp.title?.trim();
      final persistedLocalizedTitle = supportsLocalizedTitle
          ? (trimmedRespTitle ?? '')
          : (trimmedRespTitle != null && trimmedRespTitle.isNotEmpty ? trimmedRespTitle : null);
      final summary = CachedChapterSummary(
        chapterIndex: last.index,
        startChapterIndex: first.index,
        schemaVersion: recapSummarySchemaVersion,
        title: title,
        localizedTitle: persistedLocalizedTitle,
        preferTranslation: preferTranslation,
        parserVersion: book.parserVersion,
        targetLang: targetLang,
        model: model,
        endBlock: last.endBlock,
        summary: resp.summary,
        chapterGenerations: batchGens,
      );
      await store.saveChapterSummary(book.id, summary, cancelled: cancelled);
      cachedByStart[first.index] = summary;
      doneSteps++;
      onProgress?.call(doneSteps, totalSteps);
    }

    final sortedStarts = cachedByStart.keys.toList()..sort();
    final sections = <RecapSection>[];
    for (final startIdx in sortedStarts) {
      final cached = cachedByStart[startIdx]!;
      if (cached.summary.trim().isEmpty) continue;
      final persistedTitle = cached.localizedTitle?.trim();
      final String secTitle;
      if (persistedTitle != null && persistedTitle.isNotEmpty) {
        secTitle = persistedTitle;
      } else {
        final storeTitle = await translatedRangeHeading(cached.startChapterIndex, cached.chapterIndex);
        if (storeTitle != null) {
          secTitle = storeTitle;
        } else {
          secTitle = cached.title.trim().isNotEmpty
              ? cached.title.trim()
              : _composeChapterTitle(
                  book.chapters[cached.startChapterIndex].title,
                  book.chapters[cached.chapterIndex].title,
                  single: cached.startChapterIndex == cached.chapterIndex,
                );
        }
      }
      sections.add(
        RecapSection(
          chapterIndex: cached.startChapterIndex,
          title: secTitle,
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
      final liveTitle = chNow.title.trim();
      final resp = await engine.summarize(
        RecapRequest(
          sourceLang: book.language,
          targetLang: targetLang,
          chapterTitle: liveTitle,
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
          title: liveTitle,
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
