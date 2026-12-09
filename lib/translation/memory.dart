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

  /// Merges [delta] enforcing canonical first-seen-wins immutability, except when an existing entry's
  /// [firstSeenBlock] falls inside `[supersedeFromBlock, supersedeToBlock)` during an explicit chapter retranslation.
  /// Newly appended aliases and contrast terms record their own [firstSeenBlock] provenance for spoiler-safe recaps.
  TranslationMemoryDelta merge(
    TranslationMemoryDelta delta, {
    required int firstSeenBlock,
    bool allowStyleRefinement = false,
    int? supersedeFromBlock,
    int? supersedeToBlock,
  }) {
    bool canSupersede(int b) =>
        supersedeFromBlock != null && supersedeToBlock != null && b >= supersedeFromBlock && b < supersedeToBlock;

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
        final cleanedAliases = [for (final a in incoming.aliases) if (a.trim().isNotEmpty) a.trim()];
        final incomingGender = incoming.genderNote.trim();
        final entry = EntityEntry(
          source: incoming.source.trim(),
          target: incoming.target.trim(),
          aliases: cleanedAliases,
          aliasBlocks: {for (final a in cleanedAliases) a: firstSeenBlock},
          genderNote: incomingGender,
          genderBlock: incomingGender.isEmpty ? null : firstSeenBlock,
          firstSeenBlock: firstSeenBlock,
        );
        entityIndex[key] = entities.length;
        entities.add(entry);
        addedEntities.add(entry);
      } else {
        final cur = entities[idx];
        final superseded = canSupersede(cur.firstSeenBlock);
        final mergedAliases = <String>{...cur.aliases};
        final nextAliasBlocks = <String, int>{...cur.aliasBlocks};
        for (final a in incoming.aliases) {
          final t = a.trim();
          if (t.isEmpty) continue;
          if (mergedAliases.add(t)) {
            nextAliasBlocks[t] = firstSeenBlock;
          }
        }
        final incomingGender = incoming.genderNote.trim();
        final nextTarget = superseded ? incoming.target.trim() : cur.target;
        final updatedGender = cur.genderNote.isEmpty && incomingGender.isNotEmpty;
        final replacedGender = superseded && incomingGender.isNotEmpty;
        final nextGender = (updatedGender || replacedGender) ? incomingGender : cur.genderNote;
        final nextGenderBlock = (updatedGender || replacedGender) ? firstSeenBlock : cur.genderBlock;
        if (mergedAliases.length != cur.aliases.length ||
            nextGender != cur.genderNote ||
            nextTarget != cur.target) {
          final updated = EntityEntry(
            source: cur.source,
            target: nextTarget,
            aliases: mergedAliases.toList(),
            aliasBlocks: nextAliasBlocks,
            genderNote: nextGender,
            genderBlock: nextGenderBlock,
            firstSeenBlock: cur.firstSeenBlock,
          );
          entities[idx] = updated;
          if (superseded && nextTarget != cur.target) addedEntities.add(updated);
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
        final cleanedContrasts = [for (final c in incoming.contrastWith) if (c.trim().isNotEmpty) c.trim()];
        final entry = TermEntry(
          source: incoming.source.trim(),
          target: incoming.target.trim(),
          contrastWith: cleanedContrasts,
          contrastBlocks: {for (final c in cleanedContrasts) c: firstSeenBlock},
          firstSeenBlock: firstSeenBlock,
        );
        termIndex[key] = terms.length;
        terms.add(entry);
        addedTerms.add(entry);
      } else {
        final cur = terms[idx];
        final superseded = canSupersede(cur.firstSeenBlock);
        final mergedContrasts = <String>{...cur.contrastWith};
        final nextContrastBlocks = <String, int>{...cur.contrastBlocks};
        for (final c in incoming.contrastWith) {
          final t = c.trim();
          if (t.isEmpty) continue;
          if (mergedContrasts.add(t)) {
            nextContrastBlocks[t] = firstSeenBlock;
          }
        }
        final nextTarget = superseded ? incoming.target.trim() : cur.target;
        if (mergedContrasts.length != cur.contrastWith.length || nextTarget != cur.target) {
          final updated = TermEntry(
            source: cur.source,
            target: nextTarget,
            contrastWith: mergedContrasts.toList(),
            contrastBlocks: nextContrastBlocks,
            firstSeenBlock: cur.firstSeenBlock,
          );
          terms[idx] = updated;
          if (superseded && nextTarget != cur.target) addedTerms.add(updated);
        }
      }
    }

    final actionIndex = <String, int>{
      for (var i = 0; i < actionsIdioms.length; i++) _normKey(actionsIdioms[i].source): i,
    };
    for (final incoming in delta.actionsIdioms) {
      final key = _normKey(incoming.source);
      if (key.isEmpty || incoming.target.trim().isEmpty) continue;
      final idx = actionIndex[key];
      if (idx == null) {
        final entry = ActionIdiomEntry(
          source: incoming.source.trim(),
          target: incoming.target.trim(),
          note: incoming.note.trim(),
          firstSeenBlock: firstSeenBlock,
        );
        actionIndex[key] = actionsIdioms.length;
        actionsIdioms.add(entry);
        addedActions.add(entry);
      } else if (canSupersede(actionsIdioms[idx].firstSeenBlock)) {
        final cur = actionsIdioms[idx];
        final nextTarget = incoming.target.trim();
        final nextNote = incoming.note.trim().isNotEmpty ? incoming.note.trim() : cur.note;
        if (nextTarget != cur.target || nextNote != cur.note) {
          final updated = ActionIdiomEntry(
            source: cur.source,
            target: nextTarget,
            note: nextNote,
            firstSeenBlock: cur.firstSeenBlock,
          );
          actionsIdioms[idx] = updated;
          addedActions.add(updated);
        }
      }
    }

    final nextStyle = delta.styleCard?.trim();
    if (nextStyle != null &&
        nextStyle.isNotEmpty &&
        (styleCard.trim().isEmpty || allowStyleRefinement || supersedeFromBlock == 0)) {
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

  /// Removes glossary entries whose [firstSeenBlock] falls inside `[fromBlock, toBlock)`,
  /// plus individual aliases and contrast hints recorded in that block range (for atomic chapter retranslation, R9).
  void purgeBlockRange(int fromBlock, int toBlock) {
    bool inRange(int b) => b >= fromBlock && b < toBlock;
    entities.removeWhere((e) => inRange(e.firstSeenBlock));
    for (var i = 0; i < entities.length; i++) {
      final e = entities[i];
      final clearGender = e.genderNote.isNotEmpty && e.genderBlock != null && inRange(e.genderBlock!);
      if (e.aliasBlocks.isEmpty && !clearGender) continue;
      final keptAliases = <String>[];
      final keptBlocks = <String, int>{};
      var changed = clearGender;
      for (final a in e.aliases) {
        final b = e.aliasBlocks[a];
        if (b != null && inRange(b)) {
          changed = true;
          continue;
        }
        keptAliases.add(a);
        if (b != null) keptBlocks[a] = b;
      }
      if (changed) {
        entities[i] = EntityEntry(
          source: e.source,
          target: e.target,
          aliases: keptAliases,
          aliasBlocks: keptBlocks,
          genderNote: clearGender ? '' : e.genderNote,
          genderBlock: clearGender ? null : e.genderBlock,
          firstSeenBlock: e.firstSeenBlock,
        );
      }
    }
    terms.removeWhere((t) => inRange(t.firstSeenBlock));
    for (var i = 0; i < terms.length; i++) {
      final t = terms[i];
      if (t.contrastBlocks.isEmpty) continue;
      final keptContrasts = <String>[];
      final keptBlocks = <String, int>{};
      var changed = false;
      for (final c in t.contrastWith) {
        final b = t.contrastBlocks[c];
        if (b != null && inRange(b)) {
          changed = true;
          continue;
        }
        keptContrasts.add(c);
        if (b != null) keptBlocks[c] = b;
      }
      if (changed) {
        terms[i] = TermEntry(
          source: t.source,
          target: t.target,
          contrastWith: keptContrasts,
          contrastBlocks: keptBlocks,
          firstSeenBlock: t.firstSeenBlock,
        );
      }
    }
    actionsIdioms.removeWhere((a) => inRange(a.firstSeenBlock));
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
