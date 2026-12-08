// Disk-backed atomic persistence for translated chapters, notes, and TranslationMemory (Spec 004, D4, D5, FR-4).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'memory.dart';
import 'store.dart';

class FileTranslationStore implements TranslationStore {
  FileTranslationStore(this.root);

  final Directory root;
  final Map<String, Future<void>> _locks = {};
  var _tmpCounter = 0;

  Future<T> _serialized<T>(String key, Future<T> Function() action) {
    final prev = _locks[key] ?? Future.value();
    final completer = Completer<void>();
    final next = completer.future;
    _locks[key] = next;
    return prev.then((_) => action()).whenComplete(() {
      if (identical(_locks[key], next)) {
        _locks.remove(key);
      }
      completer.complete();
    });
  }

  Directory _langDir(String bookId, String targetLang) =>
      Directory('${root.path}/books/$bookId/translations/${safeLangSegment(targetLang)}');

  File _chapterFile(String bookId, String targetLang, int chapterIndex) =>
      File('${_langDir(bookId, targetLang).path}/ch_$chapterIndex.json');

  File _memoryFile(String bookId, String targetLang) =>
      File('${_langDir(bookId, targetLang).path}/memory.json');

  File _noteFile(String bookId, String targetLang, String noteId) {
    final digest = sha256.convert(utf8.encode(noteId)).toString().substring(0, 16);
    return File('${_langDir(bookId, targetLang).path}/notes/$digest.json');
  }

  Future<void> _writeJsonAtomic(File target, Map<String, Object?> data) async {
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.${_tmpCounter++}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(target.path);
  }

  @override
  Future<ChapterTranslation?> loadChapter(
    String bookId,
    int chapterIndex, {
    required String targetLang,
    required int parserVersion,
  }) async {
    final file = _chapterFile(bookId, targetLang, chapterIndex);
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString()) as Map<String, Object?>;
      final chapter = ChapterTranslation.fromJson(decoded);
      // Structural invalidation only on parserVersion or targetLang mismatch; never on translatorVersion or model (D5).
      if (chapter.parserVersion != parserVersion || chapter.targetLang != targetLang) {
        return null;
      }
      return chapter;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<TranslationMemory> loadMemory(
    String bookId, {
    required String targetLang,
    required int parserVersion,
  }) async {
    final file = _memoryFile(bookId, targetLang);
    if (!await file.exists()) return TranslationMemory();
    try {
      final decoded = jsonDecode(await file.readAsString()) as Map<String, Object?>;
      if ((decoded['parserVersion'] as int? ?? 1) != parserVersion) {
        return TranslationMemory();
      }
      return TranslationMemory.fromJson(decoded);
    } catch (_) {
      return TranslationMemory();
    }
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
  }) {
    return _serialized('$bookId::$targetLang', () async {
      if (cancelled != null && cancelled()) return;
      final existing = await loadChapter(
        bookId,
        chapterIndex,
        targetLang: targetLang,
        parserVersion: parserVersion,
      );
      if (cancelled != null && cancelled()) return;
      final mergedBlocks = <int, TranslatedBlock>{
        ...?existing?.blocks,
        ...newBlocks,
      };
      final chapter = ChapterTranslation(
        chapterIndex: chapterIndex,
        parserVersion: parserVersion,
        targetLang: targetLang,
        translatorVersion: translatorVersion,
        model: model,
        blocks: mergedBlocks,
      );
      await _writeJsonAtomic(_chapterFile(bookId, targetLang, chapterIndex), chapter.toJson());
      if (cancelled != null && cancelled()) return;
      await _writeJsonAtomic(_memoryFile(bookId, targetLang), {
        'parserVersion': parserVersion,
        'targetLang': targetLang,
        ...memory.toJson(),
      });
    });
  }

  @override
  Future<TranslatedNote?> loadNote(
    String bookId,
    String noteId, {
    required String targetLang,
    required int parserVersion,
  }) async {
    final file = _noteFile(bookId, targetLang, noteId);
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString()) as Map<String, Object?>;
      final note = TranslatedNote.fromJson(decoded);
      if (note.parserVersion != parserVersion || note.targetLang != targetLang || note.noteId != noteId) {
        return null;
      }
      return note;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> saveNote(
    String bookId,
    TranslatedNote note, {
    bool Function()? cancelled,
  }) {
    return _serialized('$bookId::${note.targetLang}', () async {
      if (cancelled != null && cancelled()) return;
      await _writeJsonAtomic(_noteFile(bookId, note.targetLang, note.noteId), note.toJson());
    });
  }

  @override
  Future<void> deleteChapter(
    String bookId,
    int chapterIndex, {
    required String targetLang,
  }) {
    return _serialized('$bookId::$targetLang', () async {
      final file = _chapterFile(bookId, targetLang, chapterIndex);
      if (await file.exists()) await file.delete();
    });
  }

  @override
  Future<void> deleteBook(String bookId) async {
    final dir = Directory('${root.path}/books/$bookId/translations');
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
