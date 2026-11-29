import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart' as as_lib;
import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tachyon/core/lifecycle/app_lifecycle_controller.dart';
import 'package:tachyon/core/lifecycle/app_lifecycle_mode.dart';
import 'package:tachyon/core/lifecycle/window_control_bridge.dart';
import 'package:tachyon/core/store/domain/artist.dart';
import 'package:tachyon/core/store/domain/track.dart';
import 'package:tachyon/core/playback/domain/playback_state.dart';
import 'package:tachyon/core/playback/playback_controller.dart';
import 'package:tachyon/core/playback/bridges/linux_mpris_bridge.dart';
import 'package:tachyon/core/playback/tachyon_audio_handler.dart';
import 'package:tachyon/features/settings/data/settings_repository.dart';
import 'package:tachyon/core/metadata/metadata_utils.dart';

class FakePlaybackController extends PlaybackController {
  FakePlaybackController({
    required super.settingsRepository,
  });

  int playCount = 0;
  int pauseCount = 0;
  Duration? lastSeekPosition;
  LoopMode? lastSetLoop;
  bool? lastShuffle;
  void Function(bool)? onSetMinimized;

  PlaybackState _fakeState = const PlaybackState.initial();
  final ValueNotifier<Duration> _fakePositionNotifier =
      ValueNotifier<Duration>(Duration.zero);

  @override
  PlaybackState get state => _fakeState;

  @override
  Track? get currentTrack => _fakeState.currentTrack;

  @override
  bool get isPlaying => _fakeState.isPlaying;

  @override
  Duration get position => _fakeState.position;

  @override
  Duration get duration => _fakeState.duration;

  @override
  ValueNotifier<Duration> get positionNotifier => _fakePositionNotifier;

  @override
  ValueListenable<Duration> get positionListenable => _fakePositionNotifier;

  @override
  bool get isShuffled => _fakeState.isShuffled;

  @override
  LoopMode get loopMode => _fakeState.loopMode;

  @override
  double get rate => _fakeState.rate;

  @override
  double get volume => _fakeState.volume;

  void emitPlaybackState(PlaybackState state) {
    _fakeState = state;
    _fakePositionNotifier.value = state.position;
    notifyListeners();
  }

  @override
  Future<void> play() async {
    playCount++;
    emitPlaybackState(_fakeState.copyWith(isPlaying: true));
  }

  @override
  Future<void> pause() async {
    pauseCount++;
    emitPlaybackState(_fakeState.copyWith(isPlaying: false));
  }

  @override
  Future<void> stop() async {
    pauseCount++;
    emitPlaybackState(_fakeState.copyWith(isPlaying: false));
  }

  @override
  Future<void> seek(Duration position) async {
    lastSeekPosition = position;
    emitPlaybackState(_fakeState.copyWith(position: position));
  }

  @override
  Future<void> setLoopMode(LoopMode loop) async {
    lastSetLoop = loop;
    emitPlaybackState(_fakeState.copyWith(loopMode: loop));
  }

  @override
  Future<void> setShuffle(bool shuffle) async {
    lastShuffle = shuffle;
    emitPlaybackState(_fakeState.copyWith(isShuffled: shuffle));
  }

  @override
  void setLifecycleMode(AppLifecycleMode mode) {
    super.setLifecycleMode(mode);
    onSetMinimized?.call(mode != AppLifecycleMode.active);
  }

  @override
  void setMinimized(bool minimized) {
    super.setMinimized(minimized);
    onSetMinimized?.call(minimized);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TachyonAudioHandler & System Media Service Unit Tests', () {
    late SettingsRepository settingsRepo;
    late FakePlaybackController controller;
    late TachyonAudioHandler handler;
    late Directory tempCacheDir;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      settingsRepo = SettingsRepository(prefs);
      tempCacheDir = await Directory.systemTemp.createTemp('tachyon_cover_test');
      MetadataUtils.init(tempCacheDir.path, tempCacheDir.path);

      controller = FakePlaybackController(
        settingsRepository: settingsRepo,
      );

      handler = TachyonAudioHandler(
        playbackController: controller,
      );
    });

    tearDown(() async {
      handler.dispose();
      controller.dispose();
      try {
        if (tempCacheDir.existsSync()) {
          tempCacheDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('Initial mediaItem is null and playbackState is idle', () {
      expect(handler.mediaItem.value, isNull);
      expect(handler.playbackState.value.playing, isFalse);
      expect(
        handler.playbackState.value.processingState,
        equals(as_lib.AudioProcessingState.idle),
      );
    });

    test('Syncs mediaItem and playbackState when current track is updated', () async {
      const artist = Artist(id: 1, name: 'Tachyon Artist');
      const track = Track(
        id: 10,
        filePath: '/music/song.mp3',
        title: 'Song Title',
        durationMs: 240000,
        fileSize: 5000000,
        modifiedAt: 123456789,
        artists: [artist],
      );

      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [
            track.toAudioSource(),
          ],
          isPlaying: true,
          position: const Duration(seconds: 42),
          duration: const Duration(milliseconds: 240000),
          loopMode: LoopMode.all,
          isShuffled: true,
        ),
      );

      // Wait a microtask for controller listener to execute
      await Future<void>.delayed(Duration.zero);

      final item = handler.mediaItem.value;
      expect(item, isNotNull);
      expect(item!.id, equals('/music/song.mp3'));
      expect(item.title, equals('Song Title'));
      expect(item.artist, equals('Tachyon Artist'));
      expect(item.duration, equals(const Duration(milliseconds: 240000)));

      final pbState = handler.playbackState.value;
      expect(pbState.playing, isTrue);
      expect(pbState.processingState, equals(as_lib.AudioProcessingState.ready));
      expect(pbState.updatePosition, equals(const Duration(seconds: 42)));
      expect(pbState.repeatMode, equals(as_lib.AudioServiceRepeatMode.all));
      expect(pbState.shuffleMode, equals(as_lib.AudioServiceShuffleMode.all));
    });

    test('Handler play, pause, seek, and loop calls delegate to controller', () async {
      await handler.play();
      expect(controller.playCount, equals(1));

      await handler.pause();
      expect(controller.pauseCount, equals(1));

      await handler.seek(const Duration(seconds: 90));
      expect(controller.lastSeekPosition, equals(const Duration(seconds: 90)));

      await handler.setRepeatMode(as_lib.AudioServiceRepeatMode.one);
      expect(controller.lastSetLoop, equals(LoopMode.one));
    });

    test('onTaskRemoved stops playback only when not playing', () async {
      // 1. When not playing: onTaskRemoved should call stop
      controller.emitPlaybackState(const PlaybackState(isPlaying: false));
      await Future<void>.delayed(Duration.zero);

      await handler.onTaskRemoved();
      expect(
        handler.playbackState.value.processingState,
        equals(as_lib.AudioProcessingState.idle),
      );

      // 2. When playing: onTaskRemoved preserves playing state for headless mode
      controller.emitPlaybackState(const PlaybackState(isPlaying: true));
      await Future<void>.delayed(Duration.zero);

      await handler.onTaskRemoved();
      // Should remain playing (no stop executed)
      expect(handler.playbackState.value.playing, isTrue);
    });

    test('LinuxMprisBridge accurately maps playback status, volume, and metadata', () async {
      final mpris = LinuxMprisBridge(
        handler: handler,
        playbackController: controller,
      );

      const artist = Artist(id: 1, name: 'MPRIS Artist');
      const track = Track(
        id: 10,
        filePath: '/music/mpris.mp3',
        title: 'MPRIS Song',
        durationMs: 180000,
        fileSize: 3000000,
        modifiedAt: 123456789,
        artists: [artist],
      );

      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [
            track.toAudioSource(),
          ],
          isPlaying: true,
          position: const Duration(seconds: 15),
          duration: const Duration(milliseconds: 180000),
          volume: 0.75,
          loopMode: LoopMode.all,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(mpris.playbackStatus, equals('Playing'));
      expect(mpris.volume, closeTo(0.75, 0.001));
      expect(mpris.loopStatus, equals('Playlist'));
      expect(mpris.metadata, isNotNull);

      await mpris.pause();
      expect(controller.pauseCount, equals(1));
    });

    test('LinuxMprisBridge sanitizes negative ephemeral and null track IDs into valid D-Bus object paths and falls back duration', () async {
      final mpris = LinuxMprisBridge(
        handler: handler,
        playbackController: controller,
      );

      const ephemeralNegOne = Track(
        id: -1,
        filePath: '/tmp/Coméntale_24_.opus',
        title: 'Coméntale',
        durationMs: 0,
        fileSize: 0,
        modifiedAt: 1,
        artists: [Artist(name: 'Akon'), Artist(name: 'Ozuna')],
      );
      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [ephemeralNegOne.toAudioSource()],
          isPlaying: true,
          duration: const Duration(seconds: 205),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      var meta = mpris.metadata.asStringVariantDict();
      var trackPath = meta['mpris:trackid']?.asObjectPath().value;
      expect(trackPath, equals('/org/mpris/MediaPlayer2/Track/e_1'));
      expect(trackPath, isNot(contains('-')));
      expect(() => DBusObjectPath(trackPath!), returnsNormally);
      expect(
        meta['mpris:length']?.asInt64(),
        equals(const Duration(seconds: 205).inMicroseconds),
      );

      const ephemeralNegFortyTwo = Track(
        id: -42,
        filePath: '/tmp/another.opus',
        title: 'Another',
        durationMs: 120000,
        fileSize: 0,
        modifiedAt: 1,
      );
      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [ephemeralNegFortyTwo.toAudioSource()],
          isPlaying: true,
          duration: const Duration(seconds: 120),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      meta = mpris.metadata.asStringVariantDict();
      trackPath = meta['mpris:trackid']?.asObjectPath().value;
      expect(trackPath, equals('/org/mpris/MediaPlayer2/Track/e_42'));
      expect(() => DBusObjectPath(trackPath!), returnsNormally);

      const pendingNullId = Track(
        id: null,
        filePath: '/music/pending.flac',
        title: 'Pending',
        durationMs: 0,
        fileSize: 1000,
        modifiedAt: 1,
        isMetadataPending: true,
      );
      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [pendingNullId.toAudioSource()],
          isPlaying: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      meta = mpris.metadata.asStringVariantDict();
      trackPath = meta['mpris:trackid']?.asObjectPath().value;
      expect(
        trackPath,
        matches(RegExp(r'^/org/mpris/MediaPlayer2/Track/p_\d+$')),
      );
      expect(() => DBusObjectPath(trackPath!), returnsNormally);

      const persistedTrack = Track(
        id: 10,
        filePath: '/music/saved.mp3',
        title: 'Saved',
        durationMs: 90000,
        fileSize: 2000,
        modifiedAt: 1,
      );
      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [persistedTrack.toAudioSource()],
          isPlaying: true,
          duration: const Duration(seconds: 90),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      meta = mpris.metadata.asStringVariantDict();
      trackPath = meta['mpris:trackid']?.asObjectPath().value;
      expect(trackPath, equals('/org/mpris/MediaPlayer2/Track/t_10'));
    });

    test('LinuxMprisBridge emits D-Bus signals for negative-ID ephemeral tracks without DBusClosedException', () async {
      if (!Platform.isLinux) return;

      final uncaughtErrors = <Object>[];
      await runZonedGuarded(
        () async {
          final mpris = LinuxMprisBridge(
            handler: handler,
            playbackController: controller,
            metadataDebounceDuration: const Duration(milliseconds: 20),
            stateCoalesceDuration: const Duration(milliseconds: 5),
          );
          addTearDown(mpris.dispose);

          await mpris.initialize();
          expect(mpris.registeredBusName, isNotNull);

          const ephemeralTrack = Track(
            id: -1,
            filePath: '/tmp/Coméntale_24_.opus',
            title: 'Coméntale',
            durationMs: 0,
            fileSize: 0,
            modifiedAt: 1,
            artists: [Artist(name: 'Akon'), Artist(name: 'Ozuna')],
          );
          controller.emitPlaybackState(
            PlaybackState(
              currentIndex: 0,
              queue: [ephemeralTrack.toAudioSource()],
              isPlaying: true,
              duration: const Duration(seconds: 190),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          await mpris.flushPendingSignalsForTest();

          const secondTrack = Track(
            id: -2,
            filePath: '/tmp/second.opus',
            title: 'Second External',
            durationMs: 180000,
            fileSize: 0,
            modifiedAt: 2,
          );
          controller.emitPlaybackState(
            PlaybackState(
              currentIndex: 0,
              queue: [secondTrack.toAudioSource()],
              isPlaying: true,
              duration: const Duration(seconds: 180),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          await mpris.flushPendingSignalsForTest();

          expect(mpris.emittedSignalCount, greaterThanOrEqualTo(2));
        },
        (error, _) {
          uncaughtErrors.add(error);
        },
      );

      expect(uncaughtErrors, isEmpty);
    });

    test('TachyonMprisObject returns full property maps via getAllProperties', () async {
      final mpris = LinuxMprisBridge(
        handler: handler,
        playbackController: controller,
      );
      final mprisObject = TachyonMprisObject(mpris);

      final rootProps = await mprisObject.getAllProperties('org.mpris.MediaPlayer2');
      expect(rootProps, isA<DBusGetAllPropertiesResponse>());
      final rootMap = (rootProps as DBusGetAllPropertiesResponse).values[0].asStringVariantDict();
      expect(rootMap['Identity']?.asString(), equals('Tachyon'));
      expect(rootMap['DesktopEntry']?.asString(), equals(''));

      final playerProps = await mprisObject.getAllProperties('org.mpris.MediaPlayer2.Player');
      expect(playerProps, isA<DBusGetAllPropertiesResponse>());
      final playerMap = (playerProps as DBusGetAllPropertiesResponse).values[0].asStringVariantDict();
      expect(playerMap['CanPlay']?.asBoolean(), isTrue);
      expect(playerMap['CanControl']?.asBoolean(), isTrue);
      expect(playerMap['PlaybackStatus'], isNotNull);
      expect(playerMap['Metadata'], isNotNull);
    });

    test('AppLifecycleController suspended mode updates modeListenable and notifies playback controller', () async {
      bool? lastMinimizedSentToController;
      controller.onSetMinimized = (minimized) {
        lastMinimizedSentToController = minimized;
      };

      final bridge = WindowControlBridge(
        attachChannelHandler: false,
        isDesktopOverride: false,
      );
      final lifecycle = AppLifecycleController(
        windowBridge: bridge,
        playbackController: controller,
        startTrimmerOnActive: false,
        observeFlutterLifecycle: false,
      );

      expect(lifecycle.mode, equals(AppLifecycleMode.active));

      lifecycle.enterSuspended();
      expect(lifecycle.mode, equals(AppLifecycleMode.suspended));
      expect(lifecycle.modeListenable.value, equals(AppLifecycleMode.suspended));
      expect(lastMinimizedSentToController, isTrue);

      await lifecycle.enterActive();
      expect(lifecycle.mode, equals(AppLifecycleMode.active));
      expect(lifecycle.modeListenable.value, equals(AppLifecycleMode.active));
      expect(lastMinimizedSentToController, isFalse);

      lifecycle.dispose();
      bridge.dispose();
    });
  });
}
