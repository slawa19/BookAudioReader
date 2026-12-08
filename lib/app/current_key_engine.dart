import 'package:http/http.dart' as http;

import '../library/settings.dart';
import '../translation/engine.dart';
import '../translation/gemini_engine.dart';
import '../translation/recap.dart';
import '../tts/engine.dart';
import '../tts/gemini.dart';
import '../tts/voices.dart';

/// The key is captured per request. A request already in flight finishes with the old
/// key; a new one re-reads the settings. The tts client stays pure Dart.
class CurrentKeyEngine implements TtsEngine {
  CurrentKeyEngine(this.settings, this.transport);
  final AppSettings settings;
  final http.Client transport;
  @override
  Future<TtsResult> synthesize(String text, VoiceProfile profile, {Duration? timeout}) =>
      GeminiTtsEngine(apiKey: settings.apiKey ?? '', transport: transport).synthesize(text, profile, timeout: timeout);
}

class CurrentKeyTranslationEngine implements TranslationEngine {
  CurrentKeyTranslationEngine(this.settings, this.transport);
  final AppSettings settings;
  final http.Client transport;

  @override
  Future<TranslationResponse> translateWindow(TranslationWindowRequest request, {Duration? timeout}) =>
      GeminiTranslationEngine(apiKey: settings.apiKey ?? '', transport: transport)
          .translateWindow(request, timeout: timeout);
}

class CurrentKeyRecapEngine implements RecapEngine {
  CurrentKeyRecapEngine(this.settings, this.transport);
  final AppSettings settings;
  final http.Client transport;

  @override
  Future<RecapResponse> summarize(RecapRequest request, {Duration? timeout}) =>
      GeminiRecapEngine(apiKey: settings.apiKey ?? '', transport: transport)
          .summarize(request, timeout: timeout);
}
