import 'package:flutter/services.dart';

/// Platform channel for local Android minSdk 31 MP4 / Ogg-Opus quote encoding & sharing (Spec 004, FR-7, FR-8).
class AndroidQuoteExporter {
  static const _channel = MethodChannel('audiobook_reader/quote_export');

  Future<String> exportMp4({
    required String cardPngPath,
    required String audioPath,
    required String outputName,
    required int width,
    required int height,
    required int accentColor,
  }) async {
    final path = await _channel.invokeMethod<String>('exportMp4', {
      'cardPngPath': cardPngPath,
      'audioPath': audioPath,
      'outputName': outputName,
      'width': width,
      'height': height,
      'accentColor': accentColor,
    });
    if (path == null || path.isEmpty) {
      throw PlatformException(code: 'quote_mp4_failed', message: 'Empty output path');
    }
    return path;
  }

  Future<String> exportOggOpus({
    required String audioPath,
    required String outputName,
  }) async {
    final path = await _channel.invokeMethod<String>('exportOggOpus', {
      'audioPath': audioPath,
      'outputName': outputName,
    });
    if (path == null || path.isEmpty) {
      throw PlatformException(code: 'quote_ogg_failed', message: 'Empty output path');
    }
    return path;
  }

  Future<String> exportPng({
    required List<int> cardPngBytes,
    required String outputName,
  }) async {
    final path = await _channel.invokeMethod<String>('exportPng', {
      'cardPngBytes': Uint8List.fromList(cardPngBytes),
      'outputName': outputName,
    });
    if (path == null || path.isEmpty) {
      throw PlatformException(code: 'quote_png_failed', message: 'Empty output path');
    }
    return path;
  }

  Future<void> shareFile({
    required String path,
    required String mimeType,
    String subject = '',
  }) =>
      _channel.invokeMethod<void>('shareFile', {
        'path': path,
        'mimeType': mimeType,
        'subject': subject,
      });

  Future<void> shareText({
    required String text,
    String subject = '',
  }) =>
      _channel.invokeMethod<void>('shareText', {
        'text': text,
        'subject': subject,
      });
}
