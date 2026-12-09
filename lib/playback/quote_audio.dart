// Pure-Dart Audio Quote Resolver contract and in-memory/Web fake (Spec 004, FR-7). Zero dart:io.

import 'dart:async';

import '../audio/audio_store.dart';
import '../book/model.dart';
import '../tts/fingerprint.dart';
import '../tts/voices.dart';

class QuoteAudioClip {
  const QuoteAudioClip({
    required this.fingerprint,
    required this.filePath,
    required this.reusedBookAudio,
    required this.cacheHit,
    required this.duration,
  });

  final String fingerprint;
  final String? filePath;
  final bool reusedBookAudio;
  final bool cacheHit;
  final Duration duration;
}

abstract interface class QuotePreviewPlayer {
  Stream<({bool playing, Duration position, Duration duration, bool failed})> get events;
  Future<Duration> playFile(String path, {Duration? fallbackDuration});
  Future<void> stop();
}

abstract interface class QuoteAudioResolver {
  bool hasCachedAudio({
    required String bookId,
    required String speechText,
    required VoiceProfile profile,
  });

  Future<QuoteAudioClip> resolveQuoteAudio({
    required Book book,
    required String speechText,
    required VoiceProfile profile,
  });

  void removeBookCache(String bookId);

  void clearAllCache();
}

/// Prototype/Web fake resolver: respects D4 cache-hit semantics against AudioStore + quotes_cache memory set.
class FakeQuoteAudioResolver implements QuoteAudioResolver {
  FakeQuoteAudioResolver({required this.audio, this.delay = const Duration(milliseconds: 250)});

  final AudioStore audio;
  final Duration delay;
  final Set<String> _quotesCache = {};

  String _key(String bookId, String fp) => '$bookId::$fp';

  @override
  bool hasCachedAudio({
    required String bookId,
    required String speechText,
    required VoiceProfile profile,
  }) {
    final fp = fingerprint(speechText, profile, audio.formatId);
    return audio.has(fp, bookId: bookId) || _quotesCache.contains(_key(bookId, fp));
  }

  @override
  Future<QuoteAudioClip> resolveQuoteAudio({
    required Book book,
    required String speechText,
    required VoiceProfile profile,
  }) async {
    final fp = fingerprint(speechText, profile, audio.formatId);
    final duration = Duration(milliseconds: (speechText.length * secondsPerChar * 1000).round().clamp(1200, 90000));
    if (audio.has(fp, bookId: book.id)) {
      return QuoteAudioClip(
        fingerprint: fp,
        filePath: audio.file(fp, bookId: book.id)?.path,
        reusedBookAudio: true,
        cacheHit: true,
        duration: duration,
      );
    }
    final key = _key(book.id, fp);
    if (_quotesCache.contains(key)) {
      return QuoteAudioClip(
        fingerprint: fp,
        filePath: null,
        reusedBookAudio: false,
        cacheHit: true,
        duration: duration,
      );
    }
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    _quotesCache.add(key);
    return QuoteAudioClip(
      fingerprint: fp,
      filePath: null,
      reusedBookAudio: false,
      cacheHit: false,
      duration: duration,
    );
  }

  @override
  void removeBookCache(String bookId) => _quotesCache.removeWhere((k) => k.startsWith('$bookId::'));

  @override
  void clearAllCache() => _quotesCache.clear();
}

abstract interface class QuoteExporter {
  Future<String> exportMp4({
    required List<int> cardPngBytes,
    required String audioPath,
    required String outputName,
    required int width,
    required int height,
    required int accentColor,
  });

  Future<String> exportOggOpus({
    required String audioPath,
    required String outputName,
  });

  Future<String> exportPng({
    required List<int> cardPngBytes,
    required String outputName,
  });

  Future<void> shareFile({
    required String path,
    required String mimeType,
    String subject = '',
  });

  Future<void> shareText({
    required String text,
    String subject = '',
  });
}

class DelegatingQuoteExporter implements QuoteExporter {
  const DelegatingQuoteExporter({
    required this.onExportMp4,
    required this.onExportOggOpus,
    this.onExportPng,
    required this.onShareFile,
    required this.onShareText,
  });

  final Future<String> Function({
    required List<int> cardPngBytes,
    required String audioPath,
    required String outputName,
    required int width,
    required int height,
    required int accentColor,
  }) onExportMp4;
  final Future<String> Function({required String audioPath, required String outputName}) onExportOggOpus;
  final Future<String> Function({required List<int> cardPngBytes, required String outputName})? onExportPng;
  final Future<void> Function({required String path, required String mimeType, String subject}) onShareFile;
  final Future<void> Function({required String text, String subject}) onShareText;

  @override
  Future<String> exportMp4({
    required List<int> cardPngBytes,
    required String audioPath,
    required String outputName,
    required int width,
    required int height,
    required int accentColor,
  }) => onExportMp4(
    cardPngBytes: cardPngBytes,
    audioPath: audioPath,
    outputName: outputName,
    width: width,
    height: height,
    accentColor: accentColor,
  );

  @override
  Future<String> exportOggOpus({required String audioPath, required String outputName}) =>
      onExportOggOpus(audioPath: audioPath, outputName: outputName);

  @override
  Future<String> exportPng({required List<int> cardPngBytes, required String outputName}) {
    final handler = onExportPng;
    if (handler == null) {
      throw UnsupportedError('PNG export is not configured');
    }
    return handler(cardPngBytes: cardPngBytes, outputName: outputName);
  }

  @override
  Future<void> shareFile({required String path, required String mimeType, String subject = ''}) =>
      onShareFile(path: path, mimeType: mimeType, subject: subject);

  @override
  Future<void> shareText({required String text, String subject = ''}) =>
      onShareText(text: text, subject: subject);
}

class FakeQuoteExporter implements QuoteExporter {
  final mp4Calls = <({String outputName, int width, int height, String audioPath})>[];
  final oggCalls = <({String outputName, String audioPath})>[];
  final pngCalls = <({String outputName, int byteCount})>[];
  final sharedFiles = <({String path, String mimeType})>[];
  final sharedTexts = <String>[];

  @override
  Future<String> exportMp4({
    required List<int> cardPngBytes,
    required String audioPath,
    required String outputName,
    required int width,
    required int height,
    required int accentColor,
  }) async {
    mp4Calls.add((outputName: outputName, width: width, height: height, audioPath: audioPath));
    return '/fake/$outputName';
  }

  @override
  Future<String> exportOggOpus({required String audioPath, required String outputName}) async {
    oggCalls.add((outputName: outputName, audioPath: audioPath));
    return '/fake/$outputName';
  }

  @override
  Future<String> exportPng({required List<int> cardPngBytes, required String outputName}) async {
    pngCalls.add((outputName: outputName, byteCount: cardPngBytes.length));
    return '/fake/$outputName';
  }

  @override
  Future<void> shareFile({required String path, required String mimeType, String subject = ''}) async {
    sharedFiles.add((path: path, mimeType: mimeType));
  }

  @override
  Future<void> shareText({required String text, String subject = ''}) async {
    sharedTexts.add(text);
  }
}
