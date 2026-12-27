import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:http/http.dart' as http;

import '../audio/audio_encoder.dart';
import '../audio/file_audio_store.dart';
import '../book/model.dart';
import '../book/parse.dart';
import '../library/file_library.dart';
import '../library/incoming_files.dart';
import '../library/library.dart';
import '../library/secret_store.dart';
import '../library/settings.dart';
import '../platform/platform.dart';
import '../platform/secret_store.dart';
import '../platform/audio_encoder.dart';
import '../platform/external_links.dart';
import '../platform/notification_permission.dart';
import '../platform/quote_exporter.dart';
import '../playback/file_chapter_download.dart';
import '../playback/clock.dart';
import '../playback/controller.dart';
import '../playback/file_quote_audio.dart';
import '../playback/file_voice_sample.dart';
import '../playback/just_audio_player.dart';
import '../playback/media_session.dart';
import '../playback/player.dart';
import '../playback/notification_prompt.dart';
import '../playback/quote_audio.dart';
import '../playback/screen_awake.dart';
import '../playback/synthesis_queue.dart';
import '../playback/tariffs.dart';
import '../screens/common.dart';
import '../screens/l10n/app_localizations.dart';
import '../screens/reader_screen.dart';
import '../screens/services.dart';
import '../translation/coordinator.dart';
import '../translation/engine.dart';
import '../translation/fake_engine.dart';
import '../translation/file_recap_store.dart';
import '../translation/file_store.dart';
import '../translation/recap.dart';
import '../tts/voices.dart';
import '../tts/engine.dart';
import '../tts/fake_engine.dart';
import 'app.dart' show resolveLocale, supportedLocales;
import 'assembly.dart';
import 'current_key_engine.dart';
import 'media_lifecycle.dart';
import 'native_settings.dart';
import 'notification_artwork.dart';
import 'screen_awake.dart';
import 'theme.dart';

/// The Android root: files, synthesis, players and the media session outlive the screens.
class NativeApplication extends AppAssembly {
  final FileLibrary library;
  @override
  final AppSettings settings;
  final IncomingFiles incoming;
  @override
  late final AppServices services;
  GlobalKey<NavigatorState>? _navigator;
  StreamSubscription<IncomingFile>? _subscription;
  Future<void> _imports = Future.value();
  Future<void> _shelfReady = Future.value();
  bool _picking = false;
  Future<void>? _flushing;
  int _opening = 0;
  late final SynthesisQueue queue;
  late final FileChapterDownloads downloads;
  late final TranslationCoordinator translator;
  late final RecapCoordinator recap;
  late final ScreenAwakePort _screenAwake;
  late final NotificationPrompt _notificationPrompt;
  late final PlayerPort player, samplePlayer;
  late final PlayerPort _quotePreviewPort;
  late final _PlayerQuotePreview _quotePreview;
  late final NarrationMediaHandler media;
  NarrationAudioFocus? _focus;
  http.Client? _transport;
  Uri? _art;

  /// Tests replace only the incoming-files source and the storage directory.
  static Future<NativeApplication> create({
    Directory? root,
    IncomingFiles? incoming,
    LibraryParser? parser,
    DateTime Function()? clock,
    LibraryTimer? timer,
    SecretStore? secretStore,
    AudioEncoder? encoder,
    PlayerPort? player,
    PlayerPort? samplePlayer,
    TtsEngine? engine,
    PlaybackClock playbackClock = const SystemPlaybackClock(),
    bool fakeTts = useFakeTts,
    MediaServiceLifecycle? mediaLifecycle,
    ScreenAwakePort? screenAwake,
    Future<bool> Function()? requestNotifications,
  }) async {
    final settings = NativeSettings(
      voice: defaultVoiceName,
      modelId: TtsModel.flash.id,
      secretStore: secretStore ?? AndroidSecretStore(),
      fakeTts: fakeTts,
    );
    final library = FileLibrary(
      root ?? await getApplicationSupportDirectory(),
      settings: settings,
      parser: parser,
      interfaceLanguage: () => resolveLocale(
        settings.language == null
            ? WidgetsBinding.instance.platformDispatcher.locales
            : [Locale(settings.language!)],
        supportedLocales,
      ).languageCode,
      clock: clock,
      timer: timer,
    );
    await library.ready;
    return NativeApplication.fromLibrary(
      library,
      incoming ?? AndroidIncomingFiles(),
      clock: clock,
      encoder: encoder,
      player: player,
      samplePlayer: samplePlayer,
      engine: engine,
      playbackClock: playbackClock,
      fakeTts: fakeTts,
      mediaLifecycle: mediaLifecycle,
      screenAwake: screenAwake,
      requestNotifications: requestNotifications,
    );
  }

  /// A ready shelf is passed to the constructor; [create] selects the Android storage.
  NativeApplication.fromLibrary(
    this.library,
    this.incoming, {
    DateTime Function()? clock,
    AudioEncoder? encoder,
    PlayerPort? player,
    PlayerPort? samplePlayer,
    TtsEngine? engine,
    PlaybackClock playbackClock = const SystemPlaybackClock(),
    bool fakeTts = useFakeTts,
    MediaServiceLifecycle? mediaLifecycle,
    ScreenAwakePort? screenAwake,
    Future<bool> Function()? requestNotifications,
  }) : settings = library.settings {
    final audio = FileAudioStore(library.root, encoder: encoder ?? const AndroidAudioEncoder());
    final tariffs = Tariffs(today: clock ?? DateTime.now);
    final TtsEngine synthesis;
    final TranslationEngine translationEngine;
    final RecapEngine recapEngine;
    if (engine != null) {
      synthesis = engine;
      translationEngine = FakeTranslationEngine();
      recapEngine = FakeRecapEngine();
    } else if (fakeTts) {
      synthesis = FakeTtsEngine(delay: const Duration(seconds: 2));
      translationEngine = FakeTranslationEngine();
      recapEngine = FakeRecapEngine();
    } else {
      final client = _transport = http.Client();
      synthesis = CurrentKeyEngine(settings, client);
      translationEngine = CurrentKeyTranslationEngine(settings, client);
      recapEngine = CurrentKeyRecapEngine(settings, client);
    }
    final nowFn = clock ?? DateTime.now;
    void recordTextUsage(TranslationUsage usage, String model) {
      if (usage.inputTokens == 0 && usage.outputTokens == 0 && usage.cachedInputTokens == 0) return;
      unawaited(
        library
            .recordUsage(
              modelId: model,
              audioTokens: 0,
              inputTokens: usage.inputTokens,
              outputTokens: usage.outputTokens,
              cachedInputTokens: usage.cachedInputTokens,
              at: nowFn(),
            )
            .catchError((Object error) {
              library.recordFileFailure('usage.json', error);
            }),
      );
    }

    translator = TranslationCoordinator(
      engine: translationEngine,
      store: FileTranslationStore(library.root),
      onUsage: recordTextUsage,
      redactSecret: (msg) {
        final key = settings.apiKey ?? '';
        return key.isEmpty ? msg : msg.replaceAll(key, '[REDACTED]');
      },
    );
    recap = RecapCoordinator(
      engine: recapEngine,
      store: FileRecapStore(library.root),
      supportsLocalizedTitle: recapEngine is CurrentKeyRecapEngine,
      onUsage: recordTextUsage,
    );
    String currentTargetLang() {
      final iface = resolveLocale(
        settings.language == null ? WidgetsBinding.instance.platformDispatcher.locales : [Locale(settings.language!)],
        supportedLocales,
      ).languageCode;
      return resolveTranslationLanguage(settings.translationLanguage, iface);
    }

    queue = SynthesisQueue(engine: synthesis, audio: audio, library: library, settings: settings, clock: playbackClock);
    _screenAwake = screenAwake ?? NativeScreenAwake((error) => library.recordFileFailure('screen_awake', error));
    downloads = FileChapterDownloads(
      queue: queue,
      tariffs: tariffs,
      bookFor: (id) => library.cachedBook(id) ?? (throw StateError('Book is not open: $id')),
      screenAwake: _screenAwake,
      translator: translator,
      translationLanguage: currentTargetLang,
    );
    final quoteAudio = FileQuoteAudioResolver(
      root: library.root,
      audio: audio,
      encoder: audio.encoder,
      engine: synthesis,
      library: library,
      clock: clock,
    );
    this.player = player ?? JustAudioPlayer(beforePlay: () async => await _focus?.activateNarration() ?? false);
    this.samplePlayer =
        samplePlayer ?? JustAudioPlayer(beforePlay: () async => await _focus?.activateSample() ?? false);
    final previewPort = JustAudioPlayer(beforePlay: () async => await _focus?.activateSample() ?? false);
    _quotePreviewPort = previewPort;
    final quotePreview = _PlayerQuotePreview(
      previewPort,
      onStopped: () => _focus?.releaseSampleIfIdle(),
    );
    _quotePreview = quotePreview;
    final sampler = FileVoiceSampler(queue: queue, player: this.samplePlayer);
    final narration = FileNarrationController(
      library: library,
      queue: queue,
      player: this.player,
      sampler: sampler,
      settings: settings,
      clock: playbackClock,
      downloads: downloads,
      translator: translator,
      recap: recap,
      translationLanguage: currentTargetLang,
      quoteAudio: quoteAudio,
    );
    media = NarrationMediaHandler(
      controller: narration,
      strings: _mediaStrings,
      card: () => narration.bookId == null ? null : _mediaCard(),
      lifecycle: mediaLifecycle ?? AndroidMediaServiceLifecycle(),
    );
    settings.addListener(media.publish);
    _notificationPrompt = NotificationPrompt(
      controller: narration,
      settings: settings,
      request: requestNotifications ?? AndroidNotificationPermission.request,
      failed: (error) => library.recordFileFailure('notification_permission', error),
    );
    services = AppServices(
      library: library,
      settings: settings,
      narration: narration,
      downloads: downloads,
      sampler: sampler,
      audio: audio,
      tariffs: tariffs,
      addBook: _pick,
      onFlush: flush,
      openBook: _open,
      openUrl: (context, url) => unawaited(_openUrl(context, url)),
      spentByMonth: () => spentByMonth(library, (clock ?? DateTime.now)()),
      fakeTts: fakeTts,
      translator: translator,
      recap: recap,
      quoteAudio: quoteAudio,
      quotePreviewPlayer: quotePreview,
      quoteExporter: DelegatingQuoteExporter(
        onExportMp4: ({
          required List<int> cardPngBytes,
          required String audioPath,
          required String outputName,
          required int width,
          required int height,
          required int accentColor,
        }) async {
          final tmpDir = Directory('${library.root.path}/tmp/quotes_card');
          await tmpDir.create(recursive: true);
          final cardFile = File('${tmpDir.path}/card_${DateTime.now().microsecondsSinceEpoch}.png');
          try {
            await cardFile.writeAsBytes(cardPngBytes, flush: true);
            return await AndroidQuoteExporter().exportMp4(
              cardPngPath: cardFile.path,
              audioPath: audioPath,
              outputName: outputName,
              width: width,
              height: height,
              accentColor: accentColor,
            );
          } finally {
            if (await cardFile.exists()) await cardFile.delete();
          }
        },
        onExportOggOpus: ({required String audioPath, required String outputName}) =>
            AndroidQuoteExporter().exportOggOpus(audioPath: audioPath, outputName: outputName),
        onExportPng: ({required List<int> cardPngBytes, required String outputName}) =>
            AndroidQuoteExporter().exportPng(cardPngBytes: cardPngBytes, outputName: outputName),
        onShareFile: ({required String path, required String mimeType, String subject = ''}) =>
            AndroidQuoteExporter().shareFile(path: path, mimeType: mimeType, subject: subject),
        onShareText: ({required String text, String subject = ''}) =>
            AndroidQuoteExporter().shareText(text: text, subject: subject),
      ),
      translationLanguage: currentTargetLang,
      themePreviews: {
        for (final c in ThemeChoice.values)
          c: (
            bg: paletteFor(c, Brightness.light).bg,
            ink: paletteFor(c, Brightness.light).ink,
            line: paletteFor(c, Brightness.light).line,
          ),
      },
    );
  }

  MediaStrings _mediaStrings() {
    final preferred = settings.language;
    final locale = resolveLocale(
      preferred == null ? WidgetsBinding.instance.platformDispatcher.locales : [Locale(preferred)],
      supportedLocales,
    );
    final l = lookupAppLocalizations(locale);
    return MediaStrings(
      channel: l.mediaChannel,
      preparing: l.preparing,
      waiting: l.waiting,
      paused: l.pause,
      ended: l.endOfBook,
      play: l.listen,
      pause: l.pause,
      previous: l.mediaPrevious,
      next: l.mediaNext,
    );
  }

  MediaCard? _mediaCard() {
    final id = media.controller.bookId;
    if (id == null) return null;
    final entry = library.entry(id);
    final book = library.cachedBook(id);
    final block = media.controller.block;
    return MediaCard(
      id: id,
      title: entry.title,
      chapter: book?.id == id && block != null ? chapterLabel(book!, book.chapterOf(block)) : entry.chapterTitle ?? '',
      art: _art,
    );
  }

  /// Called by main before runApp. Tests substitute the ports without starting Android.
  Future<void> connectMedia() async {
    await AudioService.init(
      builder: () => media,
      config: AudioServiceConfig(
        androidNotificationChannelId: 'audiobook_reader.playback',
        androidNotificationChannelName: _mediaStrings().channel,
        androidStopForegroundOnPause: false,
        androidNotificationIcon: 'drawable/ic_stat_book',
        preloadArtwork: false,
      ),
    );
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.speech());
    _focus = NarrationAudioFocus(
      controller: services.narration,
      sampler: services.sampler,
      session: SystemAudioFocusSession(session),
      media: media,
      onInterruptExternal: () => unawaited(_quotePreview.stop()),
      isExternalPlaying: () => _quotePreview.isPlaying,
      failed: (error, stack) {
        services.narration.pause();
        library.recordFileFailure(_mediaStrings().channel, error);
      },
    );
  }

  Future<void> _openUrl(BuildContext context, String url) async {
    try {
      await AndroidExternalLinks.open(url);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Future<void> disposePlayback() async {
    settings.removeListener(media.publish);
    media.dispose();
    _notificationPrompt.dispose();
    await _focus?.dispose();
    services.narration.dispose();
    services.sampler.dispose();
    services.downloads.dispose();
    translator.dispose();
    if (_screenAwake case final NativeScreenAwake native) await native.flush();
    queue.dispose();
    queue.invalidateAll();
    await queue.drain();
    await _quotePreview.dispose();
    for (final p in [player, samplePlayer, _quotePreviewPort]) {
      if (p is JustAudioPlayer) await p.dispose();
    }
    services.audio.dispose();
    _transport?.close();
  }

  @override
  void attach(GlobalKey<NavigatorState> navigator) {
    _navigator = navigator;
    // A single subscription, independent of navigation between shelf, reading and settings.
    _subscription ??= incoming.incomingFiles.listen((file) {
      unawaited(_enqueueImport(file, open: true));
    }, onError: (Object error) => _failure(error));
  }

  @override
  void detach() {
    _opening++;
    unawaited(_subscription?.cancel());
    _subscription = null;
    _navigator = null;
  }

  @override
  void setForeground(bool foreground) => downloads.setForeground(foreground);

  void _failure(Object error, [String? name]) {
    _opening++;
    final context = _navigator?.currentContext;
    final fallbackName = context == null ? '' : context.l10n.addBook;
    if (error is PlatformException && error.code == 'file_too_large') {
      final details = error.details;
      final fileName = name ?? (details is String && details.isNotEmpty ? details : null);
      final mapped = BookParseException(ParseFailure.unsupported, error.message ?? 'File exceeds 256 MiB limit');
      library.recordFileFailure(fileName ?? fallbackName, mapped);
    } else {
      library.recordFileFailure(name ?? fallbackName, error);
    }
    // A failure is visible on the shelf even if the file arrived on top of an open book.
    unawaited(_returnToShelf());
  }

  Future<void> _enqueueImport(IncomingFile file, {required bool open}) =>
      _imports = _imports.then((_) => _import(file, open: open));

  Future<void> _returnToShelf() {
    final closing = <Future<void>>[_shelfReady];
    _navigator?.currentState?.popUntil((route) {
      if (route.isFirst) return true;
      if (route is TransitionRoute<dynamic>) {
        closing.add(route.completed.then((_) {}));
      }
      return false;
    });
    // Disposing the previous reading screen restores the system bars. The new reading
    // starts its own lifecycle only after this transition completes.
    return _shelfReady = Future.wait(closing).then((_) {});
  }

  Future<void> _pick(BuildContext context) async {
    if (_picking) return;
    _picking = true;
    try {
      final file = await incoming.pickFile();
      if (file != null) unawaited(_enqueueImport(file, open: false));
    } catch (error) {
      _failure(error);
    } finally {
      _picking = false;
    }
  }

  Future<void> _import(IncomingFile incomingFile, {required bool open}) async {
    final file = File(incomingFile.path);
    ShelfEntry? entry;
    final existing = library.shelf.map((e) => e.id).toSet();
    try {
      try {
        entry = await library.addFile(incomingFile.path, incomingFile.name);
      } finally {
        // The copy belongs to the receiver: also after a failure and after a duplicate is detected.
        if (await file.exists()) await file.delete();
      }
      if (entry == null) {
        await _returnToShelf();
      } else {
        translator.restoreBook(entry.id);
        recap.restoreBook(entry.id);
        if (open || existing.contains(entry.id)) {
          await _open(entry);
        }
      }
    } catch (error) {
      _failure(error, incomingFile.name);
    }
  }

  Future<void> _open(ShelfEntry entry) async {
    final opening = ++_opening;
    // The previous screen stays until loading finishes; an empty ReaderScreen is never created.
    final book = await library.loadBook(entry.id);
    if (opening != _opening) return;
    await _returnToShelf();
    if (opening != _opening) return;
    final navigator = _navigator?.currentState;
    if (navigator == null) return;
    // The cover is ready before "Listen" is pressed: starting the service does not wait for the PNG to render.
    _art = await notificationArtwork(
      library.root,
      entry,
      paletteFor(settings.theme, WidgetsBinding.instance.platformDispatcher.platformBrightness),
    );
    if (opening != _opening) return;
    library.markOpened(entry.id);
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ReaderScreen(services: services, book: book),
        ),
      ),
    );
  }

  Future<void> flush() => _flushing ??= _flush().whenComplete(() => _flushing = null);

  Future<void> _flush() async {
    try {
      await library.flush();
    } catch (error) {
      library.recordFileFailure('state.json / settings.json', error);
    }
  }
}

class _PlayerQuotePreview implements QuotePreviewPlayer {
  _PlayerQuotePreview(this._player, {this.onStopped}) {
    _sub = _player.events.listen((e) {
      if (e.generation != _generation) return;
      if (e.kind == PlayerEventKind.drained ||
          e.kind == PlayerEventKind.interrupted ||
          e.kind == PlayerEventKind.failed) {
        _playing = false;
        onStopped?.call();
      }
    });
  }

  final PlayerPort _player;
  final VoidCallback? onStopped;
  late final StreamSubscription<PlayerEvent> _sub;
  int _generation = 0;
  bool _playing = false;

  bool get isPlaying => _playing;

  @override
  Stream<({bool playing, Duration position, Duration duration, bool failed})> get events =>
      _player.events.where((e) => e.generation == _generation).map(
        (e) => (
          playing: e.kind == PlayerEventKind.started || e.kind == PlayerEventKind.progress,
          position: _player.position,
          duration: e.item?.duration ?? _player.current?.duration ?? Duration.zero,
          failed: e.kind == PlayerEventKind.failed,
        ),
      );

  @override
  Future<Duration> playFile(String path, {Duration? fallbackDuration}) async {
    final opGen = ++_generation;
    final file = File(path);
    final measured = await _player.duration(file);
    if (opGen != _generation) return Duration.zero;
    final total = measured > Duration.zero ? measured : (fallbackDuration ?? Duration.zero);
    _playing = true;
    _player.clear(opGen);
    _player.append(PlayerItem(file: file, segment: 0, duration: total));
    _player.play();
    return total;
  }

  @override
  Future<void> stop() async {
    _generation++;
    _playing = false;
    _player.clear(_generation);
    onStopped?.call();
  }

  Future<void> dispose() => _sub.cancel();
}
