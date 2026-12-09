// Direct Gemini Flash-Lite translation client (Spec 004, D1, FR-2, FR-4). Pure Dart, no Flutter.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'engine.dart';

const translationRequestTimeout = Duration(seconds: 60);

class GeminiTranslationEngine implements TranslationEngine {
  GeminiTranslationEngine({
    required String apiKey,
    required http.Client transport,
    this.timeout = translationRequestTimeout,
  }) : // Named parameters are public while the fields stay private.
       // ignore: prefer_initializing_formals
       _apiKey = apiKey,
       // ignore: prefer_initializing_formals
       _transport = transport;

  final String _apiKey;
  final http.Client _transport;
  final Duration timeout;

  String _clean(String message) {
    if (_apiKey.isEmpty) return message;
    return message
        .replaceAll(_apiKey, '[REDACTED]')
        .replaceAll(Uri.encodeComponent(_apiKey), '[REDACTED]');
  }

  @override
  Future<TranslationResponse> translateWindow(
    TranslationWindowRequest request, {
    Duration? timeout,
  }) async {
    if (_apiKey.isEmpty) {
      throw const TranslationError('Missing API key', reason: TranslationErrorReason.invalidKey);
    }
    if (!RegExp(r'^[\x20-\x7e]+$').hasMatch(_apiKey)) {
      throw const TranslationError('Invalid characters in key', reason: TranslationErrorReason.invalidKey);
    }
    if (request.blocks.isEmpty) {
      throw const TranslationError('Empty translation window', reason: TranslationErrorReason.invalidRequest);
    }
    if (timeout != null && timeout <= Duration.zero) {
      throw const TemporaryTranslationError('Retry budget exhausted', reason: TranslationErrorReason.timeout);
    }
    final effectiveTimeout = timeout != null && timeout < this.timeout ? timeout : this.timeout;
    final uri = Uri.https(
      'generativelanguage.googleapis.com',
      '/v1beta/models/${request.model}:generateContent',
    );
    final body = jsonEncode({
      'system_instruction': {
        'parts': [
          {'text': request.systemInstruction},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': request.userPrompt},
          ],
        },
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
        'responseSchema': _responseSchema,
      },
    });

    final http.Response response;
    try {
      response = await _transport
          .post(
            uri,
            headers: {'x-goog-api-key': _apiKey, 'content-type': 'application/json'},
            body: body,
          )
          .timeout(effectiveTimeout);
    } on TimeoutException catch (e) {
      throw TemporaryTranslationError('Translation request timed out (${e.runtimeType})', reason: TranslationErrorReason.timeout);
    } on Exception catch (e) {
      throw TemporaryTranslationError('Translation network error (${e.runtimeType})', reason: TranslationErrorReason.network);
    }

    final decodedText = utf8.decode(response.bodyBytes, allowMalformed: true);
    Map<String, Object?>? json;
    try {
      final parsed = jsonDecode(decodedText);
      if (parsed is Map<String, Object?>) json = parsed;
    } on FormatException {
      /* Non-JSON HTTP error body. */
    }
    final usage = _parseUsage(json?['usageMetadata']);

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = json?['error'];
      final message = _clean(error is Map && error['message'] is String ? error['message']! as String : decodedText);
      final status = response.statusCode;
      if (status == 408 || status == 429 || (status >= 500 && status <= 599)) {
        throw TemporaryTranslationError(message, statusCode: status, usage: usage);
      }
      final keyDenied =
          status == 401 ||
          (status == 400 || status == 403) &&
              error is Map &&
              RegExp(r'API_KEY_|api[ _-]?key|invalid key', caseSensitive: false)
                  .hasMatch('${error['message']} ${error['status']}');
      final reason = status == 402
          ? TranslationErrorReason.paymentRequired
          : status == 404
          ? TranslationErrorReason.modelNotFound
          : keyDenied
          ? TranslationErrorReason.invalidKey
          : TranslationErrorReason.other;
      throw TranslationError(message, reason: reason, statusCode: status, usage: usage);
    }

    try {
      if (json == null) {
        throw const FormatException('Translation response is not a JSON object');
      }
      final promptFeedback = json['promptFeedback'];
      if (promptFeedback is Map<Object?, Object?>) {
        final blockReason = promptFeedback['blockReason'] as String?;
        if (blockReason != null && blockReason.isNotEmpty && blockReason != 'BLOCK_REASON_UNSPECIFIED') {
          throw TranslationError('Blocked by safety filter ($blockReason)', reason: TranslationErrorReason.safety, usage: usage);
        }
      }
      final candidates = json['candidates'] as List<Object?>? ?? const [];
      if (candidates.isEmpty) {
        throw const FormatException('No translation candidates returned');
      }
      final first = candidates.first! as Map<String, Object?>;
      final finishReason = first['finishReason'] as String?;
      if (finishReason == 'SAFETY' ||
          finishReason == 'PROHIBITED_CONTENT' ||
          finishReason == 'BLOCKLIST' ||
          finishReason == 'SPII') {
        throw TranslationError('Blocked by safety filter', reason: TranslationErrorReason.safety, usage: usage);
      }
      if (finishReason == 'RECITATION') {
        throw TranslationError('Blocked by recitation filter', reason: TranslationErrorReason.recitation, usage: usage);
      }
      if (finishReason == 'MAX_TOKENS') {
        throw TranslationError('Translation truncated at token limit', reason: TranslationErrorReason.invalidResponse, usage: usage);
      }
      final content = first['content']! as Map<String, Object?>;
      final parts = content['parts']! as List<Object?>;
      final text = (parts.first! as Map<String, Object?>)['text']! as String;
      final payload = jsonDecode(text) as Map<String, Object?>;

      final blocks = <int, String>{};
      for (final item in payload['blocks']! as List<Object?>) {
        final m = item! as Map<String, Object?>;
        final id = m['id']! as int;
        if (blocks.containsKey(id)) {
          throw FormatException('Duplicate block id $id in translation response');
        }
        blocks[id] = m['text']! as String;
      }
      final memoryRaw = payload['memoryDelta'] as Map<String, Object?>? ?? const {};
      final delta = TranslationMemoryDelta(
        entities: [
          for (final e in (memoryRaw['entities'] as List<Object?>? ?? const []))
            EntityEntry.fromJson(e! as Map<String, Object?>),
        ],
        terms: [
          for (final t in (memoryRaw['terms'] as List<Object?>? ?? const []))
            TermEntry.fromJson(t! as Map<String, Object?>),
        ],
        actionsIdioms: [
          for (final a in (memoryRaw['actionsIdioms'] as List<Object?>? ?? const []))
            ActionIdiomEntry.fromJson(a! as Map<String, Object?>),
        ],
        styleCard: memoryRaw['styleCard'] as String?,
      );
      return TranslationResponse(blocks: blocks, memoryDelta: delta, usage: usage);
    } on TranslationError {
      rethrow;
    } on FormatException catch (e) {
      throw TranslationError(_clean(e.message), reason: TranslationErrorReason.invalidResponse, usage: usage);
    } on TypeError {
      throw TranslationError('Unexpected translation response structure', reason: TranslationErrorReason.invalidResponse, usage: usage);
    }
  }
}

TranslationUsage _parseUsage(Object? raw) {
  if (raw is! Map<Object?, Object?>) {
    return const TranslationUsage(inputTokens: 0, outputTokens: 0);
  }
  return TranslationUsage(
    inputTokens: (raw['promptTokenCount'] as num?)?.toInt() ?? 0,
    outputTokens: (raw['candidatesTokenCount'] as num?)?.toInt() ?? 0,
    cachedInputTokens: (raw['cachedContentTokenCount'] as num?)?.toInt() ?? 0,
  );
}

const _responseSchema = <String, Object?>{
  'type': 'OBJECT',
  'required': ['blocks', 'memoryDelta'],
  'properties': {
    'blocks': {
      'type': 'ARRAY',
      'items': {
        'type': 'OBJECT',
        'required': ['id', 'text'],
        'properties': {
          'id': {'type': 'INTEGER'},
          'text': {'type': 'STRING'},
        },
      },
    },
    'memoryDelta': {
      'type': 'OBJECT',
      'properties': {
        'styleCard': {'type': 'STRING'},
        'entities': {
          'type': 'ARRAY',
          'items': {
            'type': 'OBJECT',
            'required': ['source', 'target'],
            'properties': {
              'source': {'type': 'STRING'},
              'target': {'type': 'STRING'},
              'aliases': {
                'type': 'ARRAY',
                'items': {'type': 'STRING'},
              },
              'genderNote': {'type': 'STRING'},
            },
          },
        },
        'terms': {
          'type': 'ARRAY',
          'items': {
            'type': 'OBJECT',
            'required': ['source', 'target'],
            'properties': {
              'source': {'type': 'STRING'},
              'target': {'type': 'STRING'},
              'contrastWith': {
                'type': 'ARRAY',
                'items': {'type': 'STRING'},
              },
            },
          },
        },
        'actionsIdioms': {
          'type': 'ARRAY',
          'items': {
            'type': 'OBJECT',
            'required': ['source', 'target'],
            'properties': {
              'source': {'type': 'STRING'},
              'target': {'type': 'STRING'},
              'note': {'type': 'STRING'},
            },
          },
        },
      },
    },
  },
};
