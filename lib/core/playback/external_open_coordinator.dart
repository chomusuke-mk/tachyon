import 'package:tachyon/core/lifecycle/app_lifecycle_controller.dart';
import 'package:tachyon/core/logging/app_logger.dart';
import 'package:tachyon/core/metadata/metadata_service.dart';
import 'package:tachyon/core/platform/external_path_resolver.dart';
import 'package:tachyon/core/playback/playback_controller.dart';
import 'package:tachyon/core/storage/persistent_binary_storage.dart';
import 'package:tachyon/core/store/domain/track.dart';
import 'package:tachyon/core/store/library_store.dart';
import 'package:tachyon/features/playlists/presentation/controllers/playlists_controller.dart';
import 'package:tachyon/features/settings/presentation/controllers/settings_controller.dart';

/// Coordinates opening audio files from CLI arguments, OS file intents, and UI
/// file pickers, resolving indexed tracks from [LibraryStore] or registering
/// ephemeral dynamic-metadata tracks and promoting hearted external files to
/// persisted file-type music sources.
class ExternalOpenCoordinator {
  static const _log = ScopedLogger('ExternalOpen');

  /// Relational catalog store used for track lookup and ephemeral registration.
  final LibraryStore store;

  /// Playback controller used to start and upgrade external playback queues.
  final PlaybackController playbackController;

  /// Settings controller managing persisted file-type music sources.
  final SettingsController settingsController;

  /// Metadata service used to index promoted external files into the database.
  final MetadataService metadataService;

  /// Playlists controller used to persist liked status once promoted.
  final PlaylistsController playlistsController;

  /// Optional lifecycle controller restored when a warm-start open arrives
  /// while the app is minimized or hidden in background tray mode.
  final AppLifecycleController? lifecycleController;

  final Set<String> _promotingPaths = <String>{};

  /// Creates an [ExternalOpenCoordinator].
  ExternalOpenCoordinator({
    required this.store,
    required this.playbackController,
    required this.settingsController,
    required this.metadataService,
    required this.playlistsController,
    this.lifecycleController,
  });

  /// Resolves [rawInputs] and starts playing them immediately.
  ///
  /// For each path, reuses the persisted [Track] when already indexed in
  /// [store], or registers an ephemeral [Track] (`id < 0`) so playback uses
  /// live dynamic metadata without writing the file into library sources.
  ///
  /// When [bringToForeground] is `true` and the window is currently in the
  /// background or suspended, restores the UI first.
  Future<List<Track>> openPaths(
    List<String> rawInputs, {
    bool bringToForeground = false,
  }) async {
    final resolvedPaths = await ExternalPathResolver.resolveInputs(rawInputs);
    if (resolvedPaths.isEmpty) {
      _log.d('openPaths resolved zero playable inputs');
      return const [];
    }

    if (bringToForeground &&
        lifecycleController != null &&
        !lifecycleController!.isActive) {
      await lifecycleController!.enterActive();
    }

    final tracksToPlay = <Track>[];
    for (final path in resolvedPaths) {
      final stored = store.getPersistedTrackByPath(path);
      if (stored != null) {
        _log.d('Resolved library track id=${stored.id} for "$path"');
        tracksToPlay.add(stored);
      } else {
        final ephemeral = store.registerEphemeralTrack(path);
        _log.d('Registered ephemeral track id=${ephemeral.id} for "$path"');
        tracksToPlay.add(ephemeral);
      }
    }

    if (tracksToPlay.isNotEmpty) {
      await playbackController.playAll(
        tracksToPlay,
        startIndex: 0,
        shuffle: false,
      );
    }
    return tracksToPlay;
  }

  /// Promotes an unindexed [externalTrack] into file-type music sources,
  /// indexes it into the database and [store], and marks it as liked.
  ///
  /// Returns the newly persisted [Track], or `null` if promotion failed or
  /// was skipped.
  Future<Track?> promoteExternalTrackToLibraryAndLike(
    Track externalTrack,
  ) async {
    final rawPath = externalTrack.filePath;
    if (_promotingPaths.contains(rawPath)) {
      _log.d('Promotion already in progress for "$rawPath"');
      return null;
    }

    final existing = store.getPersistedTrackByPath(rawPath);
    if (existing != null && existing.id != null) {
      if (!store.isTrackLiked(existing.id!)) {
        await playlistsController.toggleLike(existing.id!);
      }
      return existing;
    }

    _promotingPaths.add(rawPath);
    try {
      final permanentPath =
          await PersistentBinaryStorage.promoteOpenedAudioCacheFile(rawPath);

      final added = await settingsController.addMusicFile(permanentPath);
      if (!added) {
        _log.w('Failed to add "$permanentPath" to file music sources');
        return null;
      }

      final persisted = await metadataService.indexSingleFile(
        permanentPath,
        fallbackTrack: externalTrack,
      );
      if (persisted == null || persisted.id == null) {
        _log.w('Failed to index promoted external file "$permanentPath"');
        return null;
      }

      if (permanentPath != rawPath) {
        store.registerPathAlias(rawPath, permanentPath);
      }
      if (externalTrack.id != null && externalTrack.id! < 0) {
        store.removeEphemeralTrack(externalTrack.id!);
      }

      if (!store.isTrackLiked(persisted.id!)) {
        await playlistsController.toggleLike(persisted.id!);
      }

      _log.i(
        'Promoted external track to file music source & Liked Songs: '
        'id=${persisted.id} path="$permanentPath"',
      );
      return persisted;
    } catch (e, st) {
      _log.e(
        'Error promoting external track "$rawPath"',
        error: e,
        stackTrace: st,
      );
      return null;
    } finally {
      _promotingPaths.remove(rawPath);
    }
  }
}
