import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';

import 'narration.dart';
import 'voice_sample.dart';

class MediaStrings {
  const MediaStrings({
    required this.channel,
    required this.preparing,
    required this.waiting,
    required this.paused,
    required this.ended,
    required this.play,
    required this.pause,
    required this.previous,
    required this.next,
  });
  final String channel, preparing, waiting, paused, ended, play, pause, previous, next;
}

/// A pause keeps the foreground. On idle/stopped the handler explicitly clears it
/// through the Android bridge: a bare stopSelf in audio_service is not enough when a client is bound.
class NarrationMediaState {
  const NarrationMediaState(this.session, this.foreground, this.playing, this.processing, this.message);
  final bool session, foreground, playing;
  final AudioProcessingState processing;
  final String? message;
}

NarrationMediaState mediaStateFor(NarrationState state, MediaStrings strings, {StopReason? reason, String? error}) =>
    switch (state) {
      NarrationState.idle => const NarrationMediaState(false, false, false, AudioProcessingState.idle, null),
      NarrationState.preparing => NarrationMediaState(
        true,
        true,
        true,
        AudioProcessingState.loading,
        strings.preparing,
      ),
      NarrationState.playing => const NarrationMediaState(true, true, true, AudioProcessingState.ready, null),
      NarrationState.waiting => NarrationMediaState(true, true, true, AudioProcessingState.buffering, strings.waiting),
      NarrationState.paused => NarrationMediaState(true, true, false, AudioProcessingState.ready, strings.paused),
      NarrationState.stopped => NarrationMediaState(
        false,
        false,
        false,
        AudioProcessingState.idle,
        reason == StopReason.error ? error : strings.ended,
      ),
    };

class MediaCard {
  const MediaCard({required this.id, required this.title, required this.chapter, this.art});
  final String id, title, chapter;
  final Uri? art;
}

/// The Android service port: confirms the foreground before focus and clears it on completion.
abstract interface class MediaServiceLifecycle {
  Future<void> awaitForeground();
  Future<void> stopForeground();
}

/// System commands go to the same controller as screen commands.
class NarrationMediaHandler extends BaseAudioHandler {
  NarrationMediaHandler({
    required this.controller,
    required this.strings,
    required this.card,
    required this.lifecycle,
  }) {
    controller.addListener(publish);
    publish();
  }
  final NarrationController controller;
  final MediaStrings Function() strings;
  final MediaCard? Function() card;
  final MediaServiceLifecycle lifecycle;
  bool _disposed = false;
  Object? _mediaKey, _stateKey;
  Future<void>? _stopping;

  void publish() {
    if (_disposed || _stopping != null) return;
    final text = strings();
    final state = mediaStateFor(
      controller.state,
      text,
      reason: controller.stopReason,
      error: controller.error?.googleMessage,
    );
    final book = card();
    final art = book?.art;
    final isLocalArt = art != null && art.scheme == 'file';
    final item = !state.session || book == null
        ? null
        : MediaItem(
            id: book.id,
            title: book.title,
            artist: book.chapter,
            // Pass local covers only via audio_service's artCacheFile extra so
            // Android SystemUI does not try to open a private file:// URI across
            // processes (FileNotFoundException / ENOENT).
            artUri: isLocalArt ? null : art,
            displayTitle: book.title,
            displaySubtitle: book.chapter,
            displayDescription: state.message,
            extras: isLocalArt ? <String, dynamic>{'artCacheFile': art.toFilePath()} : null,
            // No duration: the card controls segments, not seconds.
          );
    // The package compares MediaItem only by id; the chapter and status of one book
    // must update the card too. Key on book.art rather than item.artUri because
    // local file:// covers omit artUri.
    final mediaKey = item == null ? null : (item.id, item.title, item.artist, art, item.displayDescription);
    if (_mediaKey != mediaKey) {
      _mediaKey = mediaKey;
      mediaItem.add(item);
    }
    final stateKey = (
      controller.state,
      controller.stopReason,
      state.message,
      controller.speed,
      text.play,
      text.pause,
      text.previous,
      text.next,
    );
    if (_stateKey == stateKey) return;
    _stateKey = stateKey;
    final controls = !state.session
        ? <MediaControl>[]
        : [
            MediaControl(
              androidIcon: 'drawable/audio_service_skip_previous',
              label: text.previous,
              action: MediaAction.skipToPrevious,
            ),
            if (state.playing)
              MediaControl(androidIcon: 'drawable/audio_service_pause', label: text.pause, action: MediaAction.pause)
            else
              MediaControl(
                androidIcon: 'drawable/audio_service_play_arrow',
                label: text.play,
                action: MediaAction.play,
              ),
            MediaControl(
              androidIcon: 'drawable/audio_service_skip_next',
              label: text.next,
              action: MediaAction.skipToNext,
            ),
          ];
    final ending = !state.session && playbackState.value.processingState != AudioProcessingState.idle;
    playbackState.add(
      PlaybackState(
        processingState: state.processing,
        playing: state.playing,
        controls: controls,
        androidCompactActionIndices: List.generate(controls.length, (i) => i),
        systemActions: const {},
        speed: controller.speed,
      ),
    );
    if (ending) {
      // The bridge waits for native idle. A new start is published only after the foreground
      // is cleared, otherwise a late completion could clear the already new service.
      _stopping = lifecycle.stopForeground().whenComplete(() {
        _stopping = null;
        publish();
      });
      unawaited(_stopping);
    }
  }

  Future<void> readyForFocus() async {
    await _stopping;
    if (!controller.isActive || controller.state == NarrationState.paused) {
      return;
    }
    await lifecycle.awaitForeground();
  }

  @override
  Future<void> play() async => controller.resume();
  @override
  Future<void> pause() async => controller.pause();
  @override
  Future<void> skipToNext() async {
    if (controller.isActive) controller.next();
  }

  @override
  Future<void> skipToPrevious() async {
    if (controller.isActive) controller.previous();
  }

  @override
  Future<void> stop() async {
    controller.close();
    await _stopping;
  }

  @override
  Future<void> onTaskRemoved() async {
    // Swiping the window away neither closes the book nor stops the service.
  }
  @override
  Future<void> onNotificationDeleted() async {
    if (!controller.isActive) controller.close();
  }

  void dispose() {
    _disposed = true;
    controller.removeListener(publish);
  }
}

/// Audio focus belongs to listening also during preparation and waiting,
/// so a call before the first file clears the intent to play as well.
abstract interface class AudioFocusSession {
  Stream<AudioInterruptionEvent> get interruptions;
  Stream<void> get noisy;
  Future<bool> setActive(bool active);
}

class SystemAudioFocusSession implements AudioFocusSession {
  SystemAudioFocusSession(this.session);
  final AudioSession session;
  @override
  Stream<AudioInterruptionEvent> get interruptions => session.interruptionEventStream;
  @override
  Stream<void> get noisy => session.becomingNoisyEventStream;
  @override
  Future<bool> setActive(bool active) => session.setActive(active);
}

class NarrationAudioFocus {
  NarrationAudioFocus({
    required this.controller,
    required this.sampler,
    required this.session,
    required this.media,
    required this.failed,
    this.onInterruptExternal,
    this.isExternalPlaying,
  }) {
    _interruptions = session.interruptions.listen((event) {
      if (event.begin) _pause();
    });
    _noisy = session.noisy.listen((_) => _pause());
    controller.addListener(_changed);
    sampler.addListener(_sampleChanged);
  }
  final NarrationController controller;
  final VoiceSampler sampler;
  final AudioFocusSession session;
  final NarrationMediaHandler media;
  final void Function(Object, StackTrace) failed;
  final void Function()? onInterruptExternal;
  final bool Function()? isExternalPlaying;
  late final StreamSubscription<AudioInterruptionEvent> _interruptions;
  late final StreamSubscription<void> _noisy;
  Future<bool>? _activation;
  Future<void> _operations = Future.value();
  int? _activationRevision;
  bool _active = false, _disposed = false;
  int _revision = 0;

  Future<bool> _setActive(bool active, {int? revision}) {
    final result = _operations.then<bool>((_) async {
      if (revision != null && revision != _revision) return false;
      return session.setActive(active);
    });
    // The caller gets the error; the next command does not get stuck on it.
    _operations = result.then<void>((_) {}, onError: (Object error, StackTrace stack) {});
    return result;
  }

  void _release() {
    unawaited(
      _setActive(false).catchError((Object error, StackTrace stack) {
        failed(error, stack);
        return false;
      }),
    );
  }

  void _sampleChanged() {
    if ((sampler.state == SampleState.idle || sampler.state == SampleState.failed) &&
        !(isExternalPlaying?.call() ?? false) &&
        (!controller.isActive || controller.state == NarrationState.paused)) {
      _release();
    }
  }

  void _pause() {
    _revision++;
    _active = false;
    controller.pause();
    sampler.stop();
    onInterruptExternal?.call();
  }

  void _changed() {
    if (_disposed) return;
    if (controller.isActive && controller.state != NarrationState.paused) {
      final revision = _revision;
      unawaited(
        activateNarration().catchError((Object error, StackTrace stack) {
          if (revision == _revision) failed(error, stack);
          return false;
        }),
      );
    } else {
      _revision++;
      _active = false;
      if (sampler.state != SampleState.playing && !(isExternalPlaying?.call() ?? false)) _release();
    }
  }

  Future<bool> activateNarration() {
    if (_active) return Future.value(true);
    if (_activationRevision == _revision && _activation != null) return _activation!;
    _activationRevision = _revision;
    return _activation = _activate(_revision);
  }

  Future<bool> _activate(int revision) async {
    await media.readyForFocus();
    if (_disposed || revision != _revision || !controller.isActive || controller.state == NarrationState.paused) {
      return false;
    }
    final allowed = await _setActive(true, revision: revision);
    if (_disposed || revision != _revision) return false;
    _active = allowed;
    if (!allowed) controller.pause();
    return allowed;
  }

  Future<bool> activateSample() => _setActive(true);

  void releaseSampleIfIdle() {
    if (_disposed) return;
    if (sampler.state != SampleState.playing &&
        !(isExternalPlaying?.call() ?? false) &&
        (!controller.isActive || controller.state == NarrationState.paused)) {
      _release();
    }
  }
  Future<void> dispose() async {
    _disposed = true;
    _revision++;
    controller.removeListener(_changed);
    sampler.removeListener(_sampleChanged);
    await _interruptions.cancel();
    await _noisy.cancel();
    await _setActive(false);
  }
}
