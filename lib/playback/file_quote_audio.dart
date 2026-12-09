// Disk-backed Audio Quote Resolver with AudioStore reuse and LRU-bounded quotes_cache/ (Spec 004, FR-7, SC-5).

import 'dart:async';
import 'dart:io';

import '../audio/audio_encoder.dart';
import '../audio/audio_store.dart';
import '../book/model.dart';
import '../library/library.dart';
import '../tts/engine.dart';
import '../tts/fingerprint.dart';
import '../tts/voices.dart';
import 'quote_audio.dart';

class FileQuoteAudioResolver implements QuoteAudioResolver {
  static const _retryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ];

  FileQuoteAudioResolver({
    required this.root,
    required this.audio,
    required this.encoder,
    required this.engine,
    required this.library,
    this.maxCachedClipsPerBook = 20,
    DateTime Function()? clock,
    Future<void> Function(Duration)? wait,
  }) : _clock = clock ?? DateTime.now,
       _wait = wait ?? Future<void>.delayed;

  final Directory root;
  final AudioStore audio;
  final AudioEncoder encoder;
  final TtsEngine engine;
  final Library library;
  final int maxCachedClipsPerBook;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _wait;

  final Map<String, Future<QuoteAudioClip>> _inFlight = {};
  int _globalGen = 0;
  final Map<String, int> _bookGens = {};

  static String _safeComp(String raw) => raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  Directory _cacheDir(String bookId) => Directory('${root.path}/books/${_safeComp(bookId)}/quotes_cache');

  File _cacheFile(String bookId, String fp) => File('${_cacheDir(bookId).path}/${_safeComp(fp)}.${encoder.extension}');

  @override
  bool hasCachedAudio({
    required String bookId,
    required String speechText,
    required VoiceProfile profile,
  }) {
    final fp = fingerprint(speechText, profile, audio.formatId);
    if (audio.has(fp, bookId: bookId)) return true;
    final f = _cacheFile(bookId, fp);
    return f.existsSync() && f.lengthSync() > 0;
  }

  @override
  Future<QuoteAudioClip> resolveQuoteAudio({
    required Book book,
    required String speechText,
    required VoiceProfile profile,
  }) {
    final fp = fingerprint(speechText, profile, audio.formatId);
    final est = Duration(milliseconds: (speechText.length * secondsPerChar * 1000).round().clamp(1200, 90000));

    final existingBookFile = audio.file(fp, bookId: book.id);
    if (existingBookFile != null) {
      return Future.value(
        QuoteAudioClip(
          fingerprint: fp,
          filePath: existingBookFile.path,
          reusedBookAudio: true,
          cacheHit: true,
          duration: est,
        ),
      );
    }

    final existingQuoteFile = _cacheFile(book.id, fp);
    if (existingQuoteFile.existsSync() && existingQuoteFile.lengthSync() > 0) {
      existingQuoteFile.setLastModifiedSync(_clock());
      return Future.value(
        QuoteAudioClip(
          fingerprint: fp,
          filePath: existingQuoteFile.path,
          reusedBookAudio: false,
          cacheHit: true,
          duration: est,
        ),
      );
    }

    final flightKey = '${book.id}::$fp';
    final existingFlight = _inFlight[flightKey];
    if (existingFlight != null) return existingFlight;

    final startGlobalGen = _globalGen;
    final startBookGen = _bookGens[book.id] ?? 0;

    final future = () async {
      late final TtsResult result;
      var retry = 0;
      while (true) {
        if (startGlobalGen != _globalGen || startBookGen != (_bookGens[book.id] ?? 0)) {
          throw StateError('Quote audio write cancelled');
        }
        try {
          result = await engine.synthesize(speechText, profile);
          break;
        } on TemporaryTtsError {
          if (startGlobalGen != _globalGen || startBookGen != (_bookGens[book.id] ?? 0)) {
            throw StateError('Quote audio write cancelled');
          }
          if (retry >= _retryDelays.length) rethrow;
          await _wait(_retryDelays[retry++]);
          if (startGlobalGen != _globalGen || startBookGen != (_bookGens[book.id] ?? 0)) {
            throw StateError('Quote audio write cancelled');
          }
        }
      }
      await library.recordUsage(
        modelId: profile.model,
        audioTokens: result.usage.audioTokens,
        inputTokens: result.usage.inputTokens ?? 0,
        at: _clock(),
      );
      if (startGlobalGen != _globalGen || startBookGen != (_bookGens[book.id] ?? 0)) {
        throw StateError('Quote audio write cancelled');
      }
      final tmpRoot = Directory('${root.path}/tmp/quotes')..createSync(recursive: true);
      final work = tmpRoot.createTempSync('q-');
      try {
        final pcm = File('${work.path}/input.pcm');
        final out = File('${work.path}/out.${encoder.extension}');
        await pcm.writeAsBytes(result.pcm, flush: true);
        await encoder.encode(pcmPath: pcm.path, outputPath: out.path, sampleRate: result.sampleRate);
        if (startGlobalGen != _globalGen || startBookGen != (_bookGens[book.id] ?? 0)) {
          throw StateError('Quote audio write cancelled');
        }
        final target = _cacheFile(book.id, fp);
        target.parent.createSync(recursive: true);
        out.renameSync(target.path);
        _evictOverflow(book.id);
        return QuoteAudioClip(
          fingerprint: fp,
          filePath: target.path,
          reusedBookAudio: false,
          cacheHit: false,
          duration: est,
        );
      } finally {
        if (work.existsSync()) work.deleteSync(recursive: true);
      }
    }();

    final tracked = future.whenComplete(() {
      _inFlight.remove(flightKey);
    });
    _inFlight[flightKey] = tracked;
    return tracked;
  }

  void _evictOverflow(String bookId) {
    final dir = _cacheDir(bookId);
    if (!dir.existsSync()) return;
    final files = dir.listSync(followLinks: false).whereType<File>().toList();
    if (files.length <= maxCachedClipsPerBook) return;
    files.sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));
    final excess = files.length - maxCachedClipsPerBook;
    for (var i = 0; i < excess; i++) {
      if (files[i].existsSync()) files[i].deleteSync();
    }
  }

  @override
  void removeBookCache(String bookId) {
    _bookGens[bookId] = (_bookGens[bookId] ?? 0) + 1;
    final dir = _cacheDir(bookId);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }

  @override
  void clearAllCache() {
    _globalGen++;
    final booksDir = Directory('${root.path}/books');
    if (!booksDir.existsSync()) return;
    for (final book in booksDir.listSync(followLinks: false).whereType<Directory>()) {
      final dir = Directory('${book.path}/quotes_cache');
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  }
}
