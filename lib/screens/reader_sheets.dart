import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../book/bidi.dart';
import '../book/model.dart';
import '../library/library.dart';
import '../library/settings.dart';
import '../playback/narration.dart';
import '../reader/page_style.dart';
import '../reader/pagination.dart';
import '../translation/coordinator.dart';
import '../translation/engine.dart';
import '../translation/recap.dart';
import '../translation/store.dart';
import '../translation/windows.dart';
import 'common.dart';
import 'l10n/app_localizations.dart';
import 'screen_extensions.dart';

/// The theme preview in the "Text appearance" sheet: background and text color. The palettes live in `app`, so they are
/// passed here.
typedef ThemePreview = ({Color bg, Color ink, Color line});

/// "Text appearance" (FR-R6): size and theme apply at once; the page behind the sheet is visible with almost no
/// dimming.
Future<void> showTextAppearanceSheet(BuildContext context, AppSettings settings, Map<ThemeChoice, ThemePreview> previews) {
  return showScrollableSheet<void>(
    context,
    barrierColor: Colors.black.withValues(alpha: 0.06),
    (context) => ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final l10n = context.l10n;
        final tiles = [
          (ThemeChoice.system, l10n.asSystem),
          (ThemeChoice.light, l10n.themeLight),
          (ThemeChoice.sepia, l10n.themeSepia),
          (ThemeChoice.dark, l10n.themeDark),
        ];
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            key: const Key('appearance-sheet'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              sheetTitle(context, l10n.textAppearance),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                child: Text(l10n.size, style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(children: [
                  IconButton(
                    key: const Key('font-smaller'),
                    tooltip: l10n.smaller,
                    onPressed: settings.fontStep > 0 ? () => settings.fontStep = settings.fontStep - 1 : null,
                    icon: Text('A', style: TextStyle(fontFamily: bookFontFamily, fontSize: 15, color: scheme.onSurface)),
                  ),
                  Expanded(
                    child: Slider(
                      key: const Key('font-slider'),
                      value: settings.fontStep.toDouble(),
                      min: 0,
                      max: (fontSteps.length - 1).toDouble(),
                      divisions: fontSteps.length - 1,
                      // The 2024 Material 3 look; the flag is marked deprecated, but there is no other way to turn it
                      // on.
                      // ignore: deprecated_member_use
                      year2023: false,
                      onChanged: (v) => settings.fontStep = v.round(),
                    ),
                  ),
                  IconButton(
                    key: const Key('font-larger'),
                    tooltip: l10n.larger,
                    onPressed:
                        settings.fontStep < fontSteps.length - 1 ? () => settings.fontStep = settings.fontStep + 1 : null,
                    icon: Text('A', style: TextStyle(fontFamily: bookFontFamily, fontSize: 26, color: scheme.onSurface)),
                  ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 10),
                child: Text(l10n.theme, style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: LayoutBuilder(builder: (context, c) {
                  // Four tiles in a row if the longest label word fits in a tile; otherwise — two per row
                  // (narrow screen, large font, long words): a word is not broken in the middle.
                  final labelStyle = theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700);
                  final scaler = MediaQuery.textScalerOf(context);
                  var longest = 0.0;
                  for (final (_, label) in tiles) {
                    for (final word in label.split(' ')) {
                      final tp = TextPainter(
                          text: TextSpan(text: word, style: labelStyle), textDirection: TextDirection.ltr, textScaler: scaler)
                        ..layout();
                      if (tp.width > longest) longest = tp.width;
                      tp.dispose();
                    }
                  }
                  final perRow = longest + 8 + 2 <= c.maxWidth / 4 ? 4 : 2;
                  final w = c.maxWidth / perRow;
                  return Wrap(
                    children: [
                      for (final (choice, label) in tiles)
                        SizedBox(
                          width: w,
                          child: _ThemeTile(
                            key: Key('theme-${choice.name}'),
                            label: label,
                            selected: settings.theme == choice,
                            preview: previews[choice]!,
                            split: choice == ThemeChoice.system ? previews[ThemeChoice.dark] : null,
                            onTap: () => settings.theme = choice,
                          ),
                        ),
                    ],
                  );
                }),
              ),
            ],
          ),
        );
      },
    ),
  );
}

class _ThemeTile extends StatelessWidget {
  const _ThemeTile({
    super.key,
    required this.label,
    required this.selected,
    required this.preview,
    required this.onTap,
    this.split,
  });

  final String label;
  final bool selected;
  final ThemePreview preview;
  final ThemePreview? split;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radius = BorderRadius.circular(18);
    Widget aa(ThemePreview p) => Center(
          child: Text('Aa', style: TextStyle(fontFamily: bookFontFamily, fontSize: 20, color: p.ink)),
        );
    return Semantics(
      selected: selected,
      button: true,
      label: label,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Column(children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              height: 64,
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: selected ? scheme.primary : preview.line, width: selected ? 3 : 1),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(selected ? 15 : 17),
                child: split == null
                    ? ColoredBox(color: preview.bg, child: aa(preview))
                    : Row(children: [
                        Expanded(child: ColoredBox(color: preview.bg, child: const SizedBox.expand())),
                        Expanded(child: ColoredBox(color: split!.bg, child: const SizedBox.expand())),
                      ]),
              ),
            ),
            const SizedBox(height: 6),
            if (selected) Icon(Icons.check_rounded, size: 16, color: scheme.primary),
            Text(
              label,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelMedium?.copyWith(
                color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
                fontWeight: selected ? FontWeight.w700 : null,
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Speed (FR-P5): six values, changed by the player without new synthesis.
Future<void> showSpeedSheet(BuildContext context, AppSettings settings, NarrationController narration) {
  return showScrollableSheet<void>(
    context,
    (context) => ListenableBuilder(
      listenable: narration,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(0, 0, 0, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          sheetTitle(context, context.l10n.speed),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: LayoutBuilder(builder: (context, c) {
              final w = (c.maxWidth - 16) / 3;
              return Wrap(spacing: 8, runSpacing: 8, children: [
                for (final sp in speeds)
                  SizedBox(
                    width: w,
                    child: _Choice(
                      key: Key('speed-$sp'),
                      label: context.l10n.speedValue(sp),
                      selected: narration.speed == sp,
                      onTap: () {
                        narration.setSpeed(sp);
                        settings.speed = sp;
                        Navigator.pop(context);
                      },
                    ),
                  ),
              ]);
            }),
          ),
        ]),
      ),
    ),
  );
}

class _Choice extends StatelessWidget {
  const _Choice({super.key, required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? scheme.primary : scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(selected ? 16 : 28)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 56,
            child: Center(
              child: Text(label,
                  style: theme.textTheme.titleMedium?.copyWith(color: selected ? scheme.onPrimary : scheme.onSurface)),
            ),
          ),
        ),
      ),
    );
  }
}

/// The sleep timer (FR-D1): 15, 30, 60 minutes, "until end of chapter", "off".
Future<void> showSleepSheet(BuildContext context, NarrationController narration) {
  return showScrollableSheet<void>(context, (context) {
    final l10n = context.l10n;
    final current = narration.sleepTimer;
    String? subtitle;
    if (current != null) {
      subtitle = current.kind == SleepKind.endOfChapter
          ? l10n.sleepActiveChapter
          : l10n.sleepActive((current.remaining(narration.now()).inSeconds / 60).ceil());
    }
    void set(SleepTimer? t) {
      narration.setSleepTimer(t);
      Navigator.pop(context);
    }

    final selected = current == null
        ? null
        : current.kind == SleepKind.endOfChapter
            ? -1
            : current.minutes;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        sheetTitle(context, l10n.sleepTimer, subtitle: subtitle),
        const SizedBox(height: 4),
        for (final m in const [15, 30, 60])
          _Option(
            key: Key('sleep-$m'),
            label: l10n.sleepMinutes(m),
            selected: selected == m,
            onTap: () => set(SleepTimer.minutes(m, narration.now())),
          ),
        _Option(
          key: const Key('sleep-chapter'),
          label: l10n.sleepEndOfChapter,
          selected: selected == -1,
          onTap: () => set(SleepTimer.endOfChapter(narration.now())),
        ),
        if (current != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
            child: FilledButton.tonalIcon(
              key: const Key('sleep-off'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: () => set(null),
              icon: const Icon(Icons.close_rounded),
              label: Text(l10n.sleepOff),
            ),
          ),
      ]),
    );
  });
}

class _Option extends StatelessWidget {
  const _Option({super.key, required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: ListTile(
        selected: selected,
        title: Text(label),
        trailing: selected ? Icon(Icons.check_rounded, color: scheme.primary) : null,
        onTap: onTap,
      ),
    );
  }
}

/// A footnote over the page, without a transition (FR-R3), lazily translated when reading translation/bilingual (FR-2).
Future<void> showNoteSheet(
  BuildContext context, {
  ScreenExtensions? extensions,
  required Book book,
  required String noteId,
  required PageStyle style,
  TranslationCoordinator? translator,
  String? targetLang,
}) {
  final note = book.notes[noteId];
  if (note == null) return Future.value();
  final number = _noteNumber(book, noteId);
  return showScrollableSheet<void>(context, (context) {
    return _NoteSheetBody(
      extensions: extensions,
      book: book,
      noteId: noteId,
      number: number,
      note: note,
      style: style,
      translator: translator,
      targetLang: targetLang,
    );
  });
}

class _NoteSheetBody extends StatefulWidget {
  const _NoteSheetBody({
    this.extensions,
    required this.book,
    required this.noteId,
    required this.number,
    required this.note,
    required this.style,
    this.translator,
    this.targetLang,
  });

  final ScreenExtensions? extensions;

  final Book book;
  final String noteId;
  final String number;
  final Note note;
  final PageStyle style;
  final TranslationCoordinator? translator;
  final String? targetLang;

  @override
  State<_NoteSheetBody> createState() => _NoteSheetBodyState();
}

class _NoteSheetBodyState extends State<_NoteSheetBody> {
  TranslatedNote? _translated;
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    final tr = widget.translator;
    final lang = widget.targetLang;
    if (tr != null && lang != null && lang.isNotEmpty) {
      _loading = true;
      tr.translateNote(widget.book, widget.noteId, targetLang: lang).then((res) {
        if (mounted) {
          setState(() {
            _translated = res;
            _error = null;
            _loading = false;
          });
        }
      }, onError: (Object e) {
        if (mounted) {
          setState(() {
            _loading = false;
            if (e is TranslationError && e.reason == TranslationErrorReason.cancelled) return;
            _error = e;
          });
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final texts = _translated != null
        ? [for (final b in _translated!.blocks) b.displayText]
        : [for (final b in widget.note.blocks) b.text];
    final errorText = _error == null
        ? null
        : (widget.extensions?.formatTranslationError(context, _error!) ??
            translationErrorText(context.l10n, _error!));
    return Padding(
      key: const Key('note-sheet'),
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(
              context.l10n.note(widget.number),
              style: theme.textTheme.titleSmall?.copyWith(color: scheme.primary),
            ),
          ),
          if (_loading)
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
        ]),
        if (errorText != null) ...[
          const SizedBox(height: 6),
          Text(
            errorText,
            key: const Key('note-translation-error'),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
        const SizedBox(height: 10),
        for (final text in texts)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              text,
              textDirection: flutterTextDirection(detectTextDirection(text)),
              textScaler: TextScaler.noScaling,
              style: widget.style.body.copyWith(color: scheme.onSurface),
            ),
          ),
      ]),
    );
  }
}

/// Settings and the reading mode sheet share the target language picker.
Future<String?> showTranslationLanguageSheet(
  BuildContext context, {
  required String? current,
  bool showGlobalHint = false,
}) {
  return showScrollableSheet<String>(context, (context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return RadioGroup<String>(
      groupValue: current ?? '',
      onChanged: (v) => Navigator.pop(context, v),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        sheetTitle(
          context,
          l10n.translationLanguage,
          subtitle: showGlobalHint ? l10n.translationLanguageGlobalHint : null,
        ),
        for (final (code, name) in [('', l10n.sameAsInterface), ...translationLanguages(l10n)])
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: ListTile(
              key: Key('translation-language-${code.isEmpty ? 'interface' : code}'),
              selected: (current ?? '') == code,
              leading: Radio<String>(value: code),
              title: Text(name, style: (current ?? '') == code ? TextStyle(color: scheme.onSurface) : null),
              onTap: () => Navigator.pop(context, code),
            ),
          ),
        const SizedBox(height: 16),
      ]),
    );
  });
}

enum _ChapterReadiness { loading, untranslated, partial, complete }

/// Reading mode sheet with a single-row mode switch,
/// decoupled narration source, contextual chapter actions, and in-place global target language picker.
Future<void> showTranslationSheet(
  BuildContext context, {
  ScreenExtensions? extensions,
  required Book book,
  required int chapterIndex,
  required Library library,
  required AppSettings settings,
  required String Function(String interfaceCode) resolveTargetLang,
  required TranslationCoordinator? translator,
  required VoidCallback onNarrationSourceChanged,
  required VoidCallback onTargetLanguageChanged,
}) {
  return showScrollableSheet<void>(context, (context) {
    return _TranslationSheetBody(
      extensions: extensions,
      book: book,
      chapterIndex: chapterIndex,
      library: library,
      settings: settings,
      resolveTargetLang: resolveTargetLang,
      translator: translator,
      onNarrationSourceChanged: onNarrationSourceChanged,
      onTargetLanguageChanged: onTargetLanguageChanged,
    );
  });
}

class _TranslationSheetBody extends StatefulWidget {
  const _TranslationSheetBody({
    this.extensions,
    required this.book,
    required this.chapterIndex,
    required this.library,
    required this.settings,
    required this.resolveTargetLang,
    required this.translator,
    required this.onNarrationSourceChanged,
    required this.onTargetLanguageChanged,
  });

  final ScreenExtensions? extensions;

  final Book book;
  final int chapterIndex;
  final Library library;
  final AppSettings settings;
  final String Function(String interfaceCode) resolveTargetLang;
  final TranslationCoordinator? translator;
  final VoidCallback onNarrationSourceChanged;
  final VoidCallback onTargetLanguageChanged;

  @override
  State<_TranslationSheetBody> createState() => _TranslationSheetBodyState();
}

class _TranslationSheetBodyState extends State<_TranslationSheetBody> {
  bool _running = false;
  int _done = 0;
  int _total = 0;
  Object? _error;
  String? _localeCode;
  String _inspectedLang = '';
  int _readinessSeq = 0;
  int _actionSeq = 0;
  _ChapterReadiness _readiness = _ChapterReadiness.loading;
  StreamSubscription<ChapterUpdateEvent>? _chapterSub;

  @override
  void initState() {
    super.initState();
    _chapterSub = widget.translator?.onChapterUpdated.listen((e) {
      if (!mounted) return;
      if (e.bookId == widget.book.id && e.chapterIndex == widget.chapterIndex && e.targetLang == _activeTargetLang()) {
        unawaited(_inspectReadiness(_activeTargetLang()));
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _localeCode = Localizations.maybeLocaleOf(context)?.languageCode;
    final lang = _activeTargetLang();
    if (_inspectedLang != lang) {
      unawaited(_inspectReadiness(lang));
    }
  }

  @override
  void dispose() {
    widget.extensions?.leave(this);
    unawaited(_chapterSub?.cancel() ?? Future<void>.value());
    super.dispose();
  }

  String _activeTargetLang() => widget.resolveTargetLang(_localeCode ?? widget.settings.language ?? 'en');

  Future<void> _inspectReadiness(String targetLang) async {
    _inspectedLang = targetLang;
    final seq = ++_readinessSeq;
    final tr = widget.translator;
    if (tr == null) {
      if (mounted) setState(() => _readiness = _ChapterReadiness.untranslated);
      return;
    }
    final ch = widget.book.chapters[widget.chapterIndex];
    final translatableIndices = [
      for (var i = ch.firstBlock; i < ch.endBlock; i++)
        if (isTranslatableBlock(widget.book.blocks[i])) i,
    ];
    final cached = await tr.store.loadChapter(
      widget.book.id,
      widget.chapterIndex,
      targetLang: targetLang,
      parserVersion: widget.book.parserVersion,
    );
    if (!mounted || seq != _readinessSeq || targetLang != _activeTargetLang()) return;
    if (translatableIndices.isEmpty) {
      setState(() => _readiness = _ChapterReadiness.complete);
      return;
    }
    var readyCount = 0;
    if (cached != null) {
      for (final idx in translatableIndices) {
        if (cached.blocks.containsKey(idx)) readyCount++;
      }
    }
    final next = readyCount == 0
        ? _ChapterReadiness.untranslated
        : readyCount >= translatableIndices.length
            ? _ChapterReadiness.complete
            : _ChapterReadiness.partial;
    setState(() => _readiness = next);
  }

  Future<void> _runChapterAction({required bool retranslate}) async {
    final tr = widget.translator;
    if (tr == null || _running) return;
    final ext = widget.extensions;
    if (ext != null) {
      if (!await ext.authorize(ServiceAction.translation, this)) return;
      if (!mounted || _running) return;
    }
    final lang = _activeTargetLang();
    final seq = ++_actionSeq;
    setState(() {
      _running = true;
      _error = null;
      _done = 0;
      _total = 0;
    });
    try {
      void progress(int d, int t) {
        if (mounted && seq == _actionSeq) {
          setState(() {
            _done = d;
            _total = t;
          });
        }
      }

      if (retranslate) {
        await tr.retranslateChapter(
          widget.book,
          widget.chapterIndex,
          targetLang: lang,
          onProgress: progress,
        );
      } else {
        await tr.translateChapterAhead(
          widget.book,
          widget.chapterIndex,
          targetLang: lang,
          onProgress: progress,
        );
      }
      if (mounted && seq == _actionSeq) setState(() => _running = false);
    } on TranslationError catch (e) {
      if (mounted && seq == _actionSeq) {
        setState(() {
          _running = false;
          if (e.reason != TranslationErrorReason.cancelled) _error = e;
        });
      }
    } catch (e) {
      if (mounted && seq == _actionSeq) {
        setState(() {
          _running = false;
          _error = e;
        });
      }
    } finally {
      if (mounted) unawaited(_inspectReadiness(_activeTargetLang()));
    }
  }

  Future<void> _pickLanguage() async {
    final picked = await showTranslationLanguageSheet(
      context,
      current: widget.settings.translationLanguage,
      showGlobalHint: true,
    );
    if (!mounted || picked == null) return;
    final next = picked.isEmpty ? null : picked;
    if (next == widget.settings.translationLanguage) return;
    widget.settings.translationLanguage = next;
    widget.translator?.cancelAll();
    widget.onTargetLanguageChanged();
    _actionSeq++;
    setState(() {
      _error = null;
      _running = false;
      _done = 0;
      _total = 0;
      _readiness = _ChapterReadiness.loading;
    });
    unawaited(_inspectReadiness(_activeTargetLang()));
  }

  Widget _retranslateButton(AppLocalizations l10n, bool disabled) => TextButton(
        key: const Key('retranslate-chapter'),
        style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
        onPressed: disabled ? null : () => _runChapterAction(retranslate: true),
        child: Text(l10n.retranslateChapter, textAlign: TextAlign.center),
      );

  Widget _actionControls(AppLocalizations l10n) {
    final disabled = _running || widget.translator == null;
    if (_readiness == _ChapterReadiness.loading) {
      return FilledButton.tonal(
        key: const Key('translate-chapter-ahead'),
        onPressed: null,
        child: Text(l10n.translateChapterAhead, textAlign: TextAlign.center),
      );
    }
    if (_readiness == _ChapterReadiness.complete) {
      return _retranslateButton(l10n, disabled);
    }
    if (_readiness == _ChapterReadiness.partial || _error != null) {
      final primaryLabel = _readiness == _ChapterReadiness.partial
          ? l10n.continueChapterTranslation
          : l10n.translateChapterAhead;
      return ButtonPair(
        labels: [primaryLabel, l10n.retranslateChapter],
        first: FilledButton.tonal(
          key: const Key('translate-chapter-ahead'),
          onPressed: disabled ? null : () => _runChapterAction(retranslate: false),
          child: Text(primaryLabel, textAlign: TextAlign.center),
        ),
        second: _retranslateButton(l10n, disabled),
      );
    }
    return FilledButton.tonal(
      key: const Key('translate-chapter-ahead'),
      onPressed: disabled ? null : () => _runChapterAction(retranslate: false),
      child: Text(l10n.translateChapterAhead, textAlign: TextAlign.center),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.library, widget.settings]),
      builder: (context, _) {
        final mode = widget.library.bookViewMode(widget.book.id);
        final source = widget.library.bookNarrationSource(widget.book.id);
        final langLabel = translationLanguageLabel(l10n, _activeTargetLang());
        final errorText = _error == null
            ? null
            : (widget.extensions?.formatTranslationError(context, _error!) ??
                translationErrorText(l10n, _error!));
        return Padding(
          key: const Key('translation-sheet'),
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              sheetTitle(context, l10n.readingMode),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 8),
                    SegmentedButton<ViewMode>(
                      key: const Key('view-mode-segmented'),
                      showSelectedIcon: false,
                      style: SegmentedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        visualDensity: VisualDensity.standard,
                      ),
                      segments: [
                        for (final entry in [
                          (ViewMode.original, l10n.viewOriginal, 'view-mode-original'),
                          (ViewMode.translation, l10n.viewTranslation, 'view-mode-translation'),
                          (ViewMode.bilingual, l10n.viewBilingual, 'view-mode-bilingual'),
                        ])
                          ButtonSegment<ViewMode>(
                            value: entry.$1,
                            label: FittedBox(
                              key: Key(entry.$3),
                              fit: BoxFit.scaleDown,
                              child: Text(entry.$2, maxLines: 1, softWrap: false),
                            ),
                          ),
                      ],
                      selected: {mode},
                      onSelectionChanged: (sel) async {
                        final next = sel.first;
                        if (next == mode) return;
                        final ext = widget.extensions;
                        if (next != ViewMode.original && ext != null) {
                          if (!await ext.authorize(ServiceAction.translation, this)) return;
                          if (!mounted) return;
                        }
                        widget.library.setBookViewMode(widget.book.id, next);
                        widget.onNarrationSourceChanged();
                      },
                    ),
                    const SizedBox(height: 16),
                    Text(l10n.narrationSource, style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 8),
                    ButtonPair(
                      labels: [l10n.viewOriginal, l10n.viewTranslation],
                      first: _Choice(
                        key: const Key('narration-source-original'),
                        label: l10n.viewOriginal,
                        selected: source == NarrationSource.original,
                        onTap: () {
                          if (source == NarrationSource.original) return;
                          widget.library.setBookNarrationSource(widget.book.id, NarrationSource.original);
                          widget.onNarrationSourceChanged();
                        },
                      ),
                      second: _Choice(
                        key: const Key('narration-source-translation'),
                        label: l10n.viewTranslation,
                        selected: source == NarrationSource.translation,
                        onTap: () async {
                          if (source == NarrationSource.translation) return;
                          final ext = widget.extensions;
                          if (ext != null) {
                            if (!await ext.authorize(ServiceAction.translation, this)) return;
                            if (!mounted) return;
                          }
                          widget.library.setBookNarrationSource(widget.book.id, NarrationSource.translation);
                          widget.onNarrationSourceChanged();
                        },
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (_running) ...[
                      LinearProgressIndicator(value: _total > 0 ? (_done / _total).clamp(0.0, 1.0) : null),
                      const SizedBox(height: 6),
                      Text(l10n.translatingProgress, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      const SizedBox(height: 8),
                    ],
                    if (errorText != null) ...[
                      Text(
                        errorText,
                        key: const Key('translation-sheet-error'),
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                      ),
                      const SizedBox(height: 8),
                    ],
                    _actionControls(l10n),
                    const SizedBox(height: 12),
                    ListTile(
                      key: const Key('translation-target-language'),
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.g_translate_rounded),
                      title: Text(
                        l10n.translationLanguage,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        langLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Text(l10n.change, style: theme.textTheme.labelLarge?.copyWith(color: scheme.primary)),
                      onTap: _pickLanguage,
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        l10n.translationLanguageGlobalHint,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                    if (widget.extensions?.buildTranslationFooter(context) case final footer?) ...[
                      const Divider(height: 16),
                      footer,
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Recap covers the story up to the current reading position.
Future<void> showRecapSheet(
  BuildContext context, {
  ScreenExtensions? extensions,
  required Book book,
  required int currentBlock,
  int? currentOffset,
  bool boundaryInOriginal = true,
  required String targetLang,
  required bool preferTranslation,
  required RecapCoordinator recap,
  TranslationStore? translationStore,
  int Function(int chapterIndex)? chapterGeneration,
}) {
  return showScrollableSheet<void>(context, (context) {
    return _RecapSheetBody(
      extensions: extensions,
      book: book,
      currentBlock: currentBlock,
      currentOffset: currentOffset,
      boundaryInOriginal: boundaryInOriginal,
      targetLang: targetLang,
      preferTranslation: preferTranslation,
      recap: recap,
      translationStore: translationStore,
      chapterGeneration: chapterGeneration,
    );
  });
}

class _RecapSheetBody extends StatefulWidget {
  const _RecapSheetBody({
    this.extensions,
    required this.book,
    required this.currentBlock,
    this.currentOffset,
    this.boundaryInOriginal = true,
    required this.targetLang,
    required this.preferTranslation,
    required this.recap,
    this.translationStore,
    this.chapterGeneration,
  });

  final ScreenExtensions? extensions;

  final Book book;
  final int currentBlock;
  final int? currentOffset;
  final bool boundaryInOriginal;
  final String targetLang;
  final bool preferTranslation;
  final RecapCoordinator recap;
  final TranslationStore? translationStore;
  final int Function(int chapterIndex)? chapterGeneration;

  @override
  State<_RecapSheetBody> createState() => _RecapSheetBodyState();
}

class _RecapSheetBodyState extends State<_RecapSheetBody> {
  RecapResult? _result;
  Object? _error;
  bool _loading = true;
  int _done = 0;
  int _total = 0;

  @override
  void initState() {
    super.initState();
    if (widget.extensions?.deferRecapLoad ?? false) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    widget.extensions?.leave(this);
    if (widget.extensions?.cancelRecapOnDispose ?? false) {
      widget.recap.cancelBook(widget.book.id);
    }
    super.dispose();
  }

  void _dismissSelf() {
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  Future<void> _load() async {
    final ext = widget.extensions;
    if (ext != null) {
      final ok = await ext.authorize(ServiceAction.recap, this);
      if (!mounted) return;
      if (!ok) {
        _dismissSelf();
        return;
      }
    }
    setState(() {
      _loading = true;
      _error = null;
      _done = 0;
      _total = 0;
    });
    try {
      final res = await widget.recap.recapUpTo(
        widget.book,
        currentBlock: widget.currentBlock,
        currentOffset: widget.currentOffset,
        boundaryInOriginal: widget.boundaryInOriginal,
        targetLang: widget.targetLang,
        preferTranslation: widget.preferTranslation,
        translationStore: widget.translationStore,
        chapterGeneration: widget.chapterGeneration,
        onProgress: (d, t) {
          if (mounted) {
            setState(() {
              _done = d;
              _total = t;
            });
          }
        },
      );
      if (mounted) {
        setState(() {
          _result = res;
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      if ((widget.extensions?.popRecapOnCancelled ?? false) &&
          e is TranslationError &&
          e.reason == TranslationErrorReason.cancelled) {
        _dismissSelf();
        return;
      }
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final errorText = _error == null
        ? null
        : (widget.extensions?.formatTranslationError(context, _error!) ??
            translationErrorText(l10n, _error!));
    return Padding(
      key: const Key('recap-sheet'),
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sheetTitle(context, l10n.recapTitle),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
            child: Text(
              translationLanguageLabel(l10n, widget.targetLang),
              key: const Key('recap-language-caption'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 8),
                if (_loading) ...[
                  LinearProgressIndicator(value: _total > 0 ? (_done / _total).clamp(0.0, 1.0) : null),
                  const SizedBox(height: 10),
                  Text(
                    _total > 0 ? l10n.recapProgress(_done, _total) : l10n.recapLoading,
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ] else if (errorText != null) ...[
                  Text(errorText, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error)),
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    key: const Key('recap-retry-btn'),
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(l10n.recapRetry),
                  ),
                ] else if (_result == null || _result!.isEmpty) ...[
                  Text(l10n.recapEmpty, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                ] else ...[
                  if (_result!.truncatedOldChapters) ...[
                    Row(
                      key: const Key('recap-truncated-notice'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.info_outline_rounded, size: 18, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l10n.recapTruncatedNotice,
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_result!.knownCharacters.isNotEmpty) ...[
                    Text(l10n.recapCharacters, style: theme.textTheme.titleSmall?.copyWith(color: scheme.primary)),
                    const SizedBox(height: 8),
                    Wrap(
                      key: const Key('recap-characters'),
                      spacing: 16,
                      runSpacing: 6,
                      children: [
                        for (final e in _result!.knownCharacters)
                          Text(e.target.isNotEmpty ? e.target : e.source, style: theme.textTheme.bodyMedium),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                  for (final sec in _result!.sections) ...[
                    Text(
                      sec.isLivePrefix
                          ? l10n.recapLiveChapter
                          : (sec.title.isEmpty ? '${sec.chapterIndex + 1}' : sec.title),
                      style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSurface),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      sec.summary,
                      textDirection: flutterTextDirection(detectTextDirection(sec.summary)),
                      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (widget.extensions?.buildRecapFooter(context) case final footer?) ...[
                    const Divider(height: 16),
                    footer,
                  ],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _noteNumber(Book book, String noteId) {
  for (final b in book.blocks) {
    for (final s in b.spans) {
      if (s.noteId == noteId) return b.text.substring(s.start, s.end);
    }
  }
  return '';
}
