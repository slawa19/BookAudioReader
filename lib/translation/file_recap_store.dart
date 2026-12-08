// Disk-backed atomic persistence for spoiler-free chapter recaps (Spec 004, FR-6).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'recap.dart';
import 'store.dart';

class FileRecapStore implements RecapStore {
  FileRecapStore(this.root);

  final Directory root;
  final Map<String, Future<void>> _locks = {};
  final Map<String, int> _bookGens = {};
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

  File _recapFile(String bookId, String targetLang) =>
      File('${root.path}/books/$bookId/recaps/${safeLangSegment(targetLang)}.json');

  void _writeJsonAtomicSync(File target, Map<String, Object?> data) {
    target.parent.createSync(recursive: true);
    final tmp = File('${target.path}.${_tmpCounter++}.tmp');
    tmp.writeAsStringSync(jsonEncode(data), flush: true);
    tmp.renameSync(target.path);
  }

  @override
  Future<RecapDocument?> loadRecap(
    String bookId, {
    required String targetLang,
    required int parserVersion,
  }) async {
    final file = _recapFile(bookId, targetLang);
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString()) as Map<String, Object?>;
      final doc = RecapDocument.fromJson(decoded);
      if (doc.parserVersion != parserVersion || doc.targetLang != targetLang) {
        return null;
      }
      return doc;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> saveChapterSummary(
    String bookId,
    CachedChapterSummary summary, {
    bool Function()? cancelled,
  }) {
    return _serialized('$bookId::${summary.targetLang}', () async {
      final startGen = _bookGens[bookId] ?? 0;
      if ((cancelled != null && cancelled()) || startGen != (_bookGens[bookId] ?? 0)) return;
      final existing = await loadRecap(
        bookId,
        targetLang: summary.targetLang,
        parserVersion: summary.parserVersion,
      );
      if ((cancelled != null && cancelled()) || startGen != (_bookGens[bookId] ?? 0)) return;
      final next = RecapDocument(
        parserVersion: summary.parserVersion,
        targetLang: summary.targetLang,
        chapters: {...?existing?.chapters, summary.chapterIndex: summary},
      );
      _writeJsonAtomicSync(_recapFile(bookId, summary.targetLang), next.toJson());
    });
  }

  @override
  Future<void> deleteBook(String bookId) async {
    _bookGens[bookId] = (_bookGens[bookId] ?? 0) + 1;
    final pending = [
      for (final entry in _locks.entries)
        if (entry.key.startsWith('$bookId::')) entry.value.catchError((Object _) {}),
    ];
    if (pending.isNotEmpty) {
      await Future.wait(pending);
    }
    final dir = Directory('${root.path}/books/$bookId/recaps');
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  }
}
