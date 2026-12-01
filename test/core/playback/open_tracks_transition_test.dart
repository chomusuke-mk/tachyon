import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:miniaudio_player/miniaudio_player.dart' as ma;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tachyon/core/database/app_database.dart';
import 'package:tachyon/core/metadata/metadata_service.dart';
import 'package:tachyon/core/metadata/metadata_utils.dart';
import 'package:tachyon/core/playback/playback_controller.dart';
import 'package:tachyon/core/store/domain/track.dart';
import 'package:tachyon/core/store/library_store.dart';
import 'package:tachyon/features/settings/data/settings_repository.dart';

Uint8List _createValidWavBytes({int durationMs = 250}) {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await ma.MiniaudioPlayer.ensureInitialized();
  });

  group('PlaybackController openTracks transition regression tests', () {
    late io.Directory tempRoot;
    late AppDatabase db;
    late LibraryStore store;
    late MetadataService metadataService;
    late SettingsRepository settingsRepo;
    late PlaybackController playback;
    late List<Track> tracks;

    setUp(() async {
      tempRoot = await io.Directory.systemTemp.createTemp(
        'tachyon_open_tracks_transition_',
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

      final wav = _createValidWavBytes();
      final discovered = <DiscoveredAudioFile>[];
      for (var i = 0; i < 3; i++) {
        final file = io.File(p.join(tempRoot.path, 'track_$i.wav'));
        await file.writeAsBytes(wav, flush: true);
        discovered.add(
          DiscoveredAudioFile(
            path: p.normalize(file.path),
            size: wav.length,
            modifiedAt: 10 + i,
          ),
        );
      }
      store.stageDiscoveredFiles(discovered);
      tracks = [
        for (final file in discovered) store.getTrackByPath(file.path)!,
      ];
    });

    tearDown(() async {
      await playback.flushReplayGainSyncForTest();
      playback.dispose();
      metadataService.dispose();
      store.dispose();
      await db.close();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'playTrack starting at non-zero index never resolves track 0 transiently',
      () async {
        final observedPaths = <String?>[];
        void record() {
          observedPaths.add(playback.currentTrack?.filePath);
        }

        playback.addListener(record);
        try {
          await playback.playTrack(tracks[2], contextTracks: tracks);
          await pumpEventQueue();

          expect(playback.currentTrack?.filePath, equals(tracks[2].filePath));
          expect(playback.state.currentIndex, equals(2));
          expect(observedPaths, isNot(contains(tracks[0].filePath)));
          expect(
            observedPaths.whereType<String>().toSet(),
            equals({tracks[2].filePath}),
          );
        } finally {
          playback.removeListener(record);
        }
      },
    );

    test(
      'playTrack with shuffle enabled switches from track 1 to track 2 without loading track 0',
      () async {
        await playback.openTracks(tracks, startIndex: 1, play: true);
        await pumpEventQueue();
        expect(playback.currentTrack?.filePath, equals(tracks[1].filePath));

        final observedPaths = <String?>[];
        void record() {
          observedPaths.add(playback.currentTrack?.filePath);
        }

        playback.addListener(record);
        try {
          await playback.openTracks(
            tracks,
            startIndex: 2,
            play: true,
            shuffle: true,
          );
          await pumpEventQueue();

          expect(playback.currentTrack?.filePath, equals(tracks[2].filePath));
          expect(playback.state.currentIndex, equals(0));
          expect(
            playback.queue.first.data?.filePath,
            equals(tracks[2].filePath),
          );
          expect(observedPaths, isNot(contains(tracks[0].filePath)));
        } finally {
          playback.removeListener(record);
        }
      },
    );

    test(
      'openTracks Shuffle All resolves at most one track without flashing index 0 first',
      () async {
        final observedPaths = <String?>[];
        final preItemIndices = <int>[];
        void record() {
          observedPaths.add(playback.currentTrack?.filePath);
          if (playback.player.state.currentItem == null &&
              playback.state.queue.isNotEmpty) {
            preItemIndices.add(playback.state.currentIndex);
          }
        }

        playback.addListener(record);
        try {
          await playback.openTracks(
            tracks,
            startIndex: null,
            play: true,
            shuffle: true,
          );
          await pumpEventQueue();

          final distinctNonNullPaths = observedPaths.whereType<String>().toSet();
          expect(distinctNonNullPaths.length, equals(1));
          expect(
            distinctNonNullPaths.single,
            equals(playback.currentTrack?.filePath),
          );
          expect(preItemIndices, everyElement(equals(-1)));
        } finally {
          playback.removeListener(record);
        }
      },
    );

    test(
      'openTracks with play false keeps track 0 active across subsequent queue metadata refreshes',
      () async {
        await playback.openTracks(tracks, play: false);
        await pumpEventQueue();
        expect(playback.currentTrack?.filePath, equals(tracks[0].filePath));
        expect(playback.state.currentIndex, equals(0));

        await db.upsertTracks([
          ExtractedTrackData(
            filePath: tracks[0].filePath,
            title: 'Track 0 Reloaded',
            durationMs: 1200,
            fileSize: tracks[0].fileSize,
            modifiedAt: tracks[0].modifiedAt,
            replayGainTrackGain: -4.5,
            replayGainTrackPeak: 0.9,
          ),
        ]);
        await store.reloadFromDatabase();
        await pumpEventQueue();
        await playback.flushReplayGainSyncForTest();

        expect(playback.currentTrack?.filePath, equals(tracks[0].filePath));
        expect(playback.state.currentIndex, equals(0));
      },
    );
  });
}
