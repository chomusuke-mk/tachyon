import 'dart:io' as io;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jsonc/jsonc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:miniaudio_player/miniaudio_player.dart' as ma;
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tachyon/core/database/app_database.dart';
import 'package:tachyon/core/lyrics/lyrics_manager.dart';
import 'package:tachyon/core/metadata/metadata_service.dart';
import 'package:tachyon/core/metadata/metadata_utils.dart';
import 'package:tachyon/core/platform/external_open_bridge.dart';
import 'package:tachyon/core/platform/external_path_resolver.dart';
import 'package:tachyon/core/platform/file_picker_service.dart';
import 'package:tachyon/core/playback/external_open_coordinator.dart';
import 'package:tachyon/core/playback/playback_controller.dart';
import 'package:tachyon/core/store/domain/track.dart';
import 'package:tachyon/core/store/library_store.dart';
import 'package:tachyon/features/library/presentation/controllers/library_controller.dart';
import 'package:tachyon/features/library/presentation/screens/tracks_screen.dart';
import 'package:tachyon/features/locales/data/locale_repository.dart';
import 'package:tachyon/features/locales/presentation/controllers/locale_controller.dart';
import 'package:tachyon/features/playback/presentation/screens/now_playing_screen.dart';
import 'package:tachyon/features/playlists/presentation/controllers/playlists_controller.dart';
import 'package:tachyon/features/settings/data/settings_repository.dart';
import 'package:tachyon/features/settings/presentation/controllers/settings_controller.dart';

final Uint8List _kSamplePngBytes = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

Uint8List _createValidWavBytes({int durationMs = 150}) {
  const sampleRate = 8000;
  const numChannels = 1;
  const bitsPerSample = 16;
  final numSamples = (sampleRate * durationMs) ~/ 1000;
  final dataSize = numSamples * numChannels * (bitsPerSample ~/ 8);
  final fileSize = 36 + dataSize;

  final buffer = ByteData(44 + dataSize);
  buffer.setUint8(0, 0x52);
  buffer.setUint8(1, 0x49);
  buffer.setUint8(2, 0x46);
  buffer.setUint8(3, 0x46);
  buffer.setUint32(4, fileSize, Endian.little);
  buffer.setUint8(8, 0x57);
  buffer.setUint8(9, 0x41);
  buffer.setUint8(10, 0x56);
  buffer.setUint8(11, 0x45);
  buffer.setUint8(12, 0x66);
  buffer.setUint8(13, 0x6D);
  buffer.setUint8(14, 0x74);
  buffer.setUint8(15, 0x20);
  buffer.setUint32(16, 16, Endian.little);
  buffer.setUint16(20, 1, Endian.little);
  buffer.setUint16(22, numChannels, Endian.little);
  buffer.setUint32(24, sampleRate, Endian.little);
  buffer.setUint32(
    28,
    sampleRate * numChannels * (bitsPerSample ~/ 8),
    Endian.little,
  );
  buffer.setUint16(32, numChannels * (bitsPerSample ~/ 8), Endian.little);
  buffer.setUint16(34, bitsPerSample, Endian.little);
  buffer.setUint8(36, 0x64);
  buffer.setUint8(37, 0x61);
  buffer.setUint8(38, 0x74);
  buffer.setUint8(39, 0x61);
  buffer.setUint32(40, dataSize, Endian.little);
  return buffer.buffer.asUint8List();
}

class _FileLocaleRepository extends LocaleRepository {
  @override
  Future<Map<String, String>> getLocaleStrings(String localeCode) async {
    final file = io.File('i18n/$localeCode.jsonc');
    if (!file.existsSync()) return {};
    final json = jsoncDecode(file.readAsStringSync()) as Map<String, dynamic>;
    return json.map((k, v) => MapEntry(k, v.toString().trim()));
  }
}

class _FakeExternalPlaybackController extends PlaybackController {
  final LibraryStore _backingStore;
  List<AudioPlayable> _openedTracks = const [];
  List<ma.AudioSource<AudioPlayable>> _fakeQueue = const [];
  int _fakeIndex = 0;
  bool _fakePlaying = false;
  ma.AudioMetadata? _fakeLiveMeta;
  ma.AudioInfo? _fakeLiveInfo;
  int playAllCalls = 0;

  _FakeExternalPlaybackController({
    required LibraryStore store,
    required super.settingsRepository,
    super.metadataService,
  }) : _backingStore = store,
       super(store: store);

  @override
  Future<void> openTracks(
    List<AudioPlayable> tracks, {
    int? startIndex,
    bool play = true,
    bool shuffle = false,
  }) async {
    playAllCalls++;
    _openedTracks = List<AudioPlayable>.of(tracks);
    _fakeQueue = [for (final t in tracks) t.toAudioSource()];
    _fakeIndex =
        (startIndex != null && startIndex >= 0 && startIndex < tracks.length)
        ? startIndex
        : 0;
    _fakePlaying = play;
    _fakeLiveMeta = null;
    _fakeLiveInfo = null;
    notifyListeners();
  }

  void pushLiveMetadata({
    ma.AudioMetadata? metadata,
    ma.AudioInfo? audioInfo,
  }) {
    _fakeLiveMeta = metadata;
    _fakeLiveInfo = audioInfo;
    final cur = currentTrack;
    if (cur != null && cur.isEphemeral) {
      _backingStore.updateEphemeralTrackFromLivePlayback(
        filePath: cur.filePath,
        metadata: metadata,
        audioInfo: audioInfo,
      );
    }
    notifyListeners();
  }

  @override
  List<ma.AudioSource<AudioPlayable>> get queue => _fakeQueue;

  @override
  int get currentIndex => _fakeIndex;

  @override
  bool get isPlaying => _fakePlaying;

  @override
  AudioPlayable? get currentPlayable {
    if (_openedTracks.isEmpty ||
        _fakeIndex < 0 ||
        _fakeIndex >= _openedTracks.length) {
      return null;
    }
    return resolvePlayable(_openedTracks[_fakeIndex]);
  }

  @override
  Track? get currentTrack {
    final p = currentPlayable;
    return p is Track ? p : null;
  }

  @override
  ma.AudioMetadata? get liveMetadata => _fakeLiveMeta;

  @override
  ma.AudioInfo? get liveAudioInfo => _fakeLiveInfo;

  @override
  ResolvedPlaybackMetadata? get currentDisplayMetadata {
    final playable = currentPlayable;
    if (playable == null) return null;
    return ResolvedPlaybackMetadata.resolve(
      playable: playable,
      liveMetadata: _fakeLiveMeta,
      liveAudioInfo: _fakeLiveInfo,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await ma.MiniaudioPlayer.ensureInitialized();
  });

  group('ExternalPathResolver & ExternalOpenBridge', () {
    late io.Directory tempDir;

    setUp(() async {
      tempDir = await io.Directory.systemTemp.createTemp(
        'tachyon_ext_open_paths_',
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('resolves files, file:// URIs, URLs, expands directories, filters flags, and deduplicates', () async {
      final songA = io.File(p.join(tempDir.path, '01_alpha.mp3'));
      final songB = io.File(p.join(tempDir.path, 'sub dir', '02_beta.flac'));
      final nonAudio = io.File(p.join(tempDir.path, 'notes.txt'));
      await songA.writeAsBytes([1, 2, 3]);
      await songB.parent.create(recursive: true);
      await songB.writeAsBytes([4, 5, 6]);
      await nonAudio.writeAsString('ignore me in dir scan');

      final subDir = io.Directory(p.join(tempDir.path, 'sub dir'));
      final fileUri = Uri.file(songA.path).toString();
      final unnormalized = p.join(tempDir.path, '.', '01_alpha.mp3');
      const streamUrl = 'https://cdn.example.com/live/track.mp3';

      final resolved = await ExternalPathResolver.resolveInputs([
        '',
        '--verbose',
        '-q',
        fileUri,
        unnormalized,
        subDir.path,
        streamUrl,
        p.join(tempDir.path, 'missing.mp3'),
      ]);

      expect(
        resolved,
        equals([
          p.normalize(songA.path),
          p.normalize(songB.path),
          streamUrl,
        ]),
      );
    });

    test('ExternalOpenBridge fetches initial files and routes warm-start notifications', () async {
      const channel = MethodChannel(ExternalOpenBridge.channelName);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getInitialFiles') {
          return ['/initial/a.mp3', '  ', '/initial/b.flac'];
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final warmReceived = <List<String>>[];
      final bridge = ExternalOpenBridge(channel: channel);
      final initial = await bridge.initialize(
        onFilesOpened: (paths) async => warmReceived.add(paths),
      );
      expect(initial, equals(['/initial/a.mp3', '/initial/b.flac']));

      const codec = StandardMethodCodec();
      final callBytes = codec.encodeMethodCall(
        const MethodCall('onExternalFilesOpened', ['/warm/c.ogg']),
      );
      await messenger.handlePlatformMessage(
        ExternalOpenBridge.channelName,
        callBytes,
        (_) {},
      );
      expect(warmReceived, equals([['/warm/c.ogg']]));

      bridge.dispose();
    });
  });

  group('ExternalOpenCoordinator, Dynamic Metadata & Heart Promotion', () {
    late io.Directory tempRoot;
    late io.File storeFile;
    late io.File externalFile;
    late io.File cachedIntentFile;
    late AppDatabase db;
    late LibraryStore store;
    late MetadataService metadataService;
    late SettingsRepository settingsRepo;
    late SettingsController settingsController;
    late PlaylistsController playlistsController;
    late _FakeExternalPlaybackController playbackController;
    late ExternalOpenCoordinator coordinator;
    late LocaleController localeController;
    late LibraryController libraryController;
    late LyricsManager lyricsManager;

    setUp(() async {
      tempRoot = await io.Directory.systemTemp.createTemp(
        'tachyon_ext_open_coord_',
      );
      final coversDir = await io.Directory(
        p.join(tempRoot.path, 'covers'),
      ).create();
      final tempDir = await io.Directory(
        p.join(tempRoot.path, 'temp'),
      ).create();
      MetadataUtils.init(coversDir.path, tempDir.path);

      storeFile = io.File(p.join(tempRoot.path, 'in_store.wav'));
      externalFile = io.File(p.join(tempRoot.path, 'outside_song.wav'));
      cachedIntentFile = io.File(
        p.join(tempRoot.path, 'opened_audio_cache', 'abc123_shared.wav'),
      );
      await cachedIntentFile.parent.create(recursive: true);

      final wav = _createValidWavBytes();
      await storeFile.writeAsBytes(wav, flush: true);
      await externalFile.writeAsBytes(wav, flush: true);
      await cachedIntentFile.writeAsBytes(wav, flush: true);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      settingsRepo = SettingsRepository(prefs);
      db = AppDatabase.inMemory();
      store = LibraryStore(db);

      await db.upsertTracks([
        ExtractedTrackData(
          filePath: p.normalize(storeFile.path),
          title: 'Catalog Title From Store',
          artistNames: const ['Catalog Artist'],
          albumName: 'Catalog Album',
          durationMs: 210000,
          fileSize: wav.length,
          modifiedAt: 100,
        ),
      ]);
      await store.reloadFromDatabase();

      metadataService = MetadataService(
        database: db,
        store: store,
        customWorkerCount: 1,
      );
      playbackController = _FakeExternalPlaybackController(
        store: store,
        settingsRepository: settingsRepo,
        metadataService: metadataService,
      );
      settingsController = SettingsController(
        repository: settingsRepo,
        playbackController: playbackController,
      );
      await settingsController.init();
      playlistsController = PlaylistsController(store: store);
      libraryController = LibraryController(
        settingsRepository: settingsRepo,
        store: store,
      );
      lyricsManager = LyricsManager(database: db, store: store);
      localeController = LocaleController(_FileLocaleRepository(), 'en');
      await localeController.whenReady;

      coordinator = ExternalOpenCoordinator(
        store: store,
        playbackController: playbackController,
        settingsController: settingsController,
        metadataService: metadataService,
        playlistsController: playlistsController,
      );
    });

    tearDown(() async {
      FilePickerService.pickAudioFilesOverride = null;
      playbackController.dispose();
      libraryController.dispose();
      playlistsController.dispose();
      settingsController.dispose();
      metadataService.dispose();
      localeController.dispose();
      store.dispose();
      await db.close();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('Store hit uses canonical DB Track instead of creating an ephemeral track', () async {
      final unnormalizedUri = Uri.file(
        p.join(tempRoot.path, '.', 'in_store.wav'),
      ).toString();
      final opened = await coordinator.openPaths([unnormalizedUri]);

      expect(opened.length, 1);
      expect(opened.first.isPersisted, isTrue);
      expect(opened.first.id, greaterThan(0));
      expect(opened.first.title, equals('Catalog Title From Store'));
      expect(playbackController.currentTrack?.id, equals(opened.first.id));
      expect(playbackController.currentDisplayMetadata?.title, equals('Catalog Title From Store'));
      expect(playbackController.currentDisplayMetadata?.isFromLiveMetadata, isFalse);
      expect(settingsController.musicFiles, isEmpty);
    });

    test('External file not in store plays via ephemeral track with dynamic metadata', () async {
      final opened = await coordinator.openPaths([externalFile.path]);

      expect(opened.length, 1);
      final eph = opened.first;
      expect(eph.isEphemeral, isTrue);
      expect(eph.isPersisted, isFalse);
      expect(eph.id, lessThan(0));
      expect(store.tracks.any((t) => t.filePath == externalFile.path), isFalse);
      expect(settingsController.musicFiles, isEmpty);

      // Simulate live engine metadata arriving from miniaudio_player
      playbackController.pushLiveMetadata(
        metadata: ma.AudioMetadata(
          title: 'Dynamic Tag Title',
          trackArtist: 'Dynamic Artist',
          album: 'Dynamic Album',
          pictures: [
            ma.AudioPicture(
              pictureType: ma.PictureType.coverFront,
              mimeType: ma.MimeType.png,
              bytes: _kSamplePngBytes,
            ),
          ],
        ),
        audioInfo: const ma.AudioInfo(
          sampleRate: 44100,
          channels: 2,
          bitrate: 320000,
          codec: 'MP3',
          duration: Duration(seconds: 185),
        ),
      );

      final resolved = playbackController.currentDisplayMetadata!;
      expect(resolved.title, equals('Dynamic Tag Title'));
      expect(resolved.subtitle, equals('Dynamic Artist'));
      expect(resolved.album, equals('Dynamic Album'));
      expect(resolved.artworkBytes, equals(_kSamplePngBytes));
      expect(resolved.isFromLiveMetadata, isTrue);
      expect(playbackController.currentTrack?.durationMs, equals(185000));

      // Background scan finishing must not wipe dynamic metadata for an ephemeral track.
      playbackController.setLibraryAnalysisActive(true);
      playbackController.setLibraryAnalysisActive(false);
      expect(playbackController.currentDisplayMetadata?.title, equals('Dynamic Tag Title'));
    });

    testWidgets('Tapping heart in NowPlayingScreen adds external file to file music sources, indexes into store, and likes it', (tester) async {
      await coordinator.openPaths([externalFile.path]);
      playbackController.pushLiveMetadata(
        metadata: ma.AudioMetadata(
          title: 'Heart Me External',
          trackArtist: 'Indie Artist',
        ),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<LocaleController>.value(
              value: localeController,
            ),
            Provider<LyricsManager>.value(value: lyricsManager),
            ChangeNotifierProvider<SettingsController>.value(
              value: settingsController,
            ),
            ChangeNotifierProvider<LibraryStore>.value(value: store),
            ChangeNotifierProvider<LibraryController>.value(
              value: libraryController,
            ),
            ChangeNotifierProvider<PlaybackController>.value(
              value: playbackController,
            ),
            ChangeNotifierProvider<PlaylistsController>.value(
              value: playlistsController,
            ),
            Provider<ExternalOpenCoordinator>.value(value: coordinator),
          ],
          child: const MaterialApp(home: NowPlayingScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Initially unliked outline heart + external title shown
      expect(find.text('Heart Me External'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      expect(settingsController.musicFiles, isEmpty);

      // Tap heart button
      await tester.tap(find.byIcon(Icons.favorite_border_rounded));
      await tester.pump();
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline)) {
        final pTrack = store.getPersistedTrackByPath(externalFile.path);
        if (pTrack != null &&
            pTrack.id != null &&
            store.isTrackLiked(pTrack.id!) &&
            settingsController.musicFiles.contains(
              p.normalize(externalFile.path),
            )) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();

      // Added to file-type music sources
      expect(
        settingsController.musicFiles,
        contains(p.normalize(externalFile.path)),
      );
      // Indexed into AppDatabase & LibraryStore
      final persisted = store.getPersistedTrackByPath(externalFile.path);
      expect(persisted, isNotNull);
      expect(persisted!.isPersisted, isTrue);
      expect(persisted.id, greaterThan(0));
      expect(store.isTrackLiked(persisted.id!), isTrue);
      // Active track in PlaybackController upgraded to persisted track
      expect(playbackController.currentTrack?.id, equals(persisted.id));
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(
        find.text(localeController.localeStrings.trAddedToMusicSources),
        findsOneWidget,
      );
    });

    testWidgets('TracksScreen Open File button allows multi-selection and opens store + external files', (tester) async {
      FilePickerService.pickAudioFilesOverride = () async => [
        storeFile.path,
        externalFile.path,
      ];

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<LocaleController>.value(
              value: localeController,
            ),
            ChangeNotifierProvider<LibraryStore>.value(value: store),
            ChangeNotifierProvider<LibraryController>.value(
              value: libraryController,
            ),
            ChangeNotifierProvider<PlaybackController>.value(
              value: playbackController,
            ),
            ChangeNotifierProvider<PlaylistsController>.value(
              value: playlistsController,
            ),
            Provider<ExternalOpenCoordinator>.value(value: coordinator),
          ],
          child: const MaterialApp(home: TracksScreen()),
        ),
      );
      await tester.pumpAndSettle();

      final openBtn = find.byKey(const Key('tracks_btn_open_file'));
      expect(openBtn, findsOneWidget);

      await tester.tap(openBtn);
      await tester.pump();
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (playbackController.playAllCalls == 0 &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();

      expect(playbackController.playAllCalls, equals(1));
      expect(playbackController.queue.length, equals(2));
      expect(playbackController.queue[0].track?.id, greaterThan(0));
      expect((playbackController.queue[1].track as Track?)?.isEphemeral, isTrue);
    });

    test('Promoting an Android cache copy moves it cleanly and registers store alias without duplicating library tracks', () async {
      // Simulate getApplicationSupportDirectory() in tests via path_provider mock
      const pathProviderChannel = MethodChannel(
        'plugins.flutter.io/path_provider',
      );
      final supportDir = await io.Directory(
        p.join(tempRoot.path, 'app_support'),
      ).create();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(pathProviderChannel, (call) async {
        if (call.method == 'getApplicationSupportDirectory') {
          return supportDir.path;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(pathProviderChannel, null),
      );

      final opened = await coordinator.openPaths([cachedIntentFile.path]);
      expect(opened.length, 1);
      final eph = opened.first;
      expect(eph.isEphemeral, isTrue);

      final promoted = await coordinator.promoteExternalTrackToLibraryAndLike(
        eph,
      );
      expect(promoted, isNotNull);
      expect(promoted!.filePath, contains(p.join(supportDir.path, 'opened_audio')));
      expect(io.File(promoted.filePath).existsSync(), isTrue);
      expect(settingsController.musicFiles, contains(promoted.filePath));
      // Alias resolves original cache path to the newly persisted track seamlessly.
      expect(store.getPersistedTrackByPath(cachedIntentFile.path)?.id, equals(promoted.id));
      expect(playbackController.currentTrack?.id, equals(promoted.id));
    });
  });

  group('PlaybackController ReplayGain Queue Sync', () {
    late io.Directory tempRoot;
    late AppDatabase db;
    late LibraryStore store;
    late MetadataService metadataService;
    late SettingsRepository settingsRepo;
    late SettingsController settingsController;
    late PlaylistsController playlistsController;
    late PlaybackController playback;
    late ExternalOpenCoordinator coordinator;

    Uint8List createToneWavBytes({int durationMs = 800}) {
      const sampleRate = 44100;
      const numChannels = 1;
      const bitsPerSample = 16;
      final numSamples = (sampleRate * durationMs) ~/ 1000;
      final dataSize = numSamples * numChannels * (bitsPerSample ~/ 8);
      final fileSize = 36 + dataSize;
      final buffer = ByteData(44 + dataSize);
      buffer.setUint8(0, 0x52);
      buffer.setUint8(1, 0x49);
      buffer.setUint8(2, 0x46);
      buffer.setUint8(3, 0x46);
      buffer.setUint32(4, fileSize, Endian.little);
      buffer.setUint8(8, 0x57);
      buffer.setUint8(9, 0x41);
      buffer.setUint8(10, 0x56);
      buffer.setUint8(11, 0x45);
      buffer.setUint8(12, 0x66);
      buffer.setUint8(13, 0x6D);
      buffer.setUint8(14, 0x74);
      buffer.setUint8(15, 0x20);
      buffer.setUint32(16, 16, Endian.little);
      buffer.setUint16(20, 1, Endian.little);
      buffer.setUint16(22, numChannels, Endian.little);
      buffer.setUint32(24, sampleRate, Endian.little);
      buffer.setUint32(
        28,
        sampleRate * numChannels * (bitsPerSample ~/ 8),
        Endian.little,
      );
      buffer.setUint16(32, numChannels * (bitsPerSample ~/ 8), Endian.little);
      buffer.setUint16(34, bitsPerSample, Endian.little);
      buffer.setUint8(36, 0x64);
      buffer.setUint8(37, 0x61);
      buffer.setUint8(38, 0x74);
      buffer.setUint8(39, 0x61);
      buffer.setUint32(40, dataSize, Endian.little);
      for (var i = 0; i < numSamples; i++) {
        final sample =
            (math.sin(2.0 * math.pi * 440.0 * i / sampleRate) * 16000).round();
        buffer.setInt16(44 + i * 2, sample, Endian.little);
      }
      return buffer.buffer.asUint8List();
    }

    setUp(() async {
      tempRoot = await io.Directory.systemTemp.createTemp(
        'tachyon_rg_queue_sync_',
      );
      final coversDir = await io.Directory(
        p.join(tempRoot.path, 'covers'),
      ).create();
      final tempDir = await io.Directory(
        p.join(tempRoot.path, 'temp'),
      ).create();
      MetadataUtils.init(coversDir.path, tempDir.path);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      settingsRepo = SettingsRepository(prefs);
      db = AppDatabase.inMemory();
      store = LibraryStore(db);
      metadataService = MetadataService(
        database: db,
        store: store,
        customWorkerCount: 1,
      );
      playback = PlaybackController(
        store: store,
        settingsRepository: settingsRepo,
        metadataService: metadataService,
      );
      settingsController = SettingsController(
        repository: settingsRepo,
        playbackController: playback,
      );
      await settingsController.init();
      playlistsController = PlaylistsController(store: store);
      coordinator = ExternalOpenCoordinator(
        store: store,
        playbackController: playback,
        settingsController: settingsController,
        metadataService: metadataService,
        playlistsController: playlistsController,
      );
    });

    tearDown(() async {
      await playback.flushReplayGainSyncForTest();
      playback.dispose();
      playlistsController.dispose();
      settingsController.dispose();
      metadataService.dispose();
      store.dispose();
      await db.close();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('Library scan completion updates ReplayGain for both active and upcoming queued tracks', () async {
      final fileA = io.File(p.join(tempRoot.path, 'pending_a.wav'));
      final fileB = io.File(p.join(tempRoot.path, 'pending_b.wav'));
      final wav = _createValidWavBytes();
      await fileA.writeAsBytes(wav, flush: true);
      await fileB.writeAsBytes(wav, flush: true);
      final pathA = p.normalize(fileA.path);
      final pathB = p.normalize(fileB.path);

      store.stageDiscoveredFiles([
        DiscoveredAudioFile(path: pathA, size: wav.length, modifiedAt: 10),
        DiscoveredAudioFile(path: pathB, size: wav.length, modifiedAt: 10),
      ]);
      final pendingA = store.getTrackByPath(pathA)!;
      final pendingB = store.getTrackByPath(pathB)!;

      await playback.openTracks([pendingA, pendingB], play: false);
      expect(playback.queue.length, equals(2));
      final sourceId0 = playback.queue[0].id;
      final sourceId1 = playback.queue[1].id;
      expect(sourceId0, isNotNull);
      expect(sourceId1, isNotNull);
      expect(playback.queue[0].replayGainDb, isNull);
      expect(playback.queue[1].replayGainDb, isNull);

      await db.upsertTracks([
        ExtractedTrackData(
          filePath: pathA,
          title: 'Analyzed A',
          durationMs: 2000,
          fileSize: wav.length,
          modifiedAt: 10,
          replayGainTrackGain: -6.5,
          replayGainTrackPeak: 0.92,
        ),
        ExtractedTrackData(
          filePath: pathB,
          title: 'Analyzed B',
          durationMs: 2500,
          fileSize: wav.length,
          modifiedAt: 10,
          replayGainTrackGain: -3.75,
          replayGainTrackPeak: 0.85,
        ),
      ]);
      await store.reloadFromDatabase();
      await pumpEventQueue();
      await playback.flushReplayGainSyncForTest();

      expect(playback.queue[0].id, equals(sourceId0));
      expect(playback.queue[1].id, equals(sourceId1));
      expect(playback.queue[0].replayGainDb, closeTo(-6.5, 1e-4));
      expect(playback.queue[0].replayPeak, closeTo(0.92, 1e-4));
      expect(playback.queue[1].replayGainDb, closeTo(-3.75, 1e-4));
      expect(playback.queue[1].replayPeak, closeTo(0.85, 1e-4));
      expect(playback.currentTrack?.replayGainTrackGain, equals(-6.5));
    });

    test('Ephemeral external track acquires ReplayGain from live metadata and updates active queue', () async {
      final extFile = io.File(p.join(tempRoot.path, 'Coméntale_24_.wav'));
      await extFile.writeAsBytes(_createValidWavBytes(), flush: true);
      final extPath = p.normalize(extFile.path);

      final ephemeral = store.registerEphemeralTrack(extPath);
      await playback.openTracks([ephemeral], play: false);
      expect(playback.queue.single.replayGainDb, isNull);

      store.updateEphemeralTrackFromLivePlayback(
        filePath: extPath,
        metadata: ma.AudioMetadata(
          title: 'Coméntale',
          replayGainTrackGain: '-7.25 dB',
          replayGainTrackPeak: '0.96',
        ),
      );
      await pumpEventQueue();
      await playback.flushReplayGainSyncForTest();

      expect(playback.queue.single.replayGainDb, closeTo(-7.25, 1e-4));
      expect(playback.queue.single.replayPeak, closeTo(0.96, 1e-4));
    });

    test('Hearting an untagged external track computes EBU R128 ReplayGain and syncs it into active queue', () async {
      final toneFile = io.File(p.join(tempRoot.path, 'external_tone.wav'));
      await toneFile.writeAsBytes(createToneWavBytes(durationMs: 800), flush: true);
      final tonePath = p.normalize(toneFile.path);

      final ephemeral = store.registerEphemeralTrack(tonePath);
      await playback.openTracks([ephemeral], play: false);
      expect(playback.queue.single.replayGainDb, isNull);

      final persisted = await coordinator.promoteExternalTrackToLibraryAndLike(
        ephemeral,
      );
      await pumpEventQueue();
      await playback.flushReplayGainSyncForTest();

      expect(persisted, isNotNull);
      expect(persisted!.replayGainTrackGain, isNotNull);
      expect(persisted.replayGainTrackGain!.isFinite, isTrue);
      expect(
        playback.queue.single.replayGainDb,
        closeTo(persisted.replayGainTrackGain!, 1e-4),
      );
    });
  });
}
