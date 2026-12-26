import 'package:material_ui/material_ui.dart';

import '../book/model.dart';
import '../library/library.dart';
import '../playback/voice_sample.dart';
import '../tts/voices.dart';
import 'common.dart';
import 'screen_extensions.dart';
import 'services.dart';

/// Voice choice (FR-V1, FR-V2). With [book] — the book's own voice (the first row is "As in settings"),
/// without — the app voice. The probe phrase is in the book language; for the app voice — in the interface language.
class VoiceScreen extends StatefulWidget {
  const VoiceScreen({super.key, required this.services, this.book});

  final AppServices services;
  final Book? book;

  @override
  State<VoiceScreen> createState() => _VoiceScreenState();
}

class _VoiceScreenState extends State<VoiceScreen> {
  static const _asSettings = '';

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    // Opening the voice screen pauses listening (FR-V1) — after the first frame, not in the middle of building.
    WidgetsBinding.instance.addPostFrameCallback((_) => s.narration.pause());
  }

  @override
  void dispose() {
    s.extensions?.leave(this);
    s.sampler.stop();
    super.dispose();
  }

  String get _value {
    final book = widget.book;
    if (book == null) return s.settings.voice;
    return s.library.bookVoice(book.id) ?? _asSettings;
  }

  String _language(BuildContext context) {
    final book = widget.book;
    if (book == null) return context.l10n.localeName;
    if (s.library.bookNarrationSource(book.id) == NarrationSource.translation) {
      return s.effectiveTranslationLanguage(context.l10n.localeName);
    }
    return book.language;
  }

  /// The voice that voices the book of this screen (or the book of the current listening — for the app voice).
  String _effectiveVoice() {
    final bookId = widget.book?.id ?? s.narration.bookId;
    return (bookId == null ? null : s.library.bookVoice(bookId)) ?? s.settings.voice;
  }

  void _select(String? v) {
    // A touch on the already selected row changes nothing and does not restart the session (rule j).
    if (v == null || v == _value) return;
    final before = _effectiveVoice();
    final book = widget.book;
    if (book == null) {
      s.settings.voice = v;
    } else {
      s.library.setBookVoice(book.id, v == _asSettings ? null : v);
    }
    // A voice change — a new session from the current segment with the previous intent (FR-V2); the same voice under
    // another row ("As in settings" and the same one explicitly) does not change the audio.
    if (_effectiveVoice() != before) s.narration.restartSession();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final book = widget.book;
    final female = allVoices.where((v) => v.female).toList();
    final male = allVoices.where((v) => !v.female).toList();
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l10n.voice),
          Text(book == null ? l10n.voiceForApp : l10n.voiceForBook(book.title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
        ]),
      ),
      body: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: Listenable.merge([s.library, s.settings, s.sampler, ?s.extensions?.listenable]),
          builder: (context, _) {
            final ext = s.extensions;
            final phrase = s.sampler.phraseFor(_language(context));
            final probeText = (ext?.compactProbePhrase ?? false) ? phrase : l10n.probeNote(phrase);
            return RadioGroup<String>(
              groupValue: _value,
              onChanged: _select,
              child: CustomScrollView(slivers: [
                if (ext?.buildVoiceTopNotice(context) case final notice?) SliverToBoxAdapter(child: notice),
                if (book != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                      child: _VoiceTile(
                        value: _asSettings,
                        selected: _value == _asSettings,
                        title: l10n.voiceAsSettings,
                        subtitle: l10n.voiceNow(s.settings.voice),
                      ),
                    ),
                  ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                    child: Text(probeText,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                ),
                _header(context, l10n.female(female.length)),
                _list(context, female),
                _header(context, l10n.male(male.length)),
                _list(context, male),
              ]),
            );
          },
        ),
      ),
    );
  }

  Widget _header(BuildContext context, String text) {
    final theme = Theme.of(context);
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 20, 24, 6),
        child: Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
      ),
    );
  }

  /// On a narrow screen with a large font "Probe" is an icon button: the voice name and character are not broken
  /// mid-word.
  bool _compact(BuildContext context) =>
      MediaQuery.sizeOf(context).width / MediaQuery.textScalerOf(context).scale(1) < 340;

  Widget _list(BuildContext context, List<Voice> voices) => SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        sliver: SliverList.builder(
          itemCount: voices.length,
          itemBuilder: (context, i) {
            final v = voices[i];
            final sampling = s.sampler.voice == v.name ? s.sampler.state : SampleState.idle;
            final customError = sampling == SampleState.failed
                ? s.extensions?.formatVoiceError(context, s.sampler.errorMessage)
                : null;
            return _VoiceTile(
              key: Key('voice-${v.name}'),
              value: v.name,
              selected: _value == v.name,
              title: v.name,
              subtitle: widget.book != null && _value == _asSettings && v.name == s.settings.voice
                  ? '${voiceCharacter(context.l10n, v.character)} · ${context.l10n.voiceAsSettings}'
                  : voiceCharacter(context.l10n, v.character),
              error: sampling == SampleState.failed ? (customError?.message ?? s.sampler.errorMessage) : null,
              showErrorDirectly: customError?.showDirectly ?? false,
              trailing: _ProbeButton(
                key: Key('probe-${v.name}'),
                compact: _compact(context),
                state: sampling,
                progress: s.sampler.progress,
                onPressed: () async {
                  if (sampling == SampleState.loading || sampling == SampleState.playing) {
                    s.sampler.stop();
                    return;
                  }
                  final language = _language(context);
                  final profile = VoiceProfile(voiceId: v.name, model: s.settings.modelId);
                  final ext = s.extensions;
                  if (ext != null) {
                    if (!await ext.authorize(ServiceAction.voiceSample, this)) return;
                    if (!mounted) return;
                  }
                  s.sampler.play(profile, bookLanguage: language);
                },
              ),
            );
          },
        ),
      );
}

class _VoiceTile extends StatelessWidget {
  const _VoiceTile({
    super.key,
    required this.value,
    required this.selected,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.error,
    this.showErrorDirectly = false,
  });

  final String value;
  final bool selected;
  final String title;
  final String subtitle;
  final Widget? trailing;

  /// A permanent probe error — provider text by default, or formatted by extensions.
  final String? error;
  final bool showErrorDirectly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // On the highlight the secondary color in sepia gives contrast 4.2 — the selected row's label in the primary color.
    final sub = TextStyle(color: selected ? scheme.onSurface : null);
    return ListTile(
      selected: selected,
      contentPadding: const EdgeInsets.only(left: 4, right: 8),
      leading: Radio<String>(value: value),
      title: Text(title),
      subtitle: error == null
          ? Text(subtitle, style: sub)
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(subtitle, style: sub),
              Text(
                showErrorDirectly
                    ? '${context.l10n.probeFailed}. ${error!}'
                    : '${context.l10n.probeFailed}. ${context.l10n.google(error!)}',
                key: const Key('probe-error'),
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ]),
      trailing: trailing,
      onTap: () => RadioGroup.maybeOf<String>(context)?.onChanged(value),
    );
  }
}

class _ProbeButton extends StatelessWidget {
  const _ProbeButton(
      {super.key, required this.state, required this.progress, required this.onPressed, this.compact = false});

  final SampleState state;
  final double progress;
  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final busy = state == SampleState.loading || state == SampleState.playing;
    final label = busy ? context.l10n.stopShort : context.l10n.probe;
    final icon = busy
        ? SizedBox.square(
            dimension: 22,
            child: Stack(alignment: Alignment.center, children: [
              CircularProgressIndicator(
                value: state == SampleState.playing ? progress : null,
                strokeWidth: 2.5,
                color: scheme.onPrimary,
              ),
              const Icon(Icons.stop_rounded, size: 16),
            ]),
          )
        : Icon(state == SampleState.failed ? Icons.refresh_rounded : Icons.play_arrow_rounded, size: 20);
    const target = Size(48, 48);
    if (compact) {
      final style = IconButton.styleFrom(minimumSize: target, visualDensity: VisualDensity.standard);
      return busy
          ? IconButton.filled(style: style, tooltip: label, onPressed: onPressed, icon: icon)
          : IconButton.filledTonal(style: style, tooltip: label, onPressed: onPressed, icon: icon);
    }
    final style = FilledButton.styleFrom(minimumSize: target, visualDensity: VisualDensity.standard);
    return busy
        ? FilledButton.icon(style: style, onPressed: onPressed, icon: icon, label: Text(label))
        : FilledButton.tonalIcon(style: style, onPressed: onPressed, icon: icon, label: Text(label));
  }
}
