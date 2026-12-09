// Atomic persistence interfaces and pure-Dart in-memory store for translated chapters, notes, and TranslationMemory
// (Spec 004, D4, D5, FR-4). Pure Dart, no Flutter or dart:io.

import '../book/model.dart';
import 'engine.dart';
import 'memory.dart';

String safeLangSegment(String raw) => raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

class TranslatedBlock {
  const TranslatedBlock({
    required this.index,
    required this.displayText,
    this.spans = const [],
    required this.speechText,
    this.speechVersion = currentSpeechCleanupVersion,
  });

  final int index;
  final String displayText;
  final List<TextSpanRange> spans;
  final String speechText;
  final int speechVersion;

  Map<String, Object?> toJson() => {
    'index': index,
    'displayText': displayText,
    'spans': [for (final s in spans) s.toJson()],
    'speechText': speechText,
    'speechVersion': speechVersion,
  };

  factory TranslatedBlock.fromJson(Map<String, Object?> json) => TranslatedBlock(
    index: json['index']! as int,
    displayText: json['displayText']! as String,
    spans: [
      for (final s in (json['spans'] as List<Object?>? ?? const []))
        TextSpanRange.fromJson(s! as Map<String, Object?>),
    ],
    speechText: json['speechText']! as String,
    speechVersion: json['speechVersion'] as int? ?? 1,
  );
}

class ChapterTranslation {
  const ChapterTranslation({
    required this.chapterIndex,
    required this.parserVersion,
    required this.targetLang,
    required this.translatorVersion,
    required this.model,
    required this.blocks,
  });

  final int chapterIndex;
  final int parserVersion;
  final String targetLang;
  final int translatorVersion;
  final String model;
  final Map<int, TranslatedBlock> blocks;

  Map<String, Object?> toJson() => {
    'chapterIndex': chapterIndex,
    'parserVersion': parserVersion,
    'targetLang': targetLang,
    'translatorVersion': translatorVersion,
    'model': model,
    'blocks': {for (final entry in blocks.entries) '${entry.key}': entry.value.toJson()},
  };

  factory ChapterTranslation.fromJson(Map<String, Object?> json) {
    final rawBlocks = json['blocks'] as Map<String, Object?>? ?? const {};
    return ChapterTranslation(
      chapterIndex: json['chapterIndex']! as int,
      parserVersion: json['parserVersion']! as int,
      targetLang: json['targetLang']! as String,
      translatorVersion: json['translatorVersion'] as int? ?? 1,
      model: json['model'] as String? ?? defaultTranslationModel,
      blocks: {
        for (final entry in rawBlocks.entries)
          int.parse(entry.key): TranslatedBlock.fromJson(entry.value! as Map<String, Object?>),
      },
    );
  }
}

class TranslatedNote {
  const TranslatedNote({
    required this.noteId,
    required this.parserVersion,
    required this.targetLang,
    required this.translatorVersion,
    required this.model,
    required this.blocks,
  });

  final String noteId;
  final int parserVersion;
  final String targetLang;
  final int translatorVersion;
  final String model;
  final List<TranslatedBlock> blocks;

  Map<String, Object?> toJson() => {
    'noteId': noteId,
    'parserVersion': parserVersion,
    'targetLang': targetLang,
    'translatorVersion': translatorVersion,
    'model': model,
    'blocks': [for (final b in blocks) b.toJson()],
  };

  factory TranslatedNote.fromJson(Map<String, Object?> json) => TranslatedNote(
    noteId: json['noteId']! as String,
    parserVersion: json['parserVersion']! as int,
    targetLang: json['targetLang']! as String,
    translatorVersion: json['translatorVersion'] as int? ?? 1,
    model: json['model'] as String? ?? defaultTranslationModel,
    blocks: [
      for (final b in (json['blocks'] as List<Object?>? ?? const []))
        TranslatedBlock.fromJson(b! as Map<String, Object?>),
    ],
  );
}

abstract interface class TranslationStore {
  Future<ChapterTranslation?> loadChapter(
    String bookId,
    int chapterIndex, {
    required String targetLang,
    required int parserVersion,
  });

  Future<void> commitWindow({
    required String bookId,
    required int chapterIndex,
    required int parserVersion,
    required String targetLang,
    required int translatorVersion,
    required String model,
    required Map<int, TranslatedBlock> newBlocks,
    required TranslationMemory memory,
    bool Function()? cancelled,
  });

  Future<TranslationMemory> loadMemory(
    String bookId, {
    required String targetLang,
    required int parserVersion,
  });

  Future<TranslatedNote?> loadNote(
    String bookId,
    String noteId, {
    required String targetLang,
    required int parserVersion,
  });

  Future<void> saveNote(
    String bookId,
    TranslatedNote note, {
    bool Function()? cancelled,
  });

  Future<void> deleteChapter(
    String bookId,
    int chapterIndex, {
    required String targetLang,
    int? parserVersion,
    int? fromBlock,
    int? toBlock,
  });

  Future<void> deleteBook(String bookId);
}

/// Pure-Dart in-memory [TranslationStore] for prototype, web, and unit tests.
class MemoryTranslationStore implements TranslationStore {
  final Map<String, ChapterTranslation> _chapters = {};
  final Map<String, ({int parserVersion, TranslationMemory memory})> _memories = {};
  final Map<String, TranslatedNote> _notes = {};

  String _chKey(String bookId, String lang, int ch) => '$bookId::${safeLangSegment(lang)}::$ch';
  String _memKey(String bookId, String lang) => '$bookId::${safeLangSegment(lang)}';
  String _noteKey(String bookId, String lang, String noteId) => '$bookId::${safeLangSegment(lang)}::$noteId';

  @override
  Future<ChapterTranslation?> loadChapter(
    String bookId,
    int chapterIndex, {
    required String targetLang,
    required int parserVersion,
  }) async {
    final ch = _chapters[_chKey(bookId, targetLang, chapterIndex)];
    if (ch == null || ch.parserVersion != parserVersion || ch.targetLang != targetLang) return null;
    return ch;
  }

  @override
  Future<TranslationMemory> loadMemory(
    String bookId, {
    required String targetLang,
    required int parserVersion,
  }) async {
    final entry = _memories[_memKey(bookId, targetLang)];
    if (entry == null || entry.parserVersion != parserVersion) return TranslationMemory();
    return entry.memory.copy();
  }

  @override
  Future<void> commitWindow({
    required String bookId,
    required int chapterIndex,
    required int parserVersion,
    required String targetLang,
    required int translatorVersion,
    required String model,
    required Map<int, TranslatedBlock> newBlocks,
    required TranslationMemory memory,
    bool Function()? cancelled,
  }) async {
    if (cancelled != null && cancelled()) return;
    final key = _chKey(bookId, targetLang, chapterIndex);
    final existing = _chapters[key];
    final validExisting = existing != null && existing.parserVersion == parserVersion && existing.targetLang == targetLang
        ? existing.blocks
        : const <int, TranslatedBlock>{};
    _chapters[key] = ChapterTranslation(
      chapterIndex: chapterIndex,
      parserVersion: parserVersion,
      targetLang: targetLang,
      translatorVersion: translatorVersion,
      model: model,
      blocks: {...validExisting, ...newBlocks},
    );
    _memories[_memKey(bookId, targetLang)] = (parserVersion: parserVersion, memory: memory.copy());
  }

  @override
  Future<TranslatedNote?> loadNote(
    String bookId,
    String noteId, {
    required String targetLang,
    required int parserVersion,
  }) async {
    final note = _notes[_noteKey(bookId, targetLang, noteId)];
    if (note == null || note.parserVersion != parserVersion || note.targetLang != targetLang) return null;
    return note;
  }

  @override
  Future<void> saveNote(
    String bookId,
    TranslatedNote note, {
    bool Function()? cancelled,
  }) async {
    if (cancelled != null && cancelled()) return;
    _notes[_noteKey(bookId, note.targetLang, note.noteId)] = note;
  }

  @override
  Future<void> deleteChapter(
    String bookId,
    int chapterIndex, {
    required String targetLang,
    int? parserVersion,
    int? fromBlock,
    int? toBlock,
  }) async {
    _chapters.remove(_chKey(bookId, targetLang, chapterIndex));
    if (parserVersion != null && fromBlock != null && toBlock != null) {
      final entry = _memories[_memKey(bookId, targetLang)];
      if (entry != null && entry.parserVersion == parserVersion) {
        entry.memory.purgeBlockRange(fromBlock, toBlock);
      }
    }
  }

  @override
  Future<void> deleteBook(String bookId) async {
    final prefix = '$bookId::';
    _chapters.removeWhere((k, _) => k.startsWith(prefix));
    _memories.removeWhere((k, _) => k.startsWith(prefix));
    _notes.removeWhere((k, _) => k.startsWith(prefix));
  }
}
