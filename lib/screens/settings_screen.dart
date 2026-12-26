import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../playback/tariffs.dart';
import '../tts/voices.dart';
import 'common.dart';
import 'l10n/app_localizations.dart';
import 'reader_sheets.dart';
import 'services.dart';
import 'voice_screen.dart';

/// Settings are one screen: key, voice, model, interface language, spent, space for narration.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.services, this.focusKey = false, this.openModel = false});

  final AppServices services;

  /// "Listen" without a key and "Change key" after a key rejection lead here straight to the key field (FR-P7): the
  /// field is open for input even if a key is saved.
  final bool focusKey;

  /// A 404 response for the model — "Choose model" opens the choice at once.
  final bool openModel;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _keyController = TextEditingController();
  final _keyFocus = FocusNode();
  bool _editingKey = false;
  bool _deletingKey = false;

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    _editingKey = widget.focusKey;
    s.extensions?.onOpenSettings(focusKey: widget.focusKey);
    // Left the field (a tap elsewhere, another item) — a non-empty key is saved (gesture review decision E, FR-P7).
    _keyFocus.addListener(() {
      if (!_keyFocus.hasFocus) _keepTypedKey();
    });
    if (widget.openModel) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _chooseModel());
    }
  }

  @override
  void dispose() {
    _keyController.dispose();
    _keyFocus.dispose();
    super.dispose();
  }

  Future<void> _chooseModel() async {
    final current = TtsModel.byId(s.settings.modelId);
    final picked = await showScrollableSheet<TtsModel>(
      context,
      (context) => s.extensions?.buildModelSheet(context, current) ?? _ModelSheet(current: current, tariffs: s.tariffs),
    );
    // A touch on the already selected model changes nothing and does not restart the session (rule j).
    if (picked != null && picked.id != s.settings.modelId) {
      s.settings.modelId = picked.id;
      s.narration.restartSession();
    }
  }

  Future<void> _chooseLanguage() async {
    final picked = await showScrollableSheet<String>(context, (context) => _LanguageSheet(current: s.settings.language));
    // An empty string — "Same as system".
    if (picked != null) {
      final next = picked.isEmpty ? null : picked;
      if (next != s.settings.language) {
        s.settings.language = next;
        if (s.settings.translationLanguage == null) {
          s.translator?.cancelAll();
          s.narration.restartSession();
        }
      }
    }
  }

  Future<void> _chooseTranslationLanguage() async {
    final picked = await showTranslationLanguageSheet(
      context,
      current: s.settings.translationLanguage,
    );
    if (picked != null) {
      final next = picked.isEmpty ? null : picked;
      if (next != s.settings.translationLanguage) {
        s.settings.translationLanguage = next;
        s.translator?.cancelAll();
        s.narration.restartSession();
      }
    }
  }

  Future<void> _clear() async {
    final l10n = context.l10n;
    final size = formatBytes(l10n, s.audio.totalBytes);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return AlertDialog(
          icon: const Icon(Icons.music_off_rounded),
          title: Text(l10n.clearTitle),
          content: Text(l10n.clearBody(size)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.cancel)),
            FilledButton(
              key: const Key('clear-confirm'),
              style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.clear),
            ),
          ],
        );
      },
    );
    // One controller command: the session, "Download chapter", chapter readiness, probes and audio (FR-M3, A§4).
    if (ok ?? false) s.narration.clearAllNarration();
  }

  Future<void> _deleteKey() async {
    final l10n = context.l10n;
    final services = s;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return AlertDialog(
          title: Text(l10n.deleteKeyTitle),
          content: Text(l10n.deleteKeyBody),
          actionsOverflowDirection: VerticalDirection.down,
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.cancel)),
            FilledButton(
              key: const Key('key-delete-confirm'),
              style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.delete),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deletingKey = true);
    try {
      await services.settings.deleteApiKey();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.deleteKeyFailed)));
      return;
    } finally {
      if (mounted) setState(() => _deletingKey = false);
    }
    if (services.settings.hasApiKey) return;
    if (mounted) _keyController.clear();
    services.translator?.cancelAll();
    services.downloads.stop();
    services.sampler.stop();
    services.narration.close();
  }

  void _saveKey() {
    // Only the explicit delete action removes a saved key.
    final ext = s.extensions;
    final raw = _keyController.text;
    final trimmed = raw.trim();
    if (ext != null && !ext.validatePersonalKey(context, trimmed)) return;
    if (trimmed.isNotEmpty) {
      s.settings.apiKey = (ext?.trimKeyOnSave ?? false) ? trimmed : raw;
      ext?.onPersonalKeySaved();
    }
    _keyController.clear();
    setState(() => _editingKey = false);
  }

  /// Entered in the field but not confirmed by the button: on leaving the field or the screen a non-empty value is
  /// saved, an empty one does not touch the key (gesture review decision E, FR-P7).
  void _keepTypedKey() {
    final ext = s.extensions;
    if (!(ext?.autoSaveKeyOnBlur ?? true)) return;
    final raw = _keyController.text;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    if (ext != null && (!mounted || !ext.validatePersonalKey(context, trimmed))) return;
    s.settings.apiKey = (ext?.trimKeyOnSave ?? false) ? trimmed : raw;
    ext?.onPersonalKeySaved();
    _keyController.clear();
    if (mounted) setState(() => _editingKey = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    // Leaving the screen — by the "Back" arrow or the system "Back" — saves the entered key.
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _keepTypedKey();
      },
      child: _scaffold(context, theme, scheme, l10n),
    );
  }

  Widget _scaffold(BuildContext context, ThemeData theme, ColorScheme scheme, AppLocalizations l10n) {
    return Scaffold(
      body: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: Listenable.merge([s.settings, s.audio, ?s.extensions?.listenable]),
          builder: (context, _) {
            final settings = s.settings;
            final ext = s.extensions;
            final showKeySection = ext?.showPersonalKeySection ?? true;
            final showSpentSection = ext?.showSpentSection ?? true;
            final hasKey = ext?.hasPersonalKeyOverride ?? settings.hasApiKey;
            final showKeyField = !hasKey || _editingKey;
            final topWidget = ext?.buildSettingsTop(context);
            final bottomWidget = ext?.buildSettingsBottom(context);
            final voice = voiceByName(settings.voice);
            final model = TtsModel.byId(settings.modelId);
            final spent = s.spentByMonth();
            final languageName = settings.language == null
                ? l10n.asSystem
                : interfaceLanguages(l10n).firstWhere((e) => e.$1 == settings.language, orElse: () => ('', l10n.asSystem)).$2;
            final translationLanguageName = translationLanguageLabel(l10n, settings.translationLanguage);
            return CustomScrollView(slivers: [
              if (ext?.useCompactSettingsAppBar ?? false)
                SliverAppBar(pinned: true, title: Text(l10n.settings))
              else
                SliverAppBar.large(title: Text(l10n.settings)),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                sliver: SliverList.list(children: [
                  if (s.fakeTts)
                    Padding(
                      key: const Key('fake-voice'),
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Text(l10n.fakeVoice, style: theme.textTheme.titleSmall),
                    ),
                  if (topWidget != null) ...[
                    topWidget,
                    const SizedBox(height: 12),
                  ],
                  if (showKeySection && topWidget == null && !hasKey)
                    Container(
                      key: const Key('need-key'),
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(20)),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(Icons.key_rounded, color: scheme.primary),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(l10n.needKey,
                              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onPrimaryContainer)),
                        ),
                      ]),
                    ),
                  if (showKeySection) ...[
                    _Group(children: [
                      if (showKeyField)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                          child: LayoutBuilder(builder: (context, c) {
                            final hidePrefix = c.maxWidth / MediaQuery.textScalerOf(context).scale(1) < 280;
                            return TextField(
                              key: const Key('key-field'),
                              controller: _keyController,
                              focusNode: _keyFocus,
                              autofocus: widget.focusKey || _editingKey,
                              obscureText: true,
                              decoration: InputDecoration(
                                labelText: l10n.geminiKey,
                                hintText: l10n.pasteKey,
                                prefixIcon: hidePrefix ? null : const Icon(Icons.key_rounded),
                                suffixIcon: Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: TextButton(
                                    onPressed: () async {
                                      final data = await Clipboard.getData(Clipboard.kTextPlain);
                                      if (data?.text != null) _keyController.text = data!.text!;
                                      if (_keyController.text.isNotEmpty) _saveKey();
                                    },
                                    child: Text(l10n.paste),
                                  ),
                                ),
                              ),
                              onSubmitted: (_) => _saveKey(),
                            );
                          }),
                        )
                      else
                        ListTile(
                          leading: const Icon(Icons.key_rounded),
                          title: Text(l10n.geminiKey),
                          subtitle: Text('•••• ${settings.apiKeyTail}'),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                              key: const Key('key-change'),
                              tooltip: l10n.change,
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: _deletingKey ? null : () => setState(() => _editingKey = true),
                            ),
                            IconButton(
                              key: const Key('key-delete'),
                              tooltip: l10n.delete,
                              style: IconButton.styleFrom(minimumSize: const Size.square(48)),
                              icon: Icon(Icons.delete_outline_rounded, color: scheme.error),
                              onPressed: _deletingKey ? null : _deleteKey,
                            ),
                          ]),
                        ),
                      if (showKeyField) ?ext?.buildKeyFieldSaveAction(context, _saveKey),
                      ListTile(
                        leading: const Icon(Icons.open_in_new_rounded),
                        title: Text(l10n.whereKey, style: TextStyle(color: scheme.primary)),
                        onTap: () => s.openUrl(context, keyUrl),
                      ),
                    ]),
                    const SizedBox(height: 12),
                  ],
                  _Group(children: [
                    ListTile(
                      key: const Key('settings-voice'),
                      leading: const Icon(Icons.record_voice_over_rounded),
                      title: Text(l10n.voice),
                      subtitle: Text('${voice.name} — ${voiceCharacter(l10n, voice.character)}'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context)
                          .push(MaterialPageRoute<void>(builder: (_) => VoiceScreen(services: s))),
                    ),
                    ListTile(
                      key: const Key('settings-model'),
                      leading: const Icon(Icons.graphic_eq_rounded),
                      title: Text(l10n.model),
                      subtitle: Text(
                        ext?.formatModelSubtitle(context, model) ??
                            '${model.label} · ${l10n.perHour(s.tariffs.dollarsPerHour(model))}',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _chooseModel,
                    ),
                    ListTile(
                      key: const Key('settings-language'),
                      leading: const Icon(Icons.translate_rounded),
                      title: Text(l10n.language),
                      subtitle: Text(languageName),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _chooseLanguage,
                    ),
                    ListTile(
                      key: const Key('settings-translation-language'),
                      leading: const Icon(Icons.g_translate_rounded),
                      title: Text(l10n.translationLanguage),
                      subtitle: Text(translationLanguageName),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _chooseTranslationLanguage,
                    ),
                  ]),
                  if (showSpentSection) ...[
                    const SizedBox(height: 12),
                    _Group(children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                        child: Text(l10n.spent, style: theme.textTheme.titleSmall?.copyWith(color: scheme.primary)),
                      ),
                      for (var i = 0; i < spent.length; i++)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          child: Row(children: [
                            Expanded(
                              child: Text(monthName(l10n, spent[i].month),
                                  style: theme.textTheme.bodyLarge
                                      ?.copyWith(color: i == 0 ? scheme.onSurface : scheme.onSurfaceVariant)),
                            ),
                            Text(l10n.money(spent[i].dollars),
                                style: (i == 0 ? theme.textTheme.titleMedium : theme.textTheme.bodyLarge)
                                    ?.copyWith(color: i == 0 ? scheme.onSurface : scheme.onSurfaceVariant)),
                          ]),
                        ),
                      const SizedBox(height: 8),
                    ]),
                  ],
                  const SizedBox(height: 12),
                  _Group(children: [
                    LayoutBuilder(builder: (context, c) {
                      final stacked = c.maxWidth < 360 || MediaQuery.textScalerOf(context).scale(1) > 1.15;
                      final clear = s.audio.totalBytes > 0
                          ? TextButton(
                              key: const Key('clear'),
                              style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
                              onPressed: _clear,
                              child: Text(l10n.clear),
                            )
                          : null;
                      final tile = ListTile(
                        leading: const Icon(Icons.download_done_rounded),
                        title: Text(l10n.storage),
                        subtitle: Text(formatBytes(l10n, s.audio.totalBytes), key: const Key('storage-size')),
                        trailing: stacked ? null : clear,
                      );
                      if (!stacked || clear == null) return tile;
                      return Column(children: [
                        tile,
                        Align(alignment: AlignmentDirectional.centerStart, child: clear),
                      ]);
                    }),
                  ]),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Text(l10n.storageNote, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Text(
                      l10n.storageSingleBookHint,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  if (bottomWidget != null) ...[
                    const SizedBox(height: 12),
                    bottomWidget,
                  ],
                ]),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

/// A settings group is a rounded card, like in modern Android settings.
class _Group extends StatelessWidget {
  const _Group({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card.filled(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      ),
    );
  }
}

class _ModelSheet extends StatelessWidget {
  const _ModelSheet({required this.current, required this.tariffs});

  final TtsModel current;
  final Tariffs tariffs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    String note(TtsModel m) => m == TtsModel.flash ? l10n.byDefault : l10n.thirdCheaper;
    return RadioGroup<TtsModel>(
      groupValue: current,
      onChanged: (m) => Navigator.pop(context, m),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        sheetTitle(context, l10n.model),
        for (final m in TtsModel.values)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: ListTile(
              key: Key('model-${m.name}'),
              selected: m == current,
              leading: Radio<TtsModel>(value: m),
              title: Text(m.label),
              subtitle: Text('${l10n.perHour(tariffs.dollarsPerHour(m))} · ${note(m)}',
                  style: m == current ? TextStyle(color: scheme.onSurface) : null),
              onTap: () => Navigator.pop(context, m),
            ),
          ),
        if (tariffs.beforePriceChange)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
            child: Text(
              l10n.price2027(TtsModel.flash.dollarsPerHourFrom2027, TtsModel.flashLite.dollarsPerHourFrom2027),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          )
        else
          const SizedBox(height: 24),
      ]),
    );
  }
}

/// "Language": "Same as system" and the five interface languages, each named in itself. Returns the language code or
/// an empty string for "Same as system".
class _LanguageSheet extends StatelessWidget {
  const _LanguageSheet({required this.current});

  final String? current;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return RadioGroup<String>(
      groupValue: current ?? '',
      onChanged: (v) => Navigator.pop(context, v),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        sheetTitle(context, l10n.language),
        for (final (code, name) in [('', l10n.asSystem), ...interfaceLanguages(l10n)])
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: ListTile(
              key: Key('language-${code.isEmpty ? 'system' : code}'),
              selected: (current ?? '') == code,
              leading: Radio<String>(value: code),
              title: Text(name, style: (current ?? '') == code ? TextStyle(color: scheme.onSurface) : null),
              onTap: () => Navigator.pop(context, code),
            ),
          ),
        const SizedBox(height: 16),
      ]),
    );
  }
}
