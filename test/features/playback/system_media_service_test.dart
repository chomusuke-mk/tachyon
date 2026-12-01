import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_session/media_session.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tachyon/core/database/app_database.dart';
import 'package:tachyon/core/lifecycle/app_lifecycle_controller.dart';
import 'package:tachyon/core/lifecycle/app_lifecycle_mode.dart';
import 'package:tachyon/core/lifecycle/window_control_bridge.dart';
import 'package:tachyon/core/logging/app_logger.dart';
import 'package:tachyon/core/metadata/metadata_utils.dart';
import 'package:tachyon/core/playback/domain/playback_state.dart';
import 'package:tachyon/core/playback/domain/radio_station.dart';
import 'package:tachyon/core/playback/playback_controller.dart';
import 'package:tachyon/core/playback/system_media_service.dart';
import 'package:tachyon/core/store/domain/album.dart';
import 'package:tachyon/core/store/domain/artist.dart';
import 'package:tachyon/core/store/domain/track.dart';
import 'package:tachyon/core/store/library_store.dart';
import 'package:tachyon/features/playlists/presentation/controllers/playlists_controller.dart';
import 'package:tachyon/features/settings/data/settings_repository.dart';

class RecordingMediaSessionPlatform extends MediaSessionPlatform
    with MockPlatformInterfaceMixin {
  MediaSessionConfig? initializedConfig;
  MediaSessionPlatformCallbacks? callbacks;
  final List<MediaItem<Object?>?> updatedItems = <MediaItem<Object?>?>[];
  final List<MediaPlaybackState> updatedStates = <MediaPlaybackState>[];
  final List<bool> isSeekFlags = <bool>[];
  final List<ResolvedNotificationActions?> resolvedActionSnapshots =
      <ResolvedNotificationActions?>[];
  int requestAudioFocusCount = 0;
  int abandonAudioFocusCount = 0;
  int disposeCount = 0;
  bool audioFocusResult = true;

  MediaItem<Object?>? get lastItem =>
      updatedItems.isEmpty ? null : updatedItems.last;

  MediaPlaybackState? get lastState =>
      updatedStates.isEmpty ? null : updatedStates.last;

  ResolvedNotificationActions? get lastResolvedActions =>
      resolvedActionSnapshots.isEmpty ? null : resolvedActionSnapshots.last;

  @override
  Future<void> initialize({
    required MediaSessionConfig config,
    required MediaSessionPlatformCallbacks callbacks,
  }) async {
    initializedConfig = config;
    this.callbacks = callbacks;
  }

  @override
  Future<void> setLogLevel(MediaSessionLogLevel level) async {}

  @override
  Future<void> updateItem(MediaItem<Object?>? item) async {
    updatedItems.add(item);
  }

  @override
  Future<void> updatePlaybackState(
    MediaPlaybackState state, {
    bool isSeek = false,
    ResolvedNotificationActions? resolvedActions,
  }) async {
    updatedStates.add(state);
    isSeekFlags.add(isSeek);
    resolvedActionSnapshots.add(resolvedActions);
  }

  @override
  Future<bool> requestAudioFocus() async {
    requestAudioFocusCount++;
    return audioFocusResult;
  }

  @override
  Future<void> abandonAudioFocus() async {
    abandonAudioFocusCount++;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}

class FakePlaybackController extends PlaybackController {
  FakePlaybackController({
    super.store,
    required super.settingsRepository,
  });

  int playCount = 0;
  int pauseCount = 0;
  int nextCount = 0;
  int previousCount = 0;
  Duration? lastSeekPosition;
  LoopMode? lastSetLoop;
  bool? lastShuffle;
  double? lastSetRate;
  bool fakePauseOnDeviceChange = true;
  ResolvedPlaybackMetadata? overrideDisplayMetadata;

  PlaybackState _fakeState = const PlaybackState.initial();
  final ValueNotifier<Duration> _fakePositionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<Duration> _fakeSystemPositionNotifier =
      ValueNotifier<Duration>(Duration.zero);

  @override
  PlaybackState get state => _fakeState;

  @override
  AudioPlayable? get currentPlayable => _fakeState.currentPlayable;

  @override
  Track? get currentTrack => _fakeState.currentTrack;

  @override
  ResolvedPlaybackMetadata? get currentDisplayMetadata =>
      overrideDisplayMetadata ?? super.currentDisplayMetadata;

  @override
  bool get isPlaying => _fakeState.isPlaying;

  @override
  bool get isBuffering => _fakeState.isBuffering;

  @override
  bool get isCompleted => _fakeState.isCompleted;

  @override
  bool get isLiveStream => _fakeState.isLiveStream;

  @override
  bool get hasNext => _fakeState.hasNext;

  @override
  bool get hasPrevious => _fakeState.hasPrevious;

  @override
  bool get isInfiniteMixEnabled => _fakeState.isInfiniteMixEnabled;

  @override
  Duration get position => _fakeState.position;

  @override
  Duration get duration => _fakeState.duration;

  @override
  ValueNotifier<Duration> get positionNotifier => _fakePositionNotifier;

  @override
  ValueListenable<Duration> get positionListenable => _fakePositionNotifier;

  @override
  ValueListenable<Duration> get systemPositionListenable =>
      _fakeSystemPositionNotifier;

  @override
  bool get isShuffled => _fakeState.isShuffled;

  @override
  LoopMode get loopMode => _fakeState.loopMode;

  @override
  double get rate => _fakeState.rate;

  @override
  double get volume => _fakeState.volume;

  @override
  bool get pauseOnDeviceChange => fakePauseOnDeviceChange;

  void emitPlaybackState(PlaybackState state) {
    _fakeState = state;
    _fakePositionNotifier.value = state.position;
    _fakeSystemPositionNotifier.value = state.position;
    notifyListeners();
  }

  @override
  Future<void> play() async {
    playCount++;
    emitPlaybackState(
      _fakeState.copyWith(isPlaying: true, isCompleted: false),
    );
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
  Future<void> next() async {
    nextCount++;
  }

  @override
  Future<void> previous() async {
    previousCount++;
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
  Future<void> setRate(double rate) async {
    lastSetRate = rate;
    emitPlaybackState(_fakeState.copyWith(rate: rate));
  }

  @override
  Future<void> setVolume(double volume) async {
    emitPlaybackState(_fakeState.copyWith(volume: volume.clamp(0.0, 2.0)));
  }

  @override
  void dispose() {
    _fakePositionNotifier.dispose();
    _fakeSystemPositionNotifier.dispose();
    super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SystemMediaService with MediaSession<AudioPlayable>', () {
    late MediaSessionPlatform previousPlatform;
    late RecordingMediaSessionPlatform fakePlatform;
    late MediaSessionLogCallback? previousOnLog;
    late LogLevel previousMinLevel;
    late LogSink? previousSink;

    late SettingsRepository settingsRepo;
    late FakePlaybackController controller;
    late Directory tempCacheDir;

    setUp(() async {
      previousPlatform = MediaSessionPlatform.instance;
      fakePlatform = RecordingMediaSessionPlatform();
      MediaSessionPlatform.instance = fakePlatform;

      previousOnLog = MediaSession.onLog;
      previousMinLevel = AppLogger.minLevel;
      previousSink = AppLogger.sink;

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      settingsRepo = SettingsRepository(prefs);
      tempCacheDir = await Directory.systemTemp.createTemp(
        'tachyon_system_media_test_',
      );
      MetadataUtils.init(tempCacheDir.path, tempCacheDir.path);
      controller = FakePlaybackController(settingsRepository: settingsRepo);
    });

    tearDown(() async {
      MediaSessionPlatform.instance = previousPlatform;
      MediaSession.onLog = previousOnLog;
      AppLogger.minLevel = previousMinLevel;
      AppLogger.sink = previousSink;
      controller.dispose();
      try {
        if (tempCacheDir.existsSync()) {
          tempCacheDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('configures MediaSession with Tachyon Android/Linux/AudioFocus defaults', () async {
      final service = await SystemMediaService.initialize(
        playbackController: controller,
      );
      addTearDown(service.dispose);

      final cfg = fakePlatform.initializedConfig!;
      expect(
        cfg.androidNotificationChannelId,
        equals('dev.chomusuke.tachyon.playback'),
      );
      expect(
        cfg.androidNotificationChannelName,
        equals('Tachyon Music Playback'),
      );
      expect(cfg.androidNotificationIcon, equals('drawable/ic_notification'));
      expect(cfg.androidStopForegroundOnPause, isFalse);
      expect(cfg.androidAutoResizeArtworkPx, equals(512));
      expect(cfg.maxNotificationActions, equals(5));
      expect(
        cfg.notificationActions,
        equals(SystemMediaService.defaultNotificationActions),
      );
      expect(
        cfg.notificationActions,
        equals(const <MediaAction>[
          MediaAction.toggleLike,
          MediaAction.skipToPrevious,
          MediaAction.play,
          MediaAction.pause,
          MediaAction.skipToNext,
          MediaAction.setRepeatMode,
        ]),
      );
      final resolvedDefaultButtons = MediaNotificationActionResolver.resolve(
        state: const MediaPlaybackState(
          playing: true,
          processingState: MediaProcessingState.ready,
          canGoPrevious: true,
          canGoNext: true,
          enabledActions: <MediaAction>{
            MediaAction.play,
            MediaAction.pause,
            MediaAction.stop,
            MediaAction.seek,
            MediaAction.skipToNext,
            MediaAction.skipToPrevious,
            MediaAction.toggleLike,
            MediaAction.setRepeatMode,
            MediaAction.setShuffle,
            MediaAction.setSpeed,
          },
        ),
        configuredOrder: cfg.notificationActions,
        maxSlots: cfg.maxNotificationActions,
      );
      expect(
        resolvedDefaultButtons.primary,
        equals(const <MediaAction>[
          MediaAction.toggleLike,
          MediaAction.skipToPrevious,
          MediaAction.pause,
          MediaAction.skipToNext,
          MediaAction.setRepeatMode,
        ]),
      );
      expect(resolvedDefaultButtons.overflow, isEmpty);
      expect(
        cfg.linuxMprisBusName,
        equals('org.mpris.MediaPlayer2.dev.chomusuke.tachyon'),
      );
      expect(cfg.linuxDesktopEntry, equals('tachyon'));
      expect(cfg.linuxNormalizeArtworkSquare, isTrue);
      expect(cfg.audioFocus.category, equals(AudioFocusCategory.music));
      expect(
        cfg.audioFocus.duckBehavior,
        equals(AudioFocusDuckBehavior.duckOthers),
      );
      expect(cfg.audioFocus.autoPauseOnBecomingNoisy, isTrue);

      expect(fakePlatform.lastItem, isNull);
      expect(
        fakePlatform.lastState?.processingState,
        equals(MediaProcessingState.idle),
      );
      expect(fakePlatform.lastState?.playing, isFalse);
    });

    test('syncs generic MediaItem<AudioPlayable>, local artwork, in-memory artwork bytes, and live streams', () async {
      final service = await SystemMediaService.initialize(
        playbackController: controller,
      );
      addTearDown(service.dispose);

      final coverFile = File('${tempCacheDir.path}/cover.png');
      await coverFile.writeAsBytes(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);

      final track1 = Track(
        id: 1,
        filePath: '/music/song1.flac',
        title: 'First Light',
        durationMs: 245000,
        fileSize: 2048,
        modifiedAt: 0,
        album: const Album(id: 1, name: 'Dawn'),
        artists: const [Artist(id: 1, name: 'Chomusuke')],
        artworkUri: coverFile.path,
      );
      final track2 = Track(
        id: 2,
        filePath: '/music/song2.mp3',
        title: 'Second Wind',
        durationMs: 180000,
        fileSize: 1024,
        modifiedAt: 0,
      );

      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [track1.toAudioSource(), track2.toAudioSource()],
          isPlaying: true,
          position: const Duration(seconds: 15),
          duration: const Duration(milliseconds: 245000),
          rate: 1.25,
          loopMode: LoopMode.all,
          isShuffled: true,
        ),
      );
      await pumpEventQueue();

      final item = service.session.currentItem;
      expect(item, isNotNull);
      expect(identical(item!.data, track1), isTrue);
      expect(item.id, equals('/music/song1.flac'));
      expect(item.title, equals('First Light'));
      expect(item.subtitle, equals('Chomusuke'));
      expect(item.duration, equals(const Duration(milliseconds: 245000)));
      expect(item.artwork?.uri, equals(coverFile.path));
      expect(fakePlatform.requestAudioFocusCount, equals(1));

      final osState = fakePlatform.lastState!;
      expect(osState.playing, isTrue);
      expect(osState.processingState, equals(MediaProcessingState.ready));
      expect(osState.speed, equals(1.25));
      expect(osState.repeatMode, equals(MediaRepeatMode.all));
      expect(osState.shuffleEnabled, isTrue);
      expect(osState.isLive, isFalse);
      expect(osState.canGoNext, isTrue);
      expect(osState.canGoPrevious, isTrue);
      expect(osState.enabledActions, contains(MediaAction.seek));
      // No store passed => toggleLike auto-filtered out!
      expect(osState.enabledActions, isNot(contains(MediaAction.toggleLike)));

      // Switch to a live radio stream with in-memory artwork bytes.
      final liveBytes = Uint8List.fromList(const <int>[1, 2, 3, 4, 5]);
      final station = RadioStation(
        id: 7,
        name: 'Tachyon FM',
        streamUrl: 'https://radio.example.com/stream',
        genre: 'Electronic',
        country: 'JP',
        createdAt: DateTime(2026),
      );
      controller.overrideDisplayMetadata = ResolvedPlaybackMetadata(
        title: 'Midnight Mix',
        subtitle: 'DJ Live • Tachyon FM',
        album: 'Tachyon FM',
        artworkBytes: liveBytes,
        isFromLiveMetadata: true,
      );
      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [station.toAudioSource()],
          isPlaying: true,
          duration: Duration.zero,
        ),
      );
      await pumpEventQueue();

      final liveItem = fakePlatform.lastItem!;
      expect(liveItem.title, equals('Midnight Mix'));
      expect(liveItem.subtitle, equals('DJ Live • Tachyon FM'));
      expect(liveItem.duration, isNull);
      expect(liveItem.artwork?.isMemory, isTrue);
      expect(liveItem.artwork?.bytes, equals(liveBytes));

      final liveOsState = fakePlatform.lastState!;
      expect(liveOsState.isLive, isTrue);
      expect(liveOsState.enabledActions, isNot(contains(MediaAction.seek)));
      expect(
        liveOsState.enabledActions,
        isNot(contains(MediaAction.seekForward)),
      );
      expect(
        liveOsState.enabledActions,
        isNot(contains(MediaAction.seekBackward)),
      );
    });

    test('dispatches OS transport, clamped seek jumps, repeat/shuffle/speed, stop, and show UI commands', () async {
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
      addTearDown(() {
        lifecycle.dispose();
        bridge.dispose();
      });

      final service = await SystemMediaService.initialize(
        playbackController: controller,
        lifecycleController: lifecycle,
      );
      addTearDown(service.dispose);

      const track = Track(
        id: 10,
        filePath: '/music/test.mp3',
        title: 'Test Track',
        durationMs: 25000,
        fileSize: 512,
        modifiedAt: 0,
      );
      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [track.toAudioSource()],
          isPlaying: false,
          position: const Duration(seconds: 5),
          duration: const Duration(seconds: 25),
        ),
      );
      await pumpEventQueue();

      final cb = fakePlatform.callbacks!;
      cb.onAction(MediaAction.play);
      await pumpEventQueue();
      expect(controller.playCount, equals(1));
      expect(controller.isPlaying, isTrue);

      cb.onAction(MediaAction.seekForward);
      await pumpEventQueue();
      expect(controller.lastSeekPosition, equals(const Duration(seconds: 15)));

      cb.onAction(MediaAction.seekForward);
      await pumpEventQueue();
      // Clamped at track duration (25s).
      expect(controller.lastSeekPosition, equals(const Duration(seconds: 25)));

      cb.onAction(MediaAction.seekBackward);
      await pumpEventQueue();
      expect(controller.lastSeekPosition, equals(const Duration(seconds: 15)));

      cb.onSeek(const Duration(seconds: 2));
      await pumpEventQueue();
      expect(controller.lastSeekPosition, equals(const Duration(seconds: 2)));

      cb.onAction(MediaAction.seekBackward);
      await pumpEventQueue();
      // Clamped at Duration.zero.
      expect(controller.lastSeekPosition, equals(Duration.zero));

      cb.onAction(MediaAction.skipToNext);
      cb.onAction(MediaAction.skipToPrevious);
      cb.onSetRepeatMode(MediaRepeatMode.one);
      cb.onSetShuffle(true);
      cb.onSetSpeed(1.5);
      await pumpEventQueue();

      expect(controller.nextCount, equals(1));
      expect(controller.previousCount, equals(1));
      expect(controller.lastSetLoop, equals(LoopMode.one));
      expect(controller.lastShuffle, isTrue);
      expect(controller.lastSetRate, equals(1.5));

      await lifecycle.enterBackground();
      expect(lifecycle.mode, equals(AppLifecycleMode.background));
      cb.onShowUiRequested();
      await pumpEventQueue();
      expect(lifecycle.mode, equals(AppLifecycleMode.active));

      cb.onAction(MediaAction.stop);
      await pumpEventQueue();
      expect(controller.pauseCount, equals(1));
      expect(controller.isPlaying, isFalse);
      expect(
        fakePlatform.lastState?.processingState,
        equals(MediaProcessingState.idle),
      );
      expect(fakePlatform.abandonAudioFocusCount, greaterThanOrEqualTo(1));
    });

    test('integrates toggleLike and isLiked with LibraryStore and PlaylistsController for tracks and radio stations', () async {
      final db = AppDatabase.inMemory();
      addTearDown(() async => db.close());

      await db.upsertTracks(const [
        ExtractedTrackData(
          filePath: '/music/hearted.flac',
          title: 'Heart Song',
          artistNames: ['Heart Artist'],
          albumName: 'Heart Album',
          genreNames: ['Indie'],
          durationMs: 120000,
          fileSize: 1000,
          modifiedAt: 0,
        ),
      ]);
      final store = LibraryStore(db);
      await store.reloadFromDatabase();
      final trackId = store.tracks.single.id!;
      final playlists = PlaylistsController(store: store);
      addTearDown(() {
        playlists.dispose();
        store.dispose();
      });

      final storeController = FakePlaybackController(
        store: store,
        settingsRepository: settingsRepo,
      );
      addTearDown(storeController.dispose);

      final service = await SystemMediaService.initialize(
        playbackController: storeController,
        libraryStore: store,
        playlistsController: playlists,
      );
      addTearDown(service.dispose);

      final track = store.getTrackById(trackId)!;
      storeController.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [track.toAudioSource()],
          isPlaying: true,
          duration: track.duration,
        ),
      );
      await pumpEventQueue();

      expect(
        fakePlatform.lastState?.enabledActions,
        contains(MediaAction.toggleLike),
      );
      expect(fakePlatform.lastState?.isLiked, isFalse);

      fakePlatform.callbacks!.onAction(MediaAction.toggleLike);
      await pumpEventQueue();
      expect(store.isTrackLiked(trackId), isTrue);
      expect(fakePlatform.lastState?.isLiked, isTrue);

      // UI-initiated toggle syncs back to OS state automatically.
      await playlists.toggleLike(trackId);
      await pumpEventQueue();
      expect(store.isTrackLiked(trackId), isFalse);
      expect(fakePlatform.lastState?.isLiked, isFalse);

      // RadioStation save + favorite toggle from OS notification.
      final radio = RadioStation(
        name: 'Indie Radio',
        streamUrl: 'https://radio.example.com/indie',
        createdAt: DateTime(2026),
      );
      storeController.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [radio.toAudioSource()],
          isPlaying: true,
        ),
      );
      await pumpEventQueue();
      expect(fakePlatform.lastState?.isLiked, isFalse);

      fakePlatform.callbacks!.onAction(MediaAction.toggleLike);
      await pumpEventQueue();
      expect(store.radioStations.single.isFavorite, isTrue);
      expect(fakePlatform.lastState?.isLiked, isTrue);
    });

    test('handles audio focus ducking, transient pause/resume, permanent pause, becoming noisy, and logger bridge', () async {
      final recordedLogs = <LogRecord>[];
      AppLogger.minLevel = LogLevel.verbose;
      AppLogger.sink = recordedLogs.add;

      final service = await SystemMediaService.initialize(
        playbackController: controller,
      );
      addTearDown(service.dispose);

      expect(
        recordedLogs.any(
          (r) =>
              r.tag == 'MediaSession' &&
              r.message.contains('[session] Initialized MediaSession'),
        ),
        isTrue,
      );

      const track = Track(
        id: 1,
        filePath: '/music/focus.mp3',
        title: 'Focus Track',
        durationMs: 100000,
        fileSize: 100,
        modifiedAt: 0,
      );
      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [track.toAudioSource()],
          isPlaying: true,
          volume: 0.8,
          duration: track.duration,
        ),
      );
      await pumpEventQueue();

      final cb = fakePlatform.callbacks!;

      // Duck attenuates volume and restores exact original volume afterwards.
      cb.onInterruption(
        const MediaInterruptionEvent(
          type: MediaInterruptionType.duck,
          begin: true,
        ),
      );
      await pumpEventQueue();
      expect(controller.volume, closeTo(0.2, 1e-6));

      cb.onInterruption(
        const MediaInterruptionEvent(
          type: MediaInterruptionType.duck,
          begin: false,
        ),
      );
      await pumpEventQueue();
      expect(controller.volume, closeTo(0.8, 1e-6));

      // Transient pause remembers playing state and auto-resumes.
      cb.onInterruption(
        const MediaInterruptionEvent(
          type: MediaInterruptionType.pauseTransient,
          begin: true,
        ),
      );
      await pumpEventQueue();
      expect(controller.isPlaying, isFalse);

      cb.onInterruption(
        const MediaInterruptionEvent(
          type: MediaInterruptionType.pauseTransient,
          begin: false,
        ),
      );
      await pumpEventQueue();
      expect(controller.isPlaying, isTrue);

      // Becoming noisy respects pauseOnDeviceChange flag.
      controller.fakePauseOnDeviceChange = false;
      cb.onBecomingNoisy();
      await pumpEventQueue();
      expect(controller.isPlaying, isTrue);

      controller.fakePauseOnDeviceChange = true;
      cb.onBecomingNoisy();
      await pumpEventQueue();
      expect(controller.isPlaying, isFalse);

      // Permanent interruption pauses and never auto-resumes.
      await controller.play();
      await pumpEventQueue();
      cb.onInterruption(
        const MediaInterruptionEvent(
          type: MediaInterruptionType.pausePermanent,
          begin: true,
        ),
      );
      await pumpEventQueue();
      expect(controller.isPlaying, isFalse);
      cb.onInterruption(
        const MediaInterruptionEvent(
          type: MediaInterruptionType.pausePermanent,
          begin: false,
        ),
      );
      await pumpEventQueue();
      expect(controller.isPlaying, isFalse);
    });

    test('coalesces 30 rapid skips cleanly and restores ducked gain on dispose', () async {
      final service = await SystemMediaService.initialize(
        playbackController: controller,
      );

      final queue = List.generate(
        35,
        (i) => Track(
          id: i + 1,
          filePath: '/music/track_$i.mp3',
          title: 'Track $i',
          durationMs: 120000 + i * 1000,
          fileSize: 1000,
          modifiedAt: 0,
        ).toAudioSource(),
      );

      for (var i = 0; i < 30; i++) {
        controller.emitPlaybackState(
          PlaybackState(
            currentIndex: i,
            queue: queue,
            isPlaying: true,
            volume: 0.8,
            duration: const Duration(minutes: 2),
          ),
        );
      }
      await pumpEventQueue();

      expect(fakePlatform.lastItem?.id, equals('/music/track_29.mp3'));
      expect(fakePlatform.lastItem?.title, equals('Track 29'));

      fakePlatform.callbacks!.onInterruption(
        const MediaInterruptionEvent(
          type: MediaInterruptionType.duck,
          begin: true,
        ),
      );
      await pumpEventQueue();
      expect(controller.volume, closeTo(0.2, 1e-6));

      await service.dispose();
      expect(controller.volume, closeTo(0.8, 1e-6));
      expect(fakePlatform.disposeCount, equals(1));
      expect(service.session.isDisposed, isTrue);
    });

    test('handles Android onTaskRemoved differently when paused vs playing', () async {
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
      addTearDown(() {
        lifecycle.dispose();
        bridge.dispose();
      });

      final service = await SystemMediaService.initialize(
        playbackController: controller,
        lifecycleController: lifecycle,
      );
      addTearDown(service.dispose);

      const track = Track(
        id: 20,
        filePath: '/music/task_removed.mp3',
        title: 'Task Track',
        durationMs: 90000,
        fileSize: 500,
        modifiedAt: 0,
      );

      // Paused + task removed -> stops session & enters suspended.
      controller.emitPlaybackState(
        PlaybackState(
          currentIndex: 0,
          queue: [track.toAudioSource()],
          isPlaying: false,
          duration: track.duration,
        ),
      );
      await pumpEventQueue();
      fakePlatform.callbacks!.onTaskRemoved();
      await pumpEventQueue();
      expect(lifecycle.mode, equals(AppLifecycleMode.suspended));
      expect(
        fakePlatform.lastState?.processingState,
        equals(MediaProcessingState.idle),
      );

      // Playing + task removed -> stays playing & enters background.
      await lifecycle.enterActive();
      await controller.play();
      await pumpEventQueue();
      fakePlatform.callbacks!.onTaskRemoved();
      await pumpEventQueue();
      expect(lifecycle.mode, equals(AppLifecycleMode.background));
      expect(controller.isPlaying, isTrue);
      expect(
        fakePlatform.lastState?.processingState,
        equals(MediaProcessingState.ready),
      );
    });
  });
}
