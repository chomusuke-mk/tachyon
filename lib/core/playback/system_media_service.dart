import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_session/media_session.dart';
import 'package:tachyon/core/lifecycle/app_lifecycle_controller.dart';
import 'package:tachyon/core/lifecycle/app_lifecycle_mode.dart';
import 'package:tachyon/core/logging/app_logger.dart';
import 'package:tachyon/core/playback/domain/radio_station.dart';
import 'package:tachyon/core/playback/external_open_coordinator.dart';
import 'package:tachyon/core/playback/playback_controller.dart';
import 'package:tachyon/core/storage/persistent_binary_storage.dart';
import 'package:tachyon/core/store/domain/track.dart';
import 'package:tachyon/core/store/library_store.dart';
import 'package:tachyon/features/playlists/presentation/controllers/playlists_controller.dart';

/// Central coordinator bridging Tachyon's [PlaybackController], favorites store,
/// lifecycle controller, and logger to the unified cross-platform [MediaSession]
/// plugin (Android Media3, iOS/macOS Now Playing, Linux MPRIS2, Windows SMTC,
/// and Web MediaSession API).
class SystemMediaService {
  static const _log = ScopedLogger('SystemMedia');

  /// Default seek jump duration used for seek forward/backward OS controls.
  static const Duration defaultSeekJumpDuration = Duration(seconds: 10);

  /// Default notification button layout: `[like, prev, pause/play, next, loop]`.
  static const List<MediaAction> defaultNotificationActions = <MediaAction>[
    MediaAction.toggleLike,
    MediaAction.skipToPrevious,
    MediaAction.play,
    MediaAction.pause,
    MediaAction.skipToNext,
    MediaAction.setRepeatMode,
  ];

  final PlaybackController _playbackController;
  final AppLifecycleController? _lifecycleController;
  final LibraryStore? _libraryStore;
  final PlaylistsController? _playlistsController;
  final ExternalOpenCoordinator? _externalOpenCoordinator;
  final MediaSession<AudioPlayable> _session;
  final MediaSessionLogCallback _logForwarder;

  bool _isDisposed = false;
  bool _hasAudioFocus = false;
  bool _pausedByTransientInterruption = false;
  bool _isSessionStopped = false;
  String? _stoppedPlayableKey;
  double? _preDuckVolume;

  bool _fullSyncPending = false;
  bool _positionSyncPending = false;
  Future<void>? _syncInFlight;

  String? _pendingWebCoverKey;
  String? _resolvedWebCoverKey;
  MediaArtwork? _resolvedWebCoverArtwork;

  SystemMediaService._(
    this._playbackController,
    this._lifecycleController,
    this._libraryStore,
    this._playlistsController,
    this._externalOpenCoordinator,
    this._session,
    this._logForwarder,
  );

  /// Underlying [MediaSession] instance typed with [AudioPlayable].
  MediaSession<AudioPlayable> get session => _session;

  /// Maps [AppLogger] [LogLevel] values to [MediaSessionLogLevel].
  static MediaSessionLogLevel mapToMediaSessionLevel(LogLevel level) {
    return switch (level) {
      LogLevel.verbose => MediaSessionLogLevel.verbose,
      LogLevel.debug => MediaSessionLogLevel.debug,
      LogLevel.info => MediaSessionLogLevel.info,
      LogLevel.warning => MediaSessionLogLevel.warning,
      LogLevel.error => MediaSessionLogLevel.error,
      LogLevel.off => MediaSessionLogLevel.none,
    };
  }

  /// Maps [MediaSessionLogLevel] values back to Tachyon [LogLevel].
  static LogLevel mapFromMediaSessionLevel(MediaSessionLogLevel level) {
    return switch (level) {
      MediaSessionLogLevel.verbose => LogLevel.verbose,
      MediaSessionLogLevel.debug => LogLevel.debug,
      MediaSessionLogLevel.info => LogLevel.info,
      MediaSessionLogLevel.warning => LogLevel.warning,
      MediaSessionLogLevel.error => LogLevel.error,
      MediaSessionLogLevel.none => LogLevel.off,
    };
  }

  /// Resolves cover artwork inputs into a platform-neutral [MediaArtwork].
  ///
  /// Prefers in-memory [artworkBytes] when non-empty; otherwise wraps non-empty
  /// [artworkUri] values directly on native platforms or HTTP(S)/`data:`/`blob:`
  /// URIs on web (returning `null` on web for OPFS keys that load asynchronously).
  static MediaArtwork? resolveArtwork({
    String? artworkUri,
    Uint8List? artworkBytes,
  }) {
    if (artworkBytes != null && artworkBytes.isNotEmpty) {
      return MediaArtwork(artworkBytes);
    }
    final clean = artworkUri?.trim();
    if (clean == null || clean.isEmpty) return null;
    if (kIsWeb) {
      final lower = clean.toLowerCase();
      final isDirectWebUri =
          lower.startsWith('http://') ||
          lower.startsWith('https://') ||
          lower.startsWith('data:') ||
          lower.startsWith('blob:');
      if (!isDirectWebUri) return null;
    }
    return MediaArtwork(clean);
  }

  /// Initializes [MediaSession<AudioPlayable>] and attaches reactive listeners
  /// to [playbackController] and optional lifecycle/favorites controllers.
  static Future<SystemMediaService> initialize({
    required PlaybackController playbackController,
    AppLifecycleController? lifecycleController,
    LibraryStore? libraryStore,
    PlaylistsController? playlistsController,
    ExternalOpenCoordinator? externalOpenCoordinator,
    MediaSession<AudioPlayable>? session,
    List<MediaAction>? notificationActions,
    int maxNotificationActions = 5,
  }) async {
    _log.i('Initializing system media service...');
    final activeSession = session ?? MediaSession<AudioPlayable>();

    void logForwarder(MediaSessionLogLevel level, String message) {
      final mapped = mapFromMediaSessionLevel(level);
      if (mapped == LogLevel.off) return;
      AppLogger.log(mapped, 'MediaSession', message);
    }

    late final SystemMediaService service;
    final hasLikeHandler = libraryStore != null || playlistsController != null;

    final delegate = MediaSessionDelegate<AudioPlayable>.callbacks(
      onPlay: (_) => service._handlePlayCommand(),
      onPause: (_) => service._handlePauseCommand(),
      onStop: (_) => service._handleStopCommand(),
      onSkipToNext: (_) => playbackController.next(),
      onSkipToPrevious: (_) => playbackController.previous(),
      onSeek: (position, _) => playbackController.seek(position),
      onSeekForward: (_) => service._seekByOffset(defaultSeekJumpDuration),
      onSeekBackward: (_) => service._seekByOffset(-defaultSeekJumpDuration),
      onToggleLike: hasLikeHandler
          ? (item) => service._handleToggleLike(item?.data)
          : null,
      onSetRepeatMode: _mapAndApplyRepeatMode(playbackController),
      onSetShuffle: (enabled) => playbackController.setShuffle(enabled),
      onSetSpeed: (speed) => playbackController.setRate(speed),
      onInterruption: (event) => service._handleInterruption(event),
      onBecomingNoisy: () => service._handleBecomingNoisy(),
      onShowUiRequested: lifecycleController == null
          ? null
          : () => lifecycleController.restoreFromBackground(),
      onTaskRemoved: () => service._handleTaskRemoved(),
    );

    service = SystemMediaService._(
      playbackController,
      lifecycleController,
      libraryStore,
      playlistsController,
      externalOpenCoordinator,
      activeSession,
      logForwarder,
    );

    MediaSession.onLog = logForwarder;

    final config = MediaSessionConfig(
      androidNotificationChannelId: 'dev.chomusuke.tachyon.playback',
      androidNotificationChannelName: 'Tachyon Music Playback',
      androidNotificationIcon: 'drawable/ic_notification',
      androidStopForegroundOnPause: false,
      androidAutoResizeArtworkPx: 512,
      notificationActions: notificationActions ?? defaultNotificationActions,
      maxNotificationActions: maxNotificationActions,
      linuxMprisBusName: 'org.mpris.MediaPlayer2.dev.chomusuke.tachyon',
      linuxDesktopEntry: 'tachyon',
      linuxNormalizeArtworkSquare: true,
      audioFocus: const AudioFocusConfig(
        category: AudioFocusCategory.music,
        duckBehavior: AudioFocusDuckBehavior.duckOthers,
        autoPauseOnBecomingNoisy: true,
        pauseOthersOnPlay: true,
      ),
      logLevel: mapToMediaSessionLevel(AppLogger.minLevel),
    );

    try {
      await activeSession.initialize(delegate: delegate, config: config);
    } catch (_) {
      if (identical(MediaSession.onLog, logForwarder)) {
        MediaSession.onLog = null;
      }
      rethrow;
    }

    service._attachListeners();
    await service.syncNow();

    _log.i('Initialization complete.');
    return service;
  }

  static Future<void> Function(MediaRepeatMode) _mapAndApplyRepeatMode(
    PlaybackController playbackController,
  ) {
    return (MediaRepeatMode mode) {
      final target = switch (mode) {
        MediaRepeatMode.off => LoopMode.off,
        MediaRepeatMode.one => LoopMode.one,
        MediaRepeatMode.all => LoopMode.all,
      };
      return playbackController.setLoopMode(target);
    };
  }

  void _attachListeners() {
    _playbackController.addListener(_scheduleSync);
    _playbackController.liveMetadataListenable.addListener(_scheduleSync);
    _playbackController.systemPositionListenable.addListener(
      _onSystemPositionChanged,
    );
    _libraryStore?.addListener(_scheduleSync);
    if (_playlistsController != null &&
        !identical(_playlistsController, _libraryStore)) {
      _playlistsController.addListener(_scheduleSync);
    }
  }

  /// Synchronizes current metadata and playback state immediately.
  @visibleForTesting
  Future<void> syncNow() {
    if (_isDisposed || !_session.isInitialized) {
      return Future<void>.value();
    }
    _fullSyncPending = true;
    return _ensureSyncLoop();
  }

  void _scheduleSync() {
    if (_isDisposed || !_session.isInitialized) return;
    _fullSyncPending = true;
    unawaited(_ensureSyncLoop());
  }

  void _onSystemPositionChanged() {
    if (_isDisposed ||
        !_session.isInitialized ||
        _playbackController.currentPlayable == null ||
        _playbackController.isLiveStream) {
      return;
    }
    _positionSyncPending = true;
    unawaited(_ensureSyncLoop());
  }

  Future<void> _ensureSyncLoop() {
    final existing = _syncInFlight;
    if (existing != null) return existing;

    Future<void> drain() async {
      while (!_isDisposed &&
          _session.isInitialized &&
          (_fullSyncPending || _positionSyncPending)) {
        if (_fullSyncPending) {
          _fullSyncPending = false;
          _positionSyncPending = false;
          await _performFullSync();
        } else if (_positionSyncPending) {
          _positionSyncPending = false;
          await _performPositionSync();
        }
      }
    }

    late final Future<void> tracked;
    var completed = false;
    tracked = drain().whenComplete(() {
      completed = true;
      if (identical(_syncInFlight, tracked)) {
        _syncInFlight = null;
      }
      if (!_isDisposed &&
          _session.isInitialized &&
          (_fullSyncPending || _positionSyncPending)) {
        unawaited(_ensureSyncLoop());
      }
    });
    if (!completed) {
      _syncInFlight = tracked;
    }
    return tracked;
  }

  Future<void> _performFullSync() async {
    if (_isDisposed || !_session.isInitialized) return;

    final playable =
        _playbackController.currentPlayable ??
        _playbackController.state.currentPlayable;

    if (playable == null) {
      _isSessionStopped = false;
      _stoppedPlayableKey = null;
      await _abandonAudioFocusIfNeeded();
      if (_isDisposed || !_session.isInitialized) return;
      await _session.updateItem(null);
      if (_isDisposed || !_session.isInitialized) return;
      await _session.updatePlaybackState(_buildPlaybackState(null));
      return;
    }

    if (_playbackController.isPlaying ||
        playable.filePath != _stoppedPlayableKey) {
      _isSessionStopped = false;
      _stoppedPlayableKey = null;
    }

    final item = _buildMediaItem(playable);
    final state = _buildPlaybackState(playable);

    await _session.updateItem(item);
    if (_isDisposed || !_session.isInitialized) return;

    if (state.playing) {
      await _requestAudioFocusIfNeeded();
      if (_isDisposed || !_session.isInitialized) return;
    }

    await _session.updatePlaybackState(state);
    if (_isDisposed || !_session.isInitialized) return;

    if (!state.playing && state.processingState == MediaProcessingState.idle) {
      await _abandonAudioFocusIfNeeded();
    }
  }

  Future<void> _performPositionSync() async {
    if (_isDisposed || !_session.isInitialized) return;
    if (_playbackController.currentPlayable == null ||
        _playbackController.isLiveStream) {
      return;
    }
    var pos = _playbackController.systemPositionListenable.value;
    if (pos.isNegative) pos = Duration.zero;
    await _session.updatePosition(
      pos,
      bufferedPosition: _resolveBufferedPosition(),
    );
  }

  Future<void> _requestAudioFocusIfNeeded() async {
    if (_hasAudioFocus || _isDisposed || !_session.isInitialized) return;
    _hasAudioFocus = true;
    await _session.requestAudioFocus();
  }

  Future<void> _abandonAudioFocusIfNeeded() async {
    if (!_hasAudioFocus || _isDisposed || !_session.isInitialized) return;
    _hasAudioFocus = false;
    await _session.abandonAudioFocus();
  }

  MediaItem<AudioPlayable> _buildMediaItem(AudioPlayable playable) {
    final displayMeta = _playbackController.currentDisplayMetadata;
    final rawId = playable.filePath.trim();
    final safeId = rawId.isNotEmpty
        ? rawId
        : 'playable_${playable.id ?? identityHashCode(playable)}';

    final titleCandidate = (displayMeta?.title ?? playable.title).trim();
    final safeTitle = titleCandidate.isNotEmpty ? titleCandidate : playable.title;

    final artist =
        (displayMeta?.subtitle ?? playable.artistNames.join(', ')).trim();
    final album = (displayMeta?.album ?? playable.albumTitle ?? '').trim();
    final subtitle = artist.isNotEmpty
        ? artist
        : (album.isNotEmpty ? album : null);

    final Duration? effectiveDuration;
    if (playable.isStream) {
      effectiveDuration = null;
    } else if (playable.duration > Duration.zero) {
      effectiveDuration = playable.duration;
    } else if (_playbackController.duration > Duration.zero) {
      effectiveDuration = _playbackController.duration;
    } else {
      effectiveDuration = Duration.zero;
    }

    final artworkUri = (displayMeta?.artworkUri ?? playable.artworkUri)?.trim();
    final artworkBytes = displayMeta?.artworkBytes;
    var artwork = resolveArtwork(
      artworkUri: artworkUri,
      artworkBytes: artworkBytes,
    );

    if (kIsWeb &&
        artwork == null &&
        artworkUri != null &&
        artworkUri.isNotEmpty) {
      final cacheKey = '$safeId|$artworkUri';
      if (_resolvedWebCoverKey == cacheKey && _resolvedWebCoverArtwork != null) {
        artwork = _resolvedWebCoverArtwork;
      } else {
        _scheduleWebArtworkResolve(cacheKey, artworkUri);
      }
    }

    return MediaItem<AudioPlayable>(
      id: safeId,
      title: safeTitle,
      subtitle: subtitle,
      duration: effectiveDuration,
      artwork: artwork,
      data: playable,
    );
  }

  void _scheduleWebArtworkResolve(String cacheKey, String artworkUri) {
    if (_pendingWebCoverKey == cacheKey) return;
    _pendingWebCoverKey = cacheKey;
    unawaited(
      PersistentBinaryStorage.resolveCoverDataUriAsync(artworkUri)
          .then((dataUri) {
            if (_isDisposed ||
                !_session.isInitialized ||
                _pendingWebCoverKey != cacheKey) {
              return;
            }
            final uriText = dataUri?.toString().trim();
            if (uriText == null || uriText.isEmpty) return;
            _resolvedWebCoverKey = cacheKey;
            _resolvedWebCoverArtwork = MediaArtwork(uriText);
            _scheduleSync();
          })
          .catchError((Object _) {}),
    );
  }

  MediaPlaybackState _buildPlaybackState(AudioPlayable? playable) {
    final isPlaying = _playbackController.isPlaying;
    final isBuffering = _playbackController.isBuffering;
    final isLive = playable?.isStream ?? _playbackController.isLiveStream;

    final MediaProcessingState processingState;
    if (playable == null || (_isSessionStopped && !isPlaying)) {
      processingState = MediaProcessingState.idle;
    } else if (isBuffering) {
      processingState = MediaProcessingState.buffering;
    } else if (_playbackController.isCompleted) {
      processingState = MediaProcessingState.completed;
    } else {
      processingState = MediaProcessingState.ready;
    }

    var position =
        _playbackController.lifecycleMode == AppLifecycleMode.active
            ? _playbackController.position
            : _playbackController.systemPositionListenable.value;
    if (position.isNegative) {
      position = Duration.zero;
    }

    final rawRate = _playbackController.rate;
    final speed = (rawRate.isFinite && rawRate > 0.0) ? rawRate : 1.0;

    final repeatMode = switch (_playbackController.loopMode) {
      LoopMode.off => MediaRepeatMode.off,
      LoopMode.one => MediaRepeatMode.one,
      LoopMode.all => MediaRepeatMode.all,
    };

    final shuffleEnabled = _playbackController.isShuffled;
    final canGoNext =
        _playbackController.hasNext || _playbackController.isInfiniteMixEnabled;
    final canGoPrevious = _playbackController.hasPrevious;
    final isLiked = _isPlayableLiked(playable);

    final Set<MediaAction> enabledActions;
    if (playable == null) {
      enabledActions = const <MediaAction>{};
    } else {
      enabledActions = <MediaAction>{
        MediaAction.play,
        MediaAction.pause,
        MediaAction.stop,
        MediaAction.setRepeatMode,
        MediaAction.setShuffle,
        if (canGoNext) MediaAction.skipToNext,
        if (canGoPrevious) MediaAction.skipToPrevious,
        if (_canToggleLike(playable)) MediaAction.toggleLike,
        if (!isLive) ...<MediaAction>{
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.setSpeed,
        },
      };
    }

    return MediaPlaybackState(
      playing: isPlaying,
      processingState: processingState,
      position: position,
      bufferedPosition: _resolveBufferedPosition(),
      speed: speed,
      isLive: isLive,
      isLiked: isLiked,
      repeatMode: repeatMode,
      shuffleEnabled: shuffleEnabled,
      enabledActions: enabledActions,
      canGoNext: canGoNext,
      canGoPrevious: canGoPrevious,
    );
  }

  Duration? _resolveBufferedPosition() {
    final buf = _playbackController.bufferListenable.value;
    if (buf.end <= Duration.zero) return null;
    return buf.end;
  }

  bool _canToggleLike(AudioPlayable playable) {
    if (_libraryStore == null && _playlistsController == null) {
      return false;
    }
    if (playable is Track) {
      return (playable.isPersisted && playable.id != null) ||
          (playable.isEphemeral && _externalOpenCoordinator != null);
    }
    if (playable is RadioStation) {
      return _libraryStore != null;
    }
    return false;
  }

  RadioStation? _findSavedRadioStation(RadioStation radio) {
    final store = _libraryStore;
    if (store == null) return null;
    for (final st in store.radioStations) {
      final matchesId = radio.id != null && st.id == radio.id;
      final matchesUrl = st.streamUrl == radio.streamUrl;
      final matchesUuid =
          st.stationUuid != null &&
          radio.stationUuid != null &&
          st.stationUuid == radio.stationUuid;
      if (matchesId || matchesUrl || matchesUuid) {
        return st;
      }
    }
    return null;
  }

  bool _isPlayableLiked(AudioPlayable? playable) {
    if (playable == null) return false;
    if (playable is Track) {
      final trackId = playable.id;
      if (trackId == null || trackId <= 0) return false;
      return _playlistsController?.isTrackLiked(trackId) ??
          _libraryStore?.isTrackLiked(trackId) ??
          false;
    }
    if (playable is RadioStation) {
      return _findSavedRadioStation(playable)?.isFavorite ?? playable.isFavorite;
    }
    return false;
  }

  Future<void> _handlePlayCommand() async {
    _log.d('OS media command: play');
    _isSessionStopped = false;
    _stoppedPlayableKey = null;
    _pausedByTransientInterruption = false;
    await _restoreDuckedVolumeIfNeeded();
    await _requestAudioFocusIfNeeded();
    await _playbackController.play();
  }

  Future<void> _handlePauseCommand() async {
    _log.d('OS media command: pause');
    _pausedByTransientInterruption = false;
    await _playbackController.pause();
  }

  Future<void> _handleStopCommand() async {
    _log.d('OS media command: stop');
    _pausedByTransientInterruption = false;
    _isSessionStopped = true;
    _stoppedPlayableKey =
        (_playbackController.currentPlayable ??
                _playbackController.state.currentPlayable)
            ?.filePath;
    await _restoreDuckedVolumeIfNeeded();
    await _playbackController.pause();
    await _abandonAudioFocusIfNeeded();
    await syncNow();
  }

  Future<void> _seekByOffset(Duration delta) async {
    final current =
        _playbackController.lifecycleMode == AppLifecycleMode.active
            ? _playbackController.position
            : _playbackController.systemPositionListenable.value;
    var target = current + delta;
    if (target < Duration.zero) {
      target = Duration.zero;
    }
    final playable =
        _playbackController.currentPlayable ??
        _playbackController.state.currentPlayable;
    final total =
        (playable != null &&
                !playable.isStream &&
                playable.duration > Duration.zero)
            ? playable.duration
            : _playbackController.duration;
    if (total > Duration.zero && target > total) {
      target = total;
    }
    _log.d('OS media command: seekOffset -> ${target.inMilliseconds}ms');
    await _playbackController.seek(target);
  }

  Future<void> _handleToggleLike(AudioPlayable? itemData) async {
    final playable =
        itemData ??
        _playbackController.currentPlayable ??
        _playbackController.state.currentPlayable;
    if (playable == null) return;
    _log.d('OS media command: toggleLike("${playable.title}")');

    try {
      if (playable is Track) {
        if (playable.isPersisted && playable.id != null) {
          if (_playlistsController != null) {
            await _playlistsController.toggleLike(playable.id!);
          } else if (_libraryStore != null) {
            await _libraryStore.toggleLikeInStore(playable.id!);
          }
        } else if (playable.isEphemeral && _externalOpenCoordinator != null) {
          await _externalOpenCoordinator.promoteExternalTrackToLibraryAndLike(
            playable,
          );
        }
      } else if (playable is RadioStation && _libraryStore != null) {
        final existing = _findSavedRadioStation(playable);
        if (existing == null || existing.id == null) {
          final saved = await _libraryStore.saveRadioStationInStore(
            playable.copyWith(isFavorite: true),
          );
          if (saved != null && saved.id != null && !saved.isFavorite) {
            await _libraryStore.toggleRadioStationFavoriteInStore(saved.id!);
          }
        } else {
          await _libraryStore.toggleRadioStationFavoriteInStore(existing.id!);
        }
      }
    } catch (e, st) {
      _log.e('Failed toggling like from OS controls', error: e, stackTrace: st);
    }

    await syncNow();
  }

  Future<void> _handleInterruption(MediaInterruptionEvent event) async {
    _log.d('Audio interruption: type=${event.type.name}, begin=${event.begin}');
    switch (event.type) {
      case MediaInterruptionType.duck:
        if (event.begin) {
          if (_preDuckVolume == null) {
            final original = _playbackController.volume;
            _preDuckVolume = original;
            await _playbackController.setVolume(
              (original * 0.25).clamp(0.0, 2.0),
            );
          }
        } else {
          await _restoreDuckedVolumeIfNeeded();
        }
      case MediaInterruptionType.pauseTransient:
        if (event.begin) {
          if (_playbackController.isPlaying) {
            _pausedByTransientInterruption = true;
            await _playbackController.pause();
          }
        } else if (_pausedByTransientInterruption) {
          _pausedByTransientInterruption = false;
          _isSessionStopped = false;
          _stoppedPlayableKey = null;
          await _requestAudioFocusIfNeeded();
          await _playbackController.play();
        }
      case MediaInterruptionType.pausePermanent:
      case MediaInterruptionType.unknown:
        if (event.begin) {
          _pausedByTransientInterruption = false;
          _hasAudioFocus = false;
          await _restoreDuckedVolumeIfNeeded();
          if (_playbackController.isPlaying) {
            await _playbackController.pause();
          }
        }
    }
  }

  Future<void> _handleBecomingNoisy() async {
    _log.d(
      'Audio becoming noisy (isPlaying=${_playbackController.isPlaying}, '
      'pauseOnDeviceChange=${_playbackController.pauseOnDeviceChange})',
    );
    _pausedByTransientInterruption = false;
    if (_playbackController.isPlaying &&
        _playbackController.pauseOnDeviceChange) {
      await _playbackController.pause();
    }
  }

  Future<void> _handleTaskRemoved() async {
    final playing = _playbackController.isPlaying;
    _log.d('onTaskRemoved (isPlaying=$playing)');
    if (!playing) {
      await _handleStopCommand();
      await _lifecycleController?.handleTaskRemoved(isPlaying: false);
    } else {
      await _lifecycleController?.handleTaskRemoved(isPlaying: true);
    }
  }

  Future<void> _restoreDuckedVolumeIfNeeded() async {
    final restoreVolume = _preDuckVolume;
    if (restoreVolume == null) return;
    _preDuckVolume = null;
    await _playbackController.setVolume(restoreVolume);
  }

  /// Detaches controller listeners, restores any ducked gain, and disposes the
  /// underlying [MediaSession].
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _fullSyncPending = false;
    _positionSyncPending = false;

    _playbackController.removeListener(_scheduleSync);
    _playbackController.liveMetadataListenable.removeListener(_scheduleSync);
    _playbackController.systemPositionListenable.removeListener(
      _onSystemPositionChanged,
    );
    _libraryStore?.removeListener(_scheduleSync);
    if (_playlistsController != null &&
        !identical(_playlistsController, _libraryStore)) {
      _playlistsController.removeListener(_scheduleSync);
    }

    final restoreVolume = _preDuckVolume;
    if (restoreVolume != null) {
      _preDuckVolume = null;
      try {
        await _playbackController.setVolume(restoreVolume);
      } catch (_) {}
    }

    if (identical(MediaSession.onLog, _logForwarder)) {
      MediaSession.onLog = null;
    }

    try {
      await _session.dispose();
    } catch (_) {}
  }
}
