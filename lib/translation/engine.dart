// TranslationEngine port and data types (Spec 004, D1, FR-1–FR-4). Pure Dart, no Flutter.

const currentTranslatorVersion = 1;
const currentSpeechCleanupVersion = 1;
const defaultTranslationModel = 'gemini-3.1-flash-lite-preview';

class EntityEntry {
  const EntityEntry({
    required this.source,
    required this.target,
    this.aliases = const [],
    this.aliasBlocks = const {},
    this.genderNote = '',
    this.genderBlock,
    required this.firstSeenBlock,
  });

  final String source;
  final String target;
  final List<String> aliases;
  final Map<String, int> aliasBlocks;
  final String genderNote;
  final int? genderBlock;
  final int firstSeenBlock;

  Map<String, Object?> toJson() => {
    'source': source,
    'target': target,
    'aliases': aliases,
    if (aliasBlocks.isNotEmpty) 'aliasBlocks': aliasBlocks,
    'genderNote': genderNote,
    if (genderBlock != null) 'genderBlock': genderBlock,
    'firstSeenBlock': firstSeenBlock,
  };

  factory EntityEntry.fromJson(Map<String, Object?> json) {
    final rawAliasBlocks = json['aliasBlocks'] as Map<Object?, Object?>?;
    return EntityEntry(
      source: json['source']! as String,
      target: json['target']! as String,
      aliases: [for (final a in (json['aliases'] as List<Object?>? ?? const [])) a! as String],
      aliasBlocks: rawAliasBlocks == null
          ? const {}
          : {for (final e in rawAliasBlocks.entries) '${e.key}': (e.value! as num).toInt()},
      genderNote: json['genderNote'] as String? ?? '',
      genderBlock: (json['genderBlock'] as num?)?.toInt(),
      firstSeenBlock: json['firstSeenBlock'] as int? ?? 0,
    );
  }
}

class TermEntry {
  const TermEntry({
    required this.source,
    required this.target,
    this.contrastWith = const [],
    this.contrastBlocks = const {},
    required this.firstSeenBlock,
  });

  final String source;
  final String target;
  final List<String> contrastWith;
  final Map<String, int> contrastBlocks;
  final int firstSeenBlock;

  Map<String, Object?> toJson() => {
    'source': source,
    'target': target,
    'contrastWith': contrastWith,
    if (contrastBlocks.isNotEmpty) 'contrastBlocks': contrastBlocks,
    'firstSeenBlock': firstSeenBlock,
  };

  factory TermEntry.fromJson(Map<String, Object?> json) {
    final rawContrastBlocks = json['contrastBlocks'] as Map<Object?, Object?>?;
    return TermEntry(
      source: json['source']! as String,
      target: json['target']! as String,
      contrastWith: [for (final c in (json['contrastWith'] as List<Object?>? ?? const [])) c! as String],
      contrastBlocks: rawContrastBlocks == null
          ? const {}
          : {for (final e in rawContrastBlocks.entries) '${e.key}': (e.value! as num).toInt()},
      firstSeenBlock: json['firstSeenBlock'] as int? ?? 0,
    );
  }
}

class ActionIdiomEntry {
  const ActionIdiomEntry({
    required this.source,
    required this.target,
    this.note = '',
    required this.firstSeenBlock,
  });

  final String source;
  final String target;
  final String note;
  final int firstSeenBlock;

  Map<String, Object?> toJson() => {
    'source': source,
    'target': target,
    'note': note,
    'firstSeenBlock': firstSeenBlock,
  };

  factory ActionIdiomEntry.fromJson(Map<String, Object?> json) => ActionIdiomEntry(
    source: json['source']! as String,
    target: json['target']! as String,
    note: json['note'] as String? ?? '',
    firstSeenBlock: json['firstSeenBlock'] as int? ?? 0,
  );
}

class TranslationMemoryDelta {
  const TranslationMemoryDelta({
    this.entities = const [],
    this.terms = const [],
    this.actionsIdioms = const [],
    this.styleCard,
  });

  final List<EntityEntry> entities;
  final List<TermEntry> terms;
  final List<ActionIdiomEntry> actionsIdioms;
  final String? styleCard;

  bool get isEmpty =>
      entities.isEmpty && terms.isEmpty && actionsIdioms.isEmpty && (styleCard == null || styleCard!.trim().isEmpty);
}

class TranslationBlockInput {
  const TranslationBlockInput({required this.id, required this.text});

  final int id;
  final String text;

  Map<String, Object?> toJson() => {'id': id, 'text': text};
}

class TranslationWindowRequest {
  const TranslationWindowRequest({
    required this.sourceLang,
    required this.targetLang,
    required this.systemInstruction,
    required this.userPrompt,
    required this.blocks,
    this.model = defaultTranslationModel,
  });

  final String sourceLang;
  final String targetLang;
  final String systemInstruction;
  final String userPrompt;
  final List<TranslationBlockInput> blocks;
  final String model;
}

class TranslationUsage {
  const TranslationUsage({
    required this.inputTokens,
    required this.outputTokens,
    this.cachedInputTokens = 0,
  });

  final int inputTokens;
  final int outputTokens;
  final int cachedInputTokens;

  TranslationUsage operator +(TranslationUsage other) => TranslationUsage(
    inputTokens: inputTokens + other.inputTokens,
    outputTokens: outputTokens + other.outputTokens,
    cachedInputTokens: cachedInputTokens + other.cachedInputTokens,
  );

  /// Conservative Flash-Lite estimate in USD for separate translation spend accounting.
  double estimatedDollars({
    double inputPerMillion = 0.075,
    double cachedPerMillion = 0.01875,
    double outputPerMillion = 0.30,
  }) {
    final uncachedInput = (inputTokens - cachedInputTokens).clamp(0, inputTokens);
    return (uncachedInput * inputPerMillion +
            cachedInputTokens * cachedPerMillion +
            outputTokens * outputPerMillion) /
        1000000;
  }
}

class TranslationResponse {
  const TranslationResponse({
    required this.blocks,
    this.memoryDelta = const TranslationMemoryDelta(),
    this.usage = const TranslationUsage(inputTokens: 0, outputTokens: 0),
  });

  final Map<int, String> blocks;
  final TranslationMemoryDelta memoryDelta;
  final TranslationUsage usage;
}

enum TranslationErrorReason {
  safety,
  recitation,
  invalidKey,
  paymentRequired,
  modelNotFound,
  invalidResponse,
  invalidRequest,
  temporaryHttp,
  timeout,
  network,
  validationExhausted,
  cancelled,
  other,
}

class TranslationError implements Exception {
  const TranslationError(
    this.message, {
    this.reason = TranslationErrorReason.other,
    this.usage,
    this.statusCode,
  });

  final String message;
  final TranslationErrorReason reason;
  final TranslationUsage? usage;
  final int? statusCode;

  @override
  String toString() => message;
}

class TemporaryTranslationError extends TranslationError {
  const TemporaryTranslationError(
    super.message, {
    super.reason = TranslationErrorReason.temporaryHttp,
    super.usage,
    super.statusCode,
  });
}

abstract interface class TranslationEngine {
  Future<TranslationResponse> translateWindow(
    TranslationWindowRequest request, {
    Duration? timeout,
  });
}
