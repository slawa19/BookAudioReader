// Append-only TranslationMemory with first-seen-wins canon and prompt subsetting (Spec 004, FR-3). Pure Dart.

import 'engine.dart';

String _normKey(String source) => source.trim().toLowerCase();

class TranslationMemory {
  TranslationMemory({
    List<EntityEntry>? entities,
    List<TermEntry>? terms,
    List<ActionIdiomEntry>? actionsIdioms,
    this.styleCard = '',
  }) : entities = entities ?? [],
       terms = terms ?? [],
       actionsIdioms = actionsIdioms ?? [];

  final List<EntityEntry> entities;
  final List<TermEntry> terms;
  final List<ActionIdiomEntry> actionsIdioms;
  String styleCard;

  bool get isEmpty => entities.isEmpty && terms.isEmpty && actionsIdioms.isEmpty && styleCard.trim().isEmpty;

  TranslationMemory copy() => TranslationMemory(
    entities: List.of(entities),
    terms: List.of(terms),
    actionsIdioms: List.of(actionsIdioms),
    styleCard: styleCard,
  );

  /// Merges [delta] enforcing canonical first-seen-wins immutability.
  /// Existing canonical source -> target mappings are never overwritten; only new aliases/contrasts or genuinely
  /// unseen entries are appended with [firstSeenBlock].
  TranslationMemoryDelta merge(
    TranslationMemoryDelta delta, {
    required int firstSeenBlock,
    bool allowStyleRefinement = false,
  }) {
    final addedEntities = <EntityEntry>[];
    final addedTerms = <TermEntry>[];
    final addedActions = <ActionIdiomEntry>[];
    String? updatedStyle;

    final entityIndex = <String, int>{
      for (var i = 0; i < entities.length; i++) _normKey(entities[i].source): i,
    };
    for (final incoming in delta.entities) {
      final key = _normKey(incoming.source);
      if (key.isEmpty || incoming.target.trim().isEmpty) continue;
      final idx = entityIndex[key];
      if (idx == null) {
        final entry = EntityEntry(
          source: incoming.source.trim(),
          target: incoming.target.trim(),
          aliases: [for (final a in incoming.aliases) if (a.trim().isNotEmpty) a.trim()],
          genderNote: incoming.genderNote.trim(),
          firstSeenBlock: firstSeenBlock,
        );
        entityIndex[key] = entities.length;
        entities.add(entry);
        addedEntities.add(entry);
      } else {
        final cur = entities[idx];
        final mergedAliases = <String>{...cur.aliases};
        for (final a in incoming.aliases) {
          final t = a.trim();
          if (t.isNotEmpty) mergedAliases.add(t);
        }
        final nextGender = cur.genderNote.isEmpty ? incoming.genderNote.trim() : cur.genderNote;
        if (mergedAliases.length != cur.aliases.length || nextGender != cur.genderNote) {
          entities[idx] = EntityEntry(
            source: cur.source,
            target: cur.target,
            aliases: mergedAliases.toList(),
            genderNote: nextGender,
            firstSeenBlock: cur.firstSeenBlock,
          );
        }
      }
    }

    final termIndex = <String, int>{
      for (var i = 0; i < terms.length; i++) _normKey(terms[i].source): i,
    };
    for (final incoming in delta.terms) {
      final key = _normKey(incoming.source);
      if (key.isEmpty || incoming.target.trim().isEmpty) continue;
      final idx = termIndex[key];
      if (idx == null) {
        final entry = TermEntry(
          source: incoming.source.trim(),
          target: incoming.target.trim(),
          contrastWith: [for (final c in incoming.contrastWith) if (c.trim().isNotEmpty) c.trim()],
          firstSeenBlock: firstSeenBlock,
        );
        termIndex[key] = terms.length;
        terms.add(entry);
        addedTerms.add(entry);
      } else {
        final cur = terms[idx];
        final mergedContrasts = <String>{...cur.contrastWith};
        for (final c in incoming.contrastWith) {
          final t = c.trim();
          if (t.isNotEmpty) mergedContrasts.add(t);
        }
        if (mergedContrasts.length != cur.contrastWith.length) {
          terms[idx] = TermEntry(
            source: cur.source,
            target: cur.target,
            contrastWith: mergedContrasts.toList(),
            firstSeenBlock: cur.firstSeenBlock,
          );
        }
      }
    }

    final actionIndex = <String, int>{
      for (var i = 0; i < actionsIdioms.length; i++) _normKey(actionsIdioms[i].source): i,
    };
    for (final incoming in delta.actionsIdioms) {
      final key = _normKey(incoming.source);
      if (key.isEmpty || incoming.target.trim().isEmpty) continue;
      if (!actionIndex.containsKey(key)) {
        final entry = ActionIdiomEntry(
          source: incoming.source.trim(),
          target: incoming.target.trim(),
          note: incoming.note.trim(),
          firstSeenBlock: firstSeenBlock,
        );
        actionIndex[key] = actionsIdioms.length;
        actionsIdioms.add(entry);
        addedActions.add(entry);
      }
    }

    final nextStyle = delta.styleCard?.trim();
    if (nextStyle != null && nextStyle.isNotEmpty && (styleCard.trim().isEmpty || allowStyleRefinement)) {
      styleCard = nextStyle;
      updatedStyle = nextStyle;
    }

    return TranslationMemoryDelta(
      entities: addedEntities,
      terms: addedTerms,
      actionsIdioms: addedActions,
      styleCard: updatedStyle,
    );
  }

  /// Selects a deterministic prompt subset up to [maxEntries], prioritizing active chapter text matches,
  /// `contrastWith` pairs, entities, and multi-word idioms/actions (FR-3).
  TranslationMemoryDelta selectPromptSubset({
    String chapterText = '',
    int maxEntries = 120,
  }) {
    final lowerChapter = chapterText.toLowerCase();
    bool appearsInChapter(String s, [List<String> aliases = const []]) {
      if (lowerChapter.isEmpty) return false;
      if (lowerChapter.contains(s.toLowerCase())) return true;
      return aliases.any((a) => lowerChapter.contains(a.toLowerCase()));
    }

    final scored = <({int priority, int firstSeen, Object entry})>[];
    for (final e in entities) {
      final p = (appearsInChapter(e.source, e.aliases) ? 100 : 0) + 40;
      scored.add((priority: p, firstSeen: e.firstSeenBlock, entry: e));
    }
    for (final t in terms) {
      final p = (appearsInChapter(t.source) ? 100 : 0) + (t.contrastWith.isNotEmpty ? 50 : 20);
      scored.add((priority: p, firstSeen: t.firstSeenBlock, entry: t));
    }
    for (final a in actionsIdioms) {
      final multiWord = a.source.trim().contains(RegExp(r'\s+'));
      final p = (appearsInChapter(a.source) ? 100 : 0) + (multiWord ? 35 : 15);
      scored.add((priority: p, firstSeen: a.firstSeenBlock, entry: a));
    }

    scored.sort((a, b) {
      final cmp = b.priority.compareTo(a.priority);
      if (cmp != 0) return cmp;
      return a.firstSeen.compareTo(b.firstSeen);
    });

    final keptEntities = <EntityEntry>[];
    final keptTerms = <TermEntry>[];
    final keptActions = <ActionIdiomEntry>[];
    for (final item in scored.take(maxEntries)) {
      switch (item.entry) {
        case final EntityEntry e:
          keptEntities.add(e);
        case final TermEntry t:
          keptTerms.add(t);
        case final ActionIdiomEntry a:
          keptActions.add(a);
      }
    }
    return TranslationMemoryDelta(
      entities: keptEntities,
      terms: keptTerms,
      actionsIdioms: keptActions,
      styleCard: styleCard.isEmpty ? null : styleCard,
    );
  }

  /// Known target renderings used to exempt glossary phrases from context-leakage false positives (FR-4).
  Set<String> get knownTargetPhrases => {
    for (final e in entities) e.target.toLowerCase(),
    for (final t in terms) t.target.toLowerCase(),
    for (final a in actionsIdioms) a.target.toLowerCase(),
  }..remove('');

  Map<String, Object?> toJson() => {
    'entities': [for (final e in entities) e.toJson()],
    'terms': [for (final t in terms) t.toJson()],
    'actionsIdioms': [for (final a in actionsIdioms) a.toJson()],
    'styleCard': styleCard,
  };

  factory TranslationMemory.fromJson(Map<String, Object?> json) => TranslationMemory(
    entities: [for (final e in (json['entities'] as List<Object?>? ?? const [])) EntityEntry.fromJson(e! as Map<String, Object?>)],
    terms: [for (final t in (json['terms'] as List<Object?>? ?? const [])) TermEntry.fromJson(t! as Map<String, Object?>)],
    actionsIdioms: [
      for (final a in (json['actionsIdioms'] as List<Object?>? ?? const [])) ActionIdiomEntry.fromJson(a! as Map<String, Object?>),
    ],
    styleCard: json['styleCard'] as String? ?? '',
  );
}

String formatGlossarySection(TranslationMemoryDelta delta) {
  final out = StringBuffer();
  if (delta.styleCard != null && delta.styleCard!.trim().isNotEmpty) {
    out.writeln('Style card: ${delta.styleCard}');
  }
  if (delta.entities.isNotEmpty) {
    out.writeln('Entities:');
    for (final e in delta.entities) {
      final extra = [
        if (e.aliases.isNotEmpty) 'aliases: ${e.aliases.join(', ')}',
        if (e.genderNote.isNotEmpty) e.genderNote,
      ].join('; ');
      out.writeln('- ${e.source} => ${e.target}${extra.isEmpty ? '' : ' ($extra)'}');
    }
  }
  if (delta.terms.isNotEmpty) {
    out.writeln('Terms:');
    for (final t in delta.terms) {
      final contrast = t.contrastWith.isEmpty ? '' : ' [MUST DIFFER FROM: ${t.contrastWith.join(', ')}]';
      out.writeln('- ${t.source} => ${t.target}$contrast');
    }
  }
  if (delta.actionsIdioms.isNotEmpty) {
    out.writeln('Actions & Idioms:');
    for (final a in delta.actionsIdioms) {
      final note = a.note.isEmpty ? '' : ' (${a.note})';
      out.writeln('- ${a.source} => ${a.target}$note');
    }
  }
  return out.toString().trim();
}
