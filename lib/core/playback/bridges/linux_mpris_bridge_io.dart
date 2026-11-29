import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart' as as_lib;
import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:tachyon/core/logging/app_logger.dart';
import 'package:tachyon/core/playback/bridges/linux_mpris_artwork_io.dart';
import 'package:tachyon/core/playback/playback_controller.dart';
import 'package:tachyon/core/playback/tachyon_audio_handler.dart';

/// Clean native MPRIS2 implementation for Linux (GNOME, KDE Plasma, Wayland, playerctl)
/// without third-party log noise or unimplemented stubs.
class LinuxMprisBridge {
  static const _log = ScopedLogger('LinuxMpris');

  /// The audio handler controlled and observed by this bridge.
  final TachyonAudioHandler handler;

  /// The playback controller supplying track metadata and transport state.
  final PlaybackController playbackController;

  /// Debounce window for track metadata transitions so rapid consecutive
  /// skips (e.g., 50+ tracks) coalesce into a single D-Bus signal for the
  /// final destination track without flooding GNOME Shell or GSConnect.
  final Duration metadataDebounceDuration;

  /// Coalesce window for transport state changes within the same frame/tick.
  final Duration stateCoalesceDuration;

  /// Optional callback invoked when an MPRIS client invokes `Raise`.
  final VoidCallback? onRaiseRequested;

  final LinuxMprisArtwork _artworkCache = LinuxMprisArtwork();
  DBusClient? _client;
  TachyonMprisObject? _mprisObject;
  StreamSubscription? _mediaItemSub;
  StreamSubscription? _playbackStateSub;
  Timer? _syncTimer;
  Future<void>? _emitLane;
  bool _isDisposed = false;
  bool _pendingMetadataCheck = false;
  String? _registeredBusName;
  int _emittedSignalCount = 0;

  // Last emitted values on D-Bus to guarantee strict property diffing.
  String? _emittedMetadataSig;
  String? _emittedPlaybackStatus;
  String? _emittedLoopStatus;
  double? _emittedRate;
  bool? _emittedShuffle;
  double? _emittedVolume;

  /// Creates an MPRIS2 D-Bus bridge for [handler] and [playbackController].
  ///
  /// Uses [metadataDebounceDuration] and [stateCoalesceDuration] to batch D-Bus
  /// updates, and invokes [onRaiseRequested] when a client requests `Raise`.
  LinuxMprisBridge({
    required this.handler,
    required this.playbackController,
    this.metadataDebounceDuration = const Duration(milliseconds: 60),
    this.stateCoalesceDuration = const Duration(milliseconds: 12),
    this.onRaiseRequested,
  });

  /// The total number of MPRIS `PropertiesChanged` D-Bus signals emitted.
  @visibleForTesting
  int get emittedSignalCount => _emittedSignalCount;

  /// The D-Bus bus name acquired during [initialize], or `null` if unregistered.
  @visibleForTesting
  String? get registeredBusName => _registeredBusName;

  /// The MPRIS playback status string (`Playing`, `Paused`, or `Stopped`).
  String get playbackStatus {
    final state = handler.playbackState.value;
    if (state.playing) return 'Playing';
    if (state.processingState == as_lib.AudioProcessingState.idle) {
      return 'Stopped';
    }
    return 'Paused';
  }

  /// The MPRIS loop status string (`None`, `Track`, or `Playlist`).
  String get loopStatus {
    return switch (playbackController.state.loopMode) {
      LoopMode.off => 'None',
      LoopMode.one => 'Track',
      LoopMode.all => 'Playlist',
    };
  }

  /// Whether shuffle mode is enabled.
  bool get shuffle => playbackController.state.isShuffled;

  /// The normalized playback volume in the range `0.0` to `1.0`.
  double get volume =>
      playbackController.state.volume.clamp(0.0, 1.0);

  /// The current playback speed multiplier.
  double get rate => playbackController.state.rate;

  /// The current playback position in microseconds.
  int get positionMicros => playbackController.position.inMicroseconds;

  static DBusObjectPath _trackObjectPathForPlayable(AudioPlayable playable) {
    final id = playable.id;
    final String segment;
    if (id != null && id > 0) {
      segment = 't_$id';
    } else if (id != null && id < 0) {
      final absId = id.abs();
      segment = absId > 0 ? 'e_$absId' : 'e_min';
    } else {
      segment = 'p_${playable.filePath.hashCode & 0x7fffffff}';
    }
    return DBusObjectPath('/org/mpris/MediaPlayer2/Track/$segment');
  }

  static DBusObjectPath _trackObjectPathForMediaItemId(String mediaItemId) {
    final hash = mediaItemId.hashCode & 0x7fffffff;
    return DBusObjectPath('/org/mpris/MediaPlayer2/Track/i_$hash');
  }

  Duration _resolvePlayableDuration(AudioPlayable playable) {
    if (playable.isStream) return Duration.zero;
    if (playable.duration > Duration.zero) return playable.duration;
    final liveDuration = playbackController.duration;
    return liveDuration > Duration.zero ? liveDuration : Duration.zero;
  }

  ({String? rawArtworkUri, Uint8List? artworkBytes, String artworkKey})
  _currentArtworkInput() {
    final playable =
        playbackController.currentPlayable ?? playbackController.currentTrack;
    final displayMeta = playbackController.currentDisplayMetadata;
    final candidateUri = (displayMeta?.artworkUri ?? playable?.artworkUri)?.trim();
    final rawUri =
        (candidateUri != null && candidateUri.isNotEmpty) ? candidateUri : null;
    final rawBytes = displayMeta?.artworkBytes;
    final bytes =
        (rawBytes != null && rawBytes.isNotEmpty) ? rawBytes : null;

    if (rawUri != null) {
      return (
        rawArtworkUri: rawUri,
        artworkBytes: bytes,
        artworkKey: LinuxMprisArtwork.keyForUri(rawUri),
      );
    }
    if (bytes != null) {
      return (
        rawArtworkUri: null,
        artworkBytes: bytes,
        artworkKey: LinuxMprisArtwork.keyForBytes(bytes),
      );
    }
    return (rawArtworkUri: null, artworkBytes: null, artworkKey: '');
  }

  String? _resolveCurrentArtUrlSync() {
    final input = _currentArtworkInput();
    if (input.artworkKey.isEmpty) return null;
    final cached = _artworkCache.getCachedUri(input.artworkKey);
    if (cached != null) return cached;
    if (input.rawArtworkUri != null) {
      return TachyonAudioHandler.resolveArtworkUri(
        input.rawArtworkUri,
      )?.toString();
    }
    return null;
  }

  Future<void> _prepareCurrentArtworkIfNeeded() async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final input = _currentArtworkInput();
      if (input.artworkKey.isEmpty ||
          _artworkCache.getCachedUri(input.artworkKey) != null) {
        return;
      }
      if (input.rawArtworkUri != null) {
        await _artworkCache.prepareFromArtworkUri(input.rawArtworkUri!);
      } else if (input.artworkBytes != null) {
        await _artworkCache.prepareFromBytes(input.artworkBytes!);
      }
      if (_currentArtworkInput().artworkKey == input.artworkKey) {
        return;
      }
    }
  }

  String _computeMetadataSignature() {
    final playable =
        playbackController.currentPlayable ?? playbackController.currentTrack;
    if (playable != null) {
      final displayMeta = playbackController.currentDisplayMetadata;
      final title = displayMeta?.title ?? playable.title;
      final artistNames =
          displayMeta?.subtitle ?? playable.artistNames.join(', ');
      final albumName = displayMeta?.album ?? playable.albumTitle ?? '';
      final artKey = _currentArtworkInput().artworkKey;
      final durationMs = _resolvePlayableDuration(playable).inMilliseconds;
      return '${playable.id ?? playable.filePath}|$title|$artistNames|$albumName|$durationMs|$artKey';
    }
    final item = handler.mediaItem.value;
    if (item == null) return '';
    return '${item.id}|${item.title}|${item.artist ?? ''}|${item.album ?? ''}|${item.duration?.inMicroseconds ?? 0}|${item.artUri ?? ''}';
  }

  /// The MPRIS metadata dictionary for the active media item.
  DBusDict get metadata {
    final playable =
        playbackController.currentPlayable ?? playbackController.currentTrack;
    if (playable != null) {
      final displayMeta = playbackController.currentDisplayMetadata;
      final title = displayMeta?.title ?? playable.title;
      final subtitle = displayMeta?.subtitle ?? '';
      final artistList = subtitle.isNotEmpty
          ? [subtitle]
          : playable.artistNames
              .where((n) => n.isNotEmpty)
              .toList(growable: false);
      final albumName = displayMeta?.album ?? playable.albumTitle;
      final artUri = _resolveCurrentArtUrlSync();
      final effectiveDuration = _resolvePlayableDuration(playable);

      return DBusDict.stringVariant({
        'mpris:trackid': _trackObjectPathForPlayable(playable),
        'xesam:title': DBusString(title),
        if (effectiveDuration.inMicroseconds > 0)
          'mpris:length': DBusInt64(effectiveDuration.inMicroseconds),
        'xesam:artist': DBusArray.string(artistList),
        if (albumName != null && albumName.isNotEmpty)
          'xesam:album': DBusString(albumName),
        if (artUri != null && artUri.isNotEmpty)
          'mpris:artUrl': DBusString(artUri),
      });
    }

    final item = handler.mediaItem.value;
    if (item == null) {
      return DBusDict.stringVariant({
        'mpris:trackid': const DBusObjectPath.unchecked(
          '/org/mpris/MediaPlayer2/TrackList/NoTrack',
        ),
        'xesam:title': const DBusString(''),
        'xesam:artist': DBusArray.string(const []),
      });
    }

    final duration = item.duration;
    final artUri = item.artUri?.toString();
    final artist = item.artist;
    final album = item.album;

    return DBusDict.stringVariant({
      'mpris:trackid': _trackObjectPathForMediaItemId(item.id),
      'xesam:title': DBusString(item.title),
      if (duration != null) 'mpris:length': DBusInt64(duration.inMicroseconds),
      'xesam:artist': DBusArray.string(
        artist != null && artist.isNotEmpty ? [artist] : const [],
      ),
      if (album != null && album.isNotEmpty) 'xesam:album': DBusString(album),
      if (artUri != null && artUri.isNotEmpty)
        'mpris:artUrl': DBusString(artUri),
    });
  }

  /// Starts or resumes playback via [handler].
  Future<void> play() => handler.play();

  /// Pauses playback via [handler].
  Future<void> pause() => handler.pause();

  /// Stops playback via [handler].
  Future<void> stop() => handler.stop();

  /// Skips to the next item via [handler].
  Future<void> skipToNext() => handler.skipToNext();

  /// Skips to the previous item via [handler].
  Future<void> skipToPrevious() => handler.skipToPrevious();

  /// Toggles between playing and paused states via [handler].
  Future<void> playPause() async {
    if (handler.playbackState.value.playing) {
      await pause();
    } else {
      await play();
    }
  }

  /// Seeks to [position] via [handler].
  Future<void> seek(Duration position) => handler.seek(position);

  /// Seeks relative to the current position by [offset], clamped at zero.
  Future<void> seekOffset(Duration offset) {
    final current = playbackController.position;
    final target = current + offset;
    return handler.seek(target < Duration.zero ? Duration.zero : target);
  }

  /// Sets the playback volume to [newVolume], clamped between `0.0` and `1.0`.
  Future<void> setVolume(double newVolume) async {
    final targetVol = newVolume.clamp(0.0, 1.0);
    await playbackController.setVolume(targetVol);
    final currentVol = volume;
    if (_emittedVolume != currentVol) {
      _emittedVolume = currentVol;
      _enqueueEmit({'Volume': DBusDouble(currentVol)});
    }
  }

  /// Maps the MPRIS [loopStr] (`Track`, `Playlist`, or `None`) onto [playbackController].
  Future<void> setLoopStatus(String loopStr) async {
    final targetLoop = switch (loopStr) {
      'Track' => LoopMode.one,
      'Playlist' => LoopMode.all,
      _ => LoopMode.off,
    };
    await playbackController.setLoopMode(targetLoop);
    _scheduleSync(isMetadataChange: false);
  }

  /// Updates shuffle state on [playbackController] to match [enabled].
  Future<void> setShuffle(bool enabled) async {
    if (playbackController.state.isShuffled != enabled) {
      await playbackController.toggleShuffle();
    }
    _scheduleSync(isMetadataChange: false);
  }

  /// Sets the playback rate to [newRate], clamped between `0.25` and `4.0`.
  Future<void> setRate(double newRate) async {
    final clamped = newRate.clamp(0.25, 4.0);
    await playbackController.setRate(clamped);
    _scheduleSync(isMetadataChange: false);
  }

  void _scheduleSync({required bool isMetadataChange}) {
    if (_isDisposed || _mprisObject == null) return;
    if (isMetadataChange) {
      _pendingMetadataCheck = true;
      _syncTimer?.cancel();
      _syncTimer = Timer(metadataDebounceDuration, _flushPendingChanges);
    } else {
      // If a metadata debounce timer is already active, let this state update
      // coalesce into the pending metadata emission so track transitions emit
      // a single combined PropertiesChanged signal.
      if (_syncTimer != null && _syncTimer!.isActive) return;
      _syncTimer = Timer(stateCoalesceDuration, _flushPendingChanges);
    }
  }

  void _flushPendingChanges() {
    _syncTimer = null;
    if (_isDisposed || _mprisObject == null) return;

    final changed = <String, DBusValue>{};
    var includeMetadata = false;

    final currentMetaSig = _computeMetadataSignature();
    if (_pendingMetadataCheck || currentMetaSig != _emittedMetadataSig) {
      _pendingMetadataCheck = false;
      if (currentMetaSig != _emittedMetadataSig) {
        _emittedMetadataSig = currentMetaSig;
        includeMetadata = true;
      }
    }

    final currentStatus = playbackStatus;
    if (currentStatus != _emittedPlaybackStatus) {
      _emittedPlaybackStatus = currentStatus;
      changed['PlaybackStatus'] = DBusString(currentStatus);
    }

    final currentLoop = loopStatus;
    if (currentLoop != _emittedLoopStatus) {
      _emittedLoopStatus = currentLoop;
      changed['LoopStatus'] = DBusString(currentLoop);
    }

    final currentRate = rate;
    if (currentRate != _emittedRate) {
      _emittedRate = currentRate;
      changed['Rate'] = DBusDouble(currentRate);
    }

    final currentShuffle = shuffle;
    if (currentShuffle != _emittedShuffle) {
      _emittedShuffle = currentShuffle;
      changed['Shuffle'] = DBusBoolean(currentShuffle);
    }

    final currentVol = volume;
    if (currentVol != _emittedVolume) {
      _emittedVolume = currentVol;
      changed['Volume'] = DBusDouble(currentVol);
    }

    if (changed.isEmpty && !includeMetadata) return;
    _enqueueEmit(changed, includeMetadata: includeMetadata);
  }

  void _enqueueEmit(
    Map<String, DBusValue> changedProperties, {
    bool includeMetadata = false,
  }) {
    final obj = _mprisObject;
    if (_isDisposed ||
        obj == null ||
        (changedProperties.isEmpty && !includeMetadata)) {
      return;
    }
    _emittedSignalCount++;
    final prev = _emitLane;
    Future<void> run() async {
      if (_isDisposed || _mprisObject == null) return;
      try {
        if (includeMetadata) {
          await _prepareCurrentArtworkIfNeeded();
          if (_isDisposed || _mprisObject == null) return;
        }
        final payload = includeMetadata
            ? <String, DBusValue>{
                ...changedProperties,
                'Metadata': metadata,
              }
            : changedProperties;
        _log.vLazy(
          () => 'Emit PropertiesChanged keys=${payload.keys.toList()}',
        );
        await obj.emitPropertiesChanged(
          'org.mpris.MediaPlayer2.Player',
          changedProperties: payload,
        );
      } on DBusClosedException catch (e) {
        _log.w('MPRIS D-Bus connection closed during emit: $e');
      } catch (e) {
        _log.w('Failed to emit MPRIS PropertiesChanged: $e');
      }
    }

    final next = prev == null ? Future<void>.sync(run) : prev.then((_) => run());
    late final Future<void> tail;
    tail = next.whenComplete(() {
      if (identical(_emitLane, tail)) _emitLane = null;
    });
    _emitLane = tail;
  }

  /// Flushes any pending coalesced/debounced D-Bus signals immediately and waits
  /// for the emission lane to drain.
  @visibleForTesting
  Future<void> flushPendingSignalsForTest() async {
    if (_syncTimer?.isActive ?? false) {
      _syncTimer?.cancel();
      _flushPendingChanges();
    }
    if (_emitLane != null) {
      await _emitLane;
    }
  }

  /// Connects to the D-Bus session bus, registers the MPRIS object, and starts syncing state.
  Future<void> initialize() async {
    if (kIsWeb || !Platform.isLinux) return;

    try {
      _isDisposed = false;
      _client = DBusClient.session();
      _mprisObject = TachyonMprisObject(this);

      await _client!.registerObject(_mprisObject!);

      const baseBusName = 'org.mpris.MediaPlayer2.dev.chomusuke.tachyon';
      final reply = await _client!.requestName(
        baseBusName,
        flags: {DBusRequestNameFlag.doNotQueue},
      );

      if (reply == DBusRequestNameReply.primaryOwner ||
          reply == DBusRequestNameReply.alreadyOwner) {
        _registeredBusName = baseBusName;
      } else {
        final instanceBusName = '$baseBusName.instance$pid';
        await _client!.requestName(
          instanceBusName,
          flags: {DBusRequestNameFlag.doNotQueue},
        );
        _registeredBusName = instanceBusName;
      }

      // Seed initial snapshot before attaching listeners so BehaviorSubject's
      // initial replay does not emit redundant startup PropertiesChanged signals.
      _emittedMetadataSig = _computeMetadataSignature();
      _emittedPlaybackStatus = playbackStatus;
      _emittedLoopStatus = loopStatus;
      _emittedRate = rate;
      _emittedShuffle = shuffle;
      _emittedVolume = volume;

      _mediaItemSub = handler.mediaItem.listen((_) {
        _scheduleSync(isMetadataChange: true);
      });

      _playbackStateSub = handler.playbackState.listen((_) {
        _scheduleSync(isMetadataChange: false);
      });

      _log.i(
        'Initialization complete (bus=$_registeredBusName, status=$playbackStatus, volume=$volume)',
      );
    } catch (e, stack) {
      _log.e('Initialization error', error: e, stackTrace: stack);
    }
  }

  /// Cancels subscriptions, unregisters the MPRIS D-Bus object, and closes the bus connection.
  void dispose() {
    _log.d('Disposing MPRIS bridge...');
    _isDisposed = true;
    _syncTimer?.cancel();
    _syncTimer = null;
    _mediaItemSub?.cancel();
    _playbackStateSub?.cancel();
    _artworkCache.clearMemoryCache();

    final client = _client;
    final mprisObj = _mprisObject;
    _mprisObject = null;
    _client = null;

    if (client != null) {
      unawaited(() async {
        if (mprisObj != null) {
          try {
            await client.unregisterObject(mprisObj);
          } catch (_) {}
        }
        try {
          await client.close();
        } catch (_) {}
      }());
    }
  }
}

/// D-Bus object implementing the `org.mpris.MediaPlayer2` and `Player` interfaces.
class TachyonMprisObject extends DBusObject {
  /// The parent [LinuxMprisBridge] handling property reads and method calls.
  final LinuxMprisBridge bridge;

  /// Creates an MPRIS D-Bus object bound to [bridge] at `/org/mpris/MediaPlayer2`.
  TachyonMprisObject(this.bridge)
    : super(const DBusObjectPath.unchecked('/org/mpris/MediaPlayer2'));

  @override
  List<DBusIntrospectInterface> introspect() {
    return [
      DBusIntrospectInterface(
        'org.mpris.MediaPlayer2',
        methods: [DBusIntrospectMethod('Raise'), DBusIntrospectMethod('Quit')],
        properties: [
          DBusIntrospectProperty(
            'CanQuit',
            DBusSignature('b'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'CanRaise',
            DBusSignature('b'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'HasTrackList',
            DBusSignature('b'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'Identity',
            DBusSignature('s'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'DesktopEntry',
            DBusSignature('s'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'SupportedUriSchemes',
            DBusSignature('as'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'SupportedMimeTypes',
            DBusSignature('as'),
            access: DBusPropertyAccess.read,
          ),
        ],
      ),
      DBusIntrospectInterface(
        'org.mpris.MediaPlayer2.Player',
        methods: [
          DBusIntrospectMethod('Next'),
          DBusIntrospectMethod('Previous'),
          DBusIntrospectMethod('Pause'),
          DBusIntrospectMethod('PlayPause'),
          DBusIntrospectMethod('Stop'),
          DBusIntrospectMethod('Play'),
          DBusIntrospectMethod(
            'Seek',
            args: [
              DBusIntrospectArgument(
                DBusSignature('x'),
                DBusArgumentDirection.in_,
                name: 'Offset',
              ),
            ],
          ),
          DBusIntrospectMethod(
            'SetPosition',
            args: [
              DBusIntrospectArgument(
                DBusSignature('o'),
                DBusArgumentDirection.in_,
                name: 'TrackId',
              ),
              DBusIntrospectArgument(
                DBusSignature('x'),
                DBusArgumentDirection.in_,
                name: 'Position',
              ),
            ],
          ),
        ],
        signals: [
          DBusIntrospectSignal(
            'Seeked',
            args: [
              DBusIntrospectArgument(
                DBusSignature('x'),
                DBusArgumentDirection.out,
                name: 'Position',
              ),
            ],
          ),
        ],
        properties: [
          DBusIntrospectProperty(
            'PlaybackStatus',
            DBusSignature('s'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'LoopStatus',
            DBusSignature('s'),
            access: DBusPropertyAccess.readwrite,
          ),
          DBusIntrospectProperty(
            'Rate',
            DBusSignature('d'),
            access: DBusPropertyAccess.readwrite,
          ),
          DBusIntrospectProperty(
            'Shuffle',
            DBusSignature('b'),
            access: DBusPropertyAccess.readwrite,
          ),
          DBusIntrospectProperty(
            'Metadata',
            DBusSignature('a{sv}'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'Volume',
            DBusSignature('d'),
            access: DBusPropertyAccess.readwrite,
          ),
          DBusIntrospectProperty(
            'Position',
            DBusSignature('x'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'MinimumRate',
            DBusSignature('d'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'MaximumRate',
            DBusSignature('d'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'CanGoNext',
            DBusSignature('b'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'CanGoPrevious',
            DBusSignature('b'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'CanPlay',
            DBusSignature('b'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'CanPause',
            DBusSignature('b'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'CanSeek',
            DBusSignature('b'),
            access: DBusPropertyAccess.read,
          ),
          DBusIntrospectProperty(
            'CanControl',
            DBusSignature('b'),
            access: DBusPropertyAccess.read,
          ),
        ],
      ),
    ];
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface == 'org.mpris.MediaPlayer2') {
      if (methodCall.name == 'Raise') {
        LinuxMprisBridge._log.d('MPRIS Raise requested');
        bridge.onRaiseRequested?.call();
        return DBusMethodSuccessResponse([]);
      }
      if (methodCall.name == 'Quit') {
        return DBusMethodSuccessResponse([]);
      }
      return DBusMethodErrorResponse.unknownMethod();
    } else if (methodCall.interface == 'org.mpris.MediaPlayer2.Player') {
      switch (methodCall.name) {
        case 'Next':
          await bridge.skipToNext();
          return DBusMethodSuccessResponse([]);
        case 'Previous':
          await bridge.skipToPrevious();
          return DBusMethodSuccessResponse([]);
        case 'Pause':
          await bridge.pause();
          return DBusMethodSuccessResponse([]);
        case 'PlayPause':
          await bridge.playPause();
          return DBusMethodSuccessResponse([]);
        case 'Stop':
          await bridge.stop();
          return DBusMethodSuccessResponse([]);
        case 'Play':
          await bridge.play();
          return DBusMethodSuccessResponse([]);
        case 'Seek':
          if (methodCall.values.isNotEmpty &&
              methodCall.values[0] is DBusInt64) {
            final offset = (methodCall.values[0] as DBusInt64).value;
            await bridge.seekOffset(Duration(microseconds: offset));
            return DBusMethodSuccessResponse([]);
          }
          return DBusMethodErrorResponse.invalidArgs();
        case 'SetPosition':
          if (methodCall.values.length >= 2 &&
              methodCall.values[1] is DBusInt64) {
            final posMicros = (methodCall.values[1] as DBusInt64).value;
            await bridge.seek(Duration(microseconds: posMicros));
            return DBusMethodSuccessResponse([]);
          }
          return DBusMethodErrorResponse.invalidArgs();
        default:
          return DBusMethodErrorResponse.unknownMethod();
      }
    }
    return DBusMethodErrorResponse.unknownInterface();
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    if (interface == 'org.mpris.MediaPlayer2') {
      final DBusValue? value = switch (name) {
        'CanQuit' => const DBusBoolean(false),
        'CanRaise' => DBusBoolean(bridge.onRaiseRequested != null),
        'HasTrackList' => const DBusBoolean(false),
        'Identity' => const DBusString('Tachyon'),
        'DesktopEntry' => const DBusString(''),
        'SupportedUriSchemes' => DBusArray.string(const []),
        'SupportedMimeTypes' => DBusArray.string(const []),
        _ => null,
      };

      if (value != null) {
        return DBusMethodSuccessResponse([DBusVariant(value)]);
      }
      return DBusMethodErrorResponse.unknownProperty();
    } else if (interface == 'org.mpris.MediaPlayer2.Player') {
      if (name == 'Metadata') {
        await bridge._prepareCurrentArtworkIfNeeded();
      }
      final DBusValue? value = switch (name) {
        'PlaybackStatus' => DBusString(bridge.playbackStatus),
        'LoopStatus' => DBusString(bridge.loopStatus),
        'Rate' => DBusDouble(bridge.rate),
        'Shuffle' => DBusBoolean(bridge.shuffle),
        'Metadata' => bridge.metadata,
        'Volume' => DBusDouble(bridge.volume),
        'Position' => DBusInt64(bridge.positionMicros),
        'MinimumRate' => const DBusDouble(0.25),
        'MaximumRate' => const DBusDouble(4.0),
        'CanGoNext' => const DBusBoolean(true),
        'CanGoPrevious' => const DBusBoolean(true),
        'CanPlay' => const DBusBoolean(true),
        'CanPause' => const DBusBoolean(true),
        'CanSeek' => const DBusBoolean(true),
        'CanControl' => const DBusBoolean(true),
        _ => null,
      };

      if (value != null) {
        return DBusMethodSuccessResponse([DBusVariant(value)]);
      }
      return DBusMethodErrorResponse.unknownProperty();
    }
    return DBusMethodErrorResponse.unknownInterface();
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async {
    if (interface == 'org.mpris.MediaPlayer2') {
      return DBusGetAllPropertiesResponse({
        'CanQuit': const DBusBoolean(false),
        'CanRaise': DBusBoolean(bridge.onRaiseRequested != null),
        'HasTrackList': const DBusBoolean(false),
        'Identity': const DBusString('Tachyon'),
        'DesktopEntry': const DBusString(''),
        'SupportedUriSchemes': DBusArray.string(const []),
        'SupportedMimeTypes': DBusArray.string(const []),
      });
    } else if (interface == 'org.mpris.MediaPlayer2.Player') {
      await bridge._prepareCurrentArtworkIfNeeded();
      return DBusGetAllPropertiesResponse({
        'PlaybackStatus': DBusString(bridge.playbackStatus),
        'LoopStatus': DBusString(bridge.loopStatus),
        'Rate': DBusDouble(bridge.rate),
        'Shuffle': DBusBoolean(bridge.shuffle),
        'Metadata': bridge.metadata,
        'Volume': DBusDouble(bridge.volume),
        'Position': DBusInt64(bridge.positionMicros),
        'MinimumRate': const DBusDouble(0.25),
        'MaximumRate': const DBusDouble(4.0),
        'CanGoNext': const DBusBoolean(true),
        'CanGoPrevious': const DBusBoolean(true),
        'CanPlay': const DBusBoolean(true),
        'CanPause': const DBusBoolean(true),
        'CanSeek': const DBusBoolean(true),
        'CanControl': const DBusBoolean(true),
      });
    }
    return DBusMethodErrorResponse.unknownInterface();
  }

  @override
  Future<DBusMethodResponse> setProperty(
    String interface,
    String name,
    DBusValue value,
  ) async {
    if (interface == 'org.mpris.MediaPlayer2.Player') {
      if (name == 'Volume' && value is DBusDouble) {
        await bridge.setVolume(value.value);
        return DBusMethodSuccessResponse([]);
      } else if (name == 'LoopStatus' && value is DBusString) {
        await bridge.setLoopStatus(value.value);
        return DBusMethodSuccessResponse([]);
      } else if (name == 'Shuffle' && value is DBusBoolean) {
        await bridge.setShuffle(value.value);
        return DBusMethodSuccessResponse([]);
      } else if (name == 'Rate' && value is DBusDouble) {
        await bridge.setRate(value.value);
        return DBusMethodSuccessResponse([]);
      }
      return DBusMethodErrorResponse.propertyReadOnly();
    }
    return DBusMethodErrorResponse.unknownProperty();
  }
}
