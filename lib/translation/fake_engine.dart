// Programmable fake TranslationEngine for tests and prototype (Spec 004, SC-1). Pure Dart.

import 'dart:async';
import 'dart:collection';

import 'engine.dart';

class FakeTranslationCall {
  FakeTranslationCall(this.request, {this.timeout});

  final TranslationWindowRequest request;
  final Duration? timeout;
  final _release = Completer<void>();

  bool get released => _release.isCompleted;

  void release() {
    if (!released) _release.complete();
  }
}

typedef FakeTranslatorCallback = TranslationResponse Function(TranslationWindowRequest request);

class FakeTranslationEngine implements TranslationEngine {
  FakeTranslationEngine({
    this.manual = false,
    this.delay = Duration.zero,
    this.onTranslate,
  });

  final bool manual;
  final Duration delay;
  final FakeTranslatorCallback? onTranslate;
  final calls = <FakeTranslationCall>[];
  final _queue = Queue<Object>();

  void enqueueResponse(TranslationResponse response) => _queue.add(response);

  void enqueueError(TranslationError error) => _queue.add(error);

  void enqueueCallback(FakeTranslatorCallback callback) => _queue.add(callback);

  @override
  Future<TranslationResponse> translateWindow(
    TranslationWindowRequest request, {
    Duration? timeout,
  }) async {
    final call = FakeTranslationCall(request, timeout: timeout);
    calls.add(call);
    final queued = _queue.isEmpty ? null : _queue.removeFirst();
    if (manual) await call._release.future;
    if (delay > Duration.zero) await Future<void>.delayed(delay);

    if (queued is TranslationError) throw queued;
    if (queued is FakeTranslatorCallback) return queued(request);
    if (queued is TranslationResponse) return queued;
    if (onTranslate != null) return onTranslate!(request);

    return TranslationResponse(
      blocks: {
        for (final b in request.blocks) b.id: '[${request.targetLang}] ${b.text}',
      },
      usage: TranslationUsage(
        inputTokens: request.userPrompt.length ~/ 4 + 50,
        outputTokens: request.blocks.fold(0, (s, b) => s + b.text.length ~/ 4 + 10),
      ),
    );
  }
}
