/// Paid tokens of one model for a month. The library does not know the tariffs (A§2).
class UsageTokens {
  const UsageTokens({
    required this.audioTokens,
    required this.inputTokens,
    this.outputTokens = 0,
    this.cachedInputTokens = 0,
  });

  final int audioTokens;
  final int inputTokens;
  final int outputTokens;
  final int cachedInputTokens;

  Map<String, Object?> toJson() => {
    'audioTokens': audioTokens,
    'inputTokens': inputTokens,
    if (outputTokens != 0) 'outputTokens': outputTokens,
    if (cachedInputTokens != 0) 'cachedInputTokens': cachedInputTokens,
  };

  factory UsageTokens.fromJson(Map<String, Object?> json) {
    final audio = json['audioTokens'];
    final input = json['inputTokens'];
    final output = json['outputTokens'] ?? 0;
    final cached = json['cachedInputTokens'] ?? 0;
    if (audio is! int ||
        input is! int ||
        output is! int ||
        cached is! int ||
        audio < 0 ||
        input < 0 ||
        output < 0 ||
        cached < 0) {
      throw const FormatException('Invalid usage counters');
    }
    return UsageTokens(
      audioTokens: audio,
      inputTokens: input,
      outputTokens: output,
      cachedInputTokens: cached,
    );
  }
}
