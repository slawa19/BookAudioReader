import 'package:material_ui/material_ui.dart';

import '../playback/narration.dart';
import '../tts/voices.dart';

/// Protected reader actions that may require an optional authorization step.
enum ServiceAction { narration, translation, recap, voiceSample }

/// Formatted voice sample error text and whether to show it without a provider prefix.
typedef VoiceErrorDisplay = ({String message, bool showDirectly});

/// Optional extension points that let an embedding shell customize screen behavior
/// without copying or replacing core screens.
///
/// The default implementations match the standalone app behavior exactly:
/// leaving `AppServices.extensions` as `null` must behave identically to
/// supplying a subclass that overrides zero members.
abstract class ScreenExtensions {
  const ScreenExtensions();

  // --- Shared lifecycle & gating ---

  /// Must return a stable [Listenable] instance (never allocate a fresh merge per read).
  Listenable? get listenable => null;

  /// When `true`, reader playback skips the built-in personal API key prompt.
  bool get bypassesPersonalKeyGate => false;

  /// Checks whether [action] requested by [origin] may proceed.
  Future<bool> authorize(ServiceAction action, Object origin) async => true;

  /// Notifies the adapter that [origin] is being disposed.
  void leave(Object origin) {}

  /// Cancels any pending authorization owned by a closing reader screen.
  void cancelPending() {}

  // --- SettingsScreen ---

  bool get useCompactSettingsAppBar => false;

  void onOpenSettings({required bool focusKey}) {}

  bool get showPersonalKeySection => true;

  bool get showSpentSection => true;

  bool? get hasPersonalKeyOverride => null;

  bool get autoSaveKeyOnBlur => true;

  bool get trimKeyOnSave => false;

  bool validatePersonalKey(BuildContext context, String trimmedKey) => true;

  void onPersonalKeySaved() {}

  Widget? buildSettingsTop(BuildContext context) => null;

  Widget? buildSettingsBottom(BuildContext context) => null;

  Widget? buildKeyFieldSaveAction(BuildContext context, VoidCallback onSave) => null;

  String? formatModelSubtitle(BuildContext context, TtsModel model) => null;

  Widget? buildModelSheet(BuildContext context, TtsModel current) => null;

  // --- VoiceScreen ---

  Widget? buildVoiceTopNotice(BuildContext context) => null;

  bool get compactProbePhrase => false;

  VoiceErrorDisplay? formatVoiceError(BuildContext context, String? rawError) => null;

  // --- PlayerPanel & ReaderScreen ---

  bool get hasPlayerTopStrip => false;

  Widget? buildPlayerTopStrip(BuildContext context, VoidCallback onTopUp) => null;

  Widget? buildPlayerError(
    BuildContext context,
    NarrationError error, {
    required VoidCallback onClose,
    required VoidCallback onPlay,
  }) => null;

  bool isCancelledPlaybackError(NarrationError? error) => false;

  void onPlayerTopUp(BuildContext context, VoidCallback fallbackAction) => fallbackAction();

  // --- TocScreen ---

  Widget? buildTocDownloadGuard(BuildContext context, {VoidCallback? onListenNow}) => null;

  Future<bool> authorizeChapterDownload(BuildContext context, Object origin) async => true;

  String? formatDownloadEstimate(BuildContext context, int minutes) => null;

  String? formatDownloadError(BuildContext context, String? rawMessage) => null;

  // --- ReaderSheets (Translation, Recap, Notes) ---

  String? formatTranslationError(BuildContext context, Object error) => null;

  Widget? buildTranslationFooter(BuildContext context) => null;

  Widget? buildRecapFooter(BuildContext context) => null;

  bool get deferRecapLoad => false;

  bool get cancelRecapOnDispose => false;

  bool get popRecapOnCancelled => false;
}
