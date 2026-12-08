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

  Future<void> _writeJsonAtomic(File target, Map<String, Object?> data) async {
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.${_tmpCounter++}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(target.path);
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
      if (cancelled != null && cancelled()) return;
      final existing = await loadRecap(
        bookId,
        targetLang: summary.targetLang,
        parserVersion: summary.parserVersion,
      );
      if (cancelled != null && cancelled()) return;
      final next = RecapDocument(
        parserVersion: summary.parserVersion,
        targetLang: summary.targetLang,
        chapters: {...?existing?.chapters, summary.chapterIndex: summary},
      );
      await _writeJsonAtomic(_recapFile(bookId, summary.targetLang), next.toJson());
    });
  }

  @override
  Future<void> deleteBook(String bookId) async {
    final dir = Directory('${root.path}/books/$bookId/recaps');
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
