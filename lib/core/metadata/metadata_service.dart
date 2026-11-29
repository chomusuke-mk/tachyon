import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:tachyon/core/constants/app_defaults.dart';
import 'package:tachyon/core/database/app_database.dart';
import 'package:tachyon/core/logging/app_logger.dart';
import 'package:tachyon/core/metadata/domain/discovered_audio_file.dart';
import 'package:tachyon/core/metadata/domain/scan_progress.dart';
import 'package:tachyon/core/metadata/metadata_utils.dart';
import 'package:tachyon/core/storage/persistent_binary_storage.dart';
import 'package:tachyon/core/store/domain/track.dart';
import 'package:tachyon/core/store/library_store.dart';
import 'package:tachyon/core/lifecycle/memory_optimizer.dart';

export 'package:tachyon/core/metadata/domain/discovered_audio_file.dart';

/// Stored track metadata snapshot in RAM used during differential folder scanning.
typedef StoredTrackInfo = ({int id, String filePath, int modifiedAt});

class _QueuedScan {
  final List<String> directories;
  final List<String> files;
  final StreamController<ScanProgress> controller;
  final CancellationToken? cancellationToken;

  const _QueuedScan({
    required this.directories,
    required this.files,
    required this.controller,
    this.cancellationToken,
  });
}

/// Service responsible for metadata orchestration, single-file tag extraction,
/// thumbnail resolution, and full library scanning (directories + individual files/links).
///
/// Uses a bounded asynchronous worker pool (`workerCount` concurrent async futures)
/// delegating heavy analysis to `miniaudio_player`'s native Rust worker thread pool
/// or Web Worker, without spawning Dart Isolates (ensuring 100% Web and Native parity).
class MetadataService {
  static const _log = ScopedLogger('MetadataService');

  /// SQLite persistence service for saving and deleting scanned tracks.
  final AppDatabase database;

  /// In-memory library store synchronized after scan mutations.
  final LibraryStore store;

  /// Optional override for the maximum concurrent extraction workers.
  final int? customWorkerCount;

  /// Creates a [MetadataService] backed by [database] and optional [store] and [customWorkerCount].
  MetadataService({
    required this.database,
    LibraryStore? store,
    this.customWorkerCount,
  }) : store = store ?? LibraryStore(database);

  /// Effective number of concurrent extraction workers for library scans.
  int get workerCount =>
      customWorkerCount ?? math.max(1, PersistentBinaryStorage.processorCount);

  CancellationToken? _currentScanToken;

  final List<_QueuedScan> _scanQueue = [];
  final StreamController<ScanProgress> _progressController =
      StreamController<ScanProgress>.broadcast();

  /// Stream of all scan progress events across all running and queued scans.
  Stream<ScanProgress> get progressStream => _progressController.stream;

  /// Whether a scan is currently running.
  bool get isScanning =>
      _currentScanToken != null && !_currentScanToken!.isCancelled;

  /// Starts the scan pipeline using a bounded async concurrency pool proportional
  /// to CPU cores and returns a [Stream]<[ScanProgress]>.
  ///
  /// Both [directories] and individual [files] (local files, OPFS audio files, or
  /// HTTP/HTTPS audio links) are unified into the catalog. An individual file in
  /// [files] is protected from deletion when a folder containing it is removed from
  /// [directories], as long as the file itself still exists.
  Stream<ScanProgress> scanDirectories(
    List<String> directories, {
    List<String> files = const [],
    CancellationToken? cancellationToken,
  }) {
    final controller = StreamController<ScanProgress>();
    if (isScanning) {
      final queued = _QueuedScan(
        directories: directories,
        files: files,
        controller: controller,
        cancellationToken: cancellationToken,
      );
      _scanQueue.add(queued);
      controller.onCancel = () {
        _scanQueue.remove(queued);
      };
      return controller.stream;
    }
    _runScanPipeline(
      directories,
      files,
      controller,
      cancellationToken,
    );
    return controller.stream;
  }

  /// Cancels any active library scan and cancels all queued scan requests.
  void cancelScan() {
    _currentScanToken?.cancel();
    _currentScanToken = null;
    for (final item in _scanQueue) {
      if (!item.controller.isClosed) {
        item.controller.add(const ScanProgress(stage: ScanStage.cancelled));
        item.controller.close();
      }
    }
    _scanQueue.clear();
    if (!_progressController.isClosed) {
      _progressController.add(const ScanProgress(stage: ScanStage.cancelled));
    }
  }

  /// Disposes resources, cancels any pending or active scans, and closes the progress stream.
  void dispose() {
    cancelScan();
    _progressController.close();
  }

  /// Extracts metadata for a single [filePath], persists it to [database],
  /// reloads [store], and returns the persisted [Track] if successful.
  ///
  /// Uses [fallbackTrack] fields when audio extraction cannot run (for example,
  /// if cover cache storage has not been initialized in an isolated test).
  Future<Track?> indexSingleFile(
    String filePath, {
    Track? fallbackTrack,
  }) async {
    final clean = filePath.trim();
    if (clean.isEmpty) return null;

    final stopwatch = Stopwatch()..start();
    final isRemoteUrl =
        clean.startsWith('http://') || clean.startsWith('https://');
    int fileSize = fallbackTrack?.fileSize ?? 0;
    int modifiedAt = fallbackTrack?.modifiedAt ?? 1;

    if (!isRemoteUrl) {
      final stat = await PersistentBinaryStorage.statFile(clean);
      if (stat == null || stat.size <= 0) {
        _log.w('Cannot index single file (missing or empty): $clean');
        return null;
      }
      fileSize = stat.size;
      modifiedAt = stat.modifiedAt;
    } else {
      final uri = Uri.tryParse(clean);
      if (uri == null || uri.host.isEmpty) return null;
      if (modifiedAt <= 0) modifiedAt = 1;
    }

    ExtractedTrackData? extracted;
    if (MetadataUtils.thumbnailsDirectory != null &&
        MetadataUtils.tempDirectory != null) {
      try {
        extracted = await MetadataUtils.extractTrackMetadata(
          filePath: clean,
          knownFileSize: fileSize,
          knownModifiedAt: modifiedAt,
        );
      } catch (e, st) {
        _log.w(
          'Single-file extraction failed for $clean; using fallback metadata: $e',
        );
        _log.vLazy(() => '$st');
      }
    }

    extracted ??= _buildFallbackExtractedTrackData(
      filePath: clean,
      fileSize: fileSize,
      modifiedAt: modifiedAt,
      fallbackTrack: fallbackTrack,
    );

    try {
      await database.upsertTracks([extracted]);
      await store.reloadFromDatabase();
      final persisted = store.getPersistedTrackByPath(clean);
      _log.i(
        'Indexed single file in ${stopwatch.elapsedMilliseconds}ms: '
        'id=${persisted?.id} title="${persisted?.title ?? extracted.title}"',
      );
      return persisted;
    } catch (e, st) {
      _log.e('Failed to index single file $clean', error: e, stackTrace: st);
      return null;
    } finally {
      stopwatch.stop();
    }
  }

  static ExtractedTrackData _buildFallbackExtractedTrackData({
    required String filePath,
    required int fileSize,
    required int modifiedAt,
    Track? fallbackTrack,
  }) {
    final extClean = p.extension(filePath).replaceAll('.', '').toUpperCase();
    final rawTitle = fallbackTrack?.title.trim();
    final title = (rawTitle != null && rawTitle.isNotEmpty)
        ? rawTitle
        : MetadataUtils.fallbackTitleFromPathOrUrl(filePath);
    return ExtractedTrackData(
      filePath: filePath,
      title: title,
      artistNames: fallbackTrack?.artistNames ?? const [],
      albumArtistName: fallbackTrack?.artists.firstOrNull?.name,
      albumName: fallbackTrack?.albumTitle,
      trackNumber: fallbackTrack?.trackNumber,
      discNumber: fallbackTrack?.discNumber ?? 1,
      year: fallbackTrack?.year,
      durationMs: fallbackTrack?.durationMs ?? 0,
      bitrate: fallbackTrack?.bitrate,
      sampleRate: fallbackTrack?.sampleRate,
      channels: fallbackTrack?.channels,
      codec: fallbackTrack?.codec ?? (extClean.isNotEmpty ? extClean : null),
      fileSize: fileSize,
      modifiedAt: modifiedAt,
      replayGainTrackGain: fallbackTrack?.replayGainTrackGain,
      replayGainTrackPeak: fallbackTrack?.replayGainTrackPeak,
    );
  }

  void _processNextQueuedScan() {
    if (_scanQueue.isEmpty) return;
    while (_scanQueue.isNotEmpty) {
      final next = _scanQueue.removeAt(0);
      if (next.cancellationToken?.isCancelled == true) {
        if (!next.controller.isClosed) {
          next.controller.add(const ScanProgress(stage: ScanStage.cancelled));
          next.controller.close();
        }
        continue;
      }
      _runScanPipeline(
        next.directories,
        next.files,
        next.controller,
        next.cancellationToken,
      );
      break;
    }
  }

  // ---------------------------------------------------------------------------
  // Private: Async discovery & bounded async worker pool
  // ---------------------------------------------------------------------------

  Future<void> _runScanPipeline(
    List<String> directories,
    List<String> files,
    StreamController<ScanProgress> controller,
    CancellationToken? cancellationToken,
  ) async {
    final scanToken = CancellationToken();
    _currentScanToken = scanToken;

    if (cancellationToken != null) {
      if (cancellationToken.isCancelled) {
        scanToken.cancel();
      } else {
        cancellationToken.onCancel(() => scanToken.cancel());
      }
    }

    controller.onCancel = () {
      scanToken.cancel();
    };

    if (scanToken.isCancelled) {
      if (_currentScanToken == scanToken) {
        _currentScanToken = null;
      }
      if (!controller.isClosed) {
        controller.add(const ScanProgress(stage: ScanStage.cancelled));
        controller.close();
      }
      if (!_progressController.isClosed) {
        _progressController.add(const ScanProgress(stage: ScanStage.cancelled));
      }
      return;
    }

    final stopwatch = Stopwatch()..start();
    _log.i(
      'Starting scan pipeline: dirs=${directories.length} files=${files.length}',
    );
    ScanProgress current = const ScanProgress();
    int lastEmitMs = -50;

    void sendProgress(ScanProgress p, {bool force = false}) {
      current = p;
      final now = stopwatch.elapsedMilliseconds;
      if (force || now - lastEmitMs >= 50) {
        lastEmitMs = now;
        if (!controller.isClosed) controller.add(current);
        if (!_progressController.isClosed) _progressController.add(current);
      }
    }

    try {
      sendProgress(
        const ScanProgress(stage: ScanStage.gettingDatabase),
        force: true,
      );

      sendProgress(
        const ScanProgress(stage: ScanStage.gettingTracks),
        force: true,
      );

      if (!store.isHydrated) {
        await store.reloadFromDatabase();
      }
      final trackStored = store.getStoredTracks();

      if (scanToken.isCancelled) {
        store.clearPendingDiscoveredTracks();
        sendProgress(
          const ScanProgress(stage: ScanStage.cancelled),
          force: true,
        );
        if (!controller.isClosed) controller.close();
        return;
      }

      sendProgress(
        const ScanProgress(stage: ScanStage.discovering),
        force: true,
      );

      final storedByPath = {for (final s in trackStored) s.filePath: s};
      final trackDiscover = await _discoverSourcesList(
        directories,
        files: files,
        storedByPath: storedByPath,
        cancellationToken: scanToken,
      );

      if (scanToken.isCancelled) {
        store.clearPendingDiscoveredTracks();
        sendProgress(
          const ScanProgress(stage: ScanStage.cancelled),
          force: true,
        );
        if (!controller.isClosed) controller.close();
        return;
      }

      sendProgress(const ScanProgress(stage: ScanStage.comparing), force: true);

      final toExtract = <DiscoveredAudioFile>[];
      final newlyDiscovered = <DiscoveredAudioFile>[];
      final toDeleteMap = Map<String, StoredTrackInfo>.from(storedByPath);

      for (final file in trackDiscover) {
        final stored = storedByPath[file.path];
        if (stored != null) {
          if (stored.modifiedAt == file.modifiedAt) {
            toDeleteMap.remove(file.path);
          } else {
            toDeleteMap.remove(file.path);
            toExtract.add(file);
          }
        } else {
          toExtract.add(file);
          newlyDiscovered.add(file);
        }
      }
      final toDeleteStored = toDeleteMap.values.toList();
      _log.d(
        'Discovery complete: found=${trackDiscover.length} toExtract=${toExtract.length} '
        'new=${newlyDiscovered.length} toDelete=${toDeleteStored.length}',
      );

      // Publish newly discovered files immediately so the user can browse and
      // start playback while background metadata extraction proceeds.
      if (newlyDiscovered.isNotEmpty || store.hasPendingDiscoveredTracks) {
        store.stageDiscoveredFiles(newlyDiscovered);
      }

      final totalExtract = toExtract.length;
      final extractedTracks = <ExtractedTrackData>[];
      int extractedCount = 0;

      sendProgress(
        ScanProgress(
          stage: ScanStage.extracting,
          progressLabel: '0/$totalExtract',
          progressValue: totalExtract == 0 ? 1.0 : 0.0,
        ),
        force: true,
      );

      if (totalExtract > 0 && !scanToken.isCancelled) {
        // Longest-Processing-Time-first ordering prevents tail stragglers when
        // large lossless tracks are mixed with short lossy files.
        toExtract.sort((a, b) => b.size.compareTo(a.size));

        final hasRemoteSources =
            kIsWeb ||
            toExtract.any(
              (f) =>
                  f.path.startsWith('http://') || f.path.startsWith('https://'),
            );
        final effectivePoolCap =
            (customWorkerCount == null && hasRemoteSources)
            ? math.min(4, workerCount)
            : workerCount;
        final numWorkers = math.min(effectivePoolCap, totalExtract);
        int nextIndex = 0;
        final savedCoverHashes = <String>{};

        _log.d(
          'Starting async extraction pool: total=$totalExtract, workers=$numWorkers, remote=$hasRemoteSources',
        );

        Future<void> runAsyncWorker() async {
          while (!scanToken.isCancelled) {
            if (nextIndex >= totalExtract) break;
            final item = toExtract[nextIndex++];
            final itemSw = Stopwatch()..start();
            ExtractedTrackData? track;
            try {
              track = await MetadataUtils.extractTrackMetadata(
                filePath: item.path,
                knownFileSize: item.size,
                knownModifiedAt: item.modifiedAt,
                knownSavedHashes: savedCoverHashes,
              );
            } catch (e, st) {
              _log.e(
                'Async worker failed for ${item.path}',
                error: e,
                stackTrace: st,
              );
            }
            itemSw.stop();

            if (scanToken.isCancelled) break;

            extractedCount++;
            if (track != null) {
              extractedTracks.add(track);
            }
            _log.vLazy(
              () =>
                  'Extracted ($extractedCount/$totalExtract) '
                  '"${track?.title ?? p.basename(item.path)}" in ${itemSw.elapsedMilliseconds}ms '
                  '(elapsed=${stopwatch.elapsedMilliseconds}ms)',
            );
            final progressVal = totalExtract > 0
                ? extractedCount / totalExtract
                : 1.0;
            sendProgress(
              ScanProgress(
                stage: ScanStage.extracting,
                progressLabel: '$extractedCount/$totalExtract',
                progressValue: progressVal,
              ),
            );
          }
        }

        await Future.wait(List.generate(numWorkers, (_) => runAsyncWorker()));

        if (!scanToken.isCancelled) {
          final finalVal = totalExtract > 0
              ? extractedCount / totalExtract
              : 1.0;
          sendProgress(
            ScanProgress(
              stage: ScanStage.extracting,
              progressLabel: '$extractedCount/$totalExtract',
              progressValue: finalVal,
            ),
            force: true,
          );
        }
      }

      if (scanToken.isCancelled) {
        store.clearPendingDiscoveredTracks();
        sendProgress(
          const ScanProgress(stage: ScanStage.cancelled),
          force: true,
        );
        if (!controller.isClosed) controller.close();
        return;
      }

      final hasMutations =
          extractedTracks.isNotEmpty || toDeleteStored.isNotEmpty;

      if (hasMutations) {
        sendProgress(
          const ScanProgress(stage: ScanStage.inserting),
          force: true,
        );

        if (extractedTracks.isNotEmpty) {
          try {
            await database.upsertTracks(extractedTracks);
          } catch (e) {
            _log.e('upsertTracks error', error: e);
          }
        }

        toExtract.clear();
        extractedTracks.clear();

        if (scanToken.isCancelled) {
          store.clearPendingDiscoveredTracks();
          sendProgress(
            const ScanProgress(stage: ScanStage.cancelled),
            force: true,
          );
          if (!controller.isClosed) controller.close();
          return;
        }

        sendProgress(
          const ScanProgress(stage: ScanStage.cleaningOrphans),
          force: true,
        );

        try {
          await database.deleteTracksAndPurgeOrphans(
            toDeleteStored.map((t) => t.id).toList(),
          );
        } catch (e) {
          _log.e('deleteTracksAndPurgeOrphans error', error: e);
        }

        await store.reloadFromDatabase();

        if (scanToken.isCancelled) {
          sendProgress(
            const ScanProgress(stage: ScanStage.cancelled),
            force: true,
          );
          if (!controller.isClosed) controller.close();
          return;
        }

        sendProgress(
          const ScanProgress(stage: ScanStage.cleaningThumbnails),
          force: true,
        );

        try {
          final activeUris = store.getAllArtworkUris();
          final validHashes = <String>{};
          for (final u in activeUris) {
            final trimmed = u.trim();
            if (trimmed.isNotEmpty) {
              validHashes.add(p.basename(trimmed));
            }
          }
          await MetadataUtils.purgeUnusedCovers(validHashes);
        } catch (e) {
          _log.e('cleaningThumbnails error', error: e);
        }
      } else {
        toExtract.clear();
        extractedTracks.clear();
        store.clearPendingDiscoveredTracks();
      }

      _log.i(
        'Scan pipeline completed in ${stopwatch.elapsedMilliseconds}ms '
        '(extracted=$extractedCount/$totalExtract, catalogModified=$hasMutations)',
      );
      sendProgress(
        ScanProgress(
          stage: ScanStage.completed,
          progressLabel: '$extractedCount/$totalExtract',
          progressValue: 1.0,
          catalogModified: hasMutations,
        ),
        force: true,
      );
      if (!controller.isClosed) controller.close();
    } catch (e, st) {
      _log.e('Pipeline failed', error: e, stackTrace: st);
      store.clearPendingDiscoveredTracks();
      sendProgress(
        ScanProgress(stage: ScanStage.failed, errorMessage: e.toString()),
        force: true,
      );
      if (!controller.isClosed) controller.close();
    } finally {
      stopwatch.stop();
      if (_currentScanToken == scanToken) {
        _currentScanToken = null;
      }
      await MetadataUtils.clearTempDirectory();
      MemoryOptimizer.trim();
      _processNextQueuedScan();
    }
  }
}

Stream<DiscoveredAudioFile> _discoverSourcesStream(
  List<String> directories, {
  List<String> files = const [],
  Map<String, StoredTrackInfo> storedByPath = const {},
  CancellationToken? cancellationToken,
}) async* {
  final seenPaths = <String>{};

  if (directories.isNotEmpty && !(cancellationToken?.isCancelled ?? false)) {
    final stream = PersistentBinaryStorage.discoverAudioFilesStream(
      directories,
      AppDefaults.supportedAudioExtensions,
      isCancelled: () => cancellationToken?.isCancelled ?? false,
    );
    await for (final item in stream) {
      if (cancellationToken?.isCancelled ?? false) return;
      if (seenPaths.add(item.path)) {
        yield DiscoveredAudioFile(
          path: item.path,
          size: item.size,
          modifiedAt: item.modifiedAt,
        );
      }
    }
  }

  for (final rawFile in files) {
    if (cancellationToken?.isCancelled ?? false) return;
    final clean = rawFile.trim();
    if (clean.isEmpty) continue;
    if (!seenPaths.add(clean)) continue;

    if (clean.startsWith('http://') || clean.startsWith('https://')) {
      final uri = Uri.tryParse(clean);
      if (uri == null || uri.host.isEmpty) continue;
      final stored = storedByPath[clean];
      yield DiscoveredAudioFile(
        path: clean,
        size: 0,
        modifiedAt: stored?.modifiedAt ?? 1,
      );
    } else {
      final stat = await PersistentBinaryStorage.statFile(clean);
      if (stat != null && stat.size > 0) {
        yield DiscoveredAudioFile(
          path: clean,
          size: stat.size,
          modifiedAt: stat.modifiedAt,
        );
      }
    }
  }
}

Future<List<DiscoveredAudioFile>> _discoverSourcesList(
  List<String> directories, {
  List<String> files = const [],
  Map<String, StoredTrackInfo> storedByPath = const {},
  CancellationToken? cancellationToken,
}) async {
  if ((directories.isEmpty && files.isEmpty) ||
      (cancellationToken?.isCancelled ?? false)) {
    return const <DiscoveredAudioFile>[];
  }
  final results = <DiscoveredAudioFile>[];
  await for (final item in _discoverSourcesStream(
    directories,
    files: files,
    storedByPath: storedByPath,
    cancellationToken: cancellationToken,
  )) {
    if (cancellationToken?.isCancelled ?? false) {
      return const <DiscoveredAudioFile>[];
    }
    results.add(item);
  }
  return results;
}
