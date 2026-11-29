import 'dart:io' as io;

import 'package:path/path.dart' as p;
import 'package:tachyon/core/constants/app_defaults.dart';
import 'package:tachyon/core/logging/app_logger.dart';
import 'package:tachyon/core/storage/persistent_binary_storage.dart';

/// Native (`dart:io`) resolver normalizing CLI arguments, `file://` URIs,
/// directory paths, and HTTP(S) audio URLs into deduplicated playable targets.
abstract final class ExternalPathResolver {
  static const _log = ScopedLogger('ExternalPathResolver');

  /// Resolves [rawInputs] into a deduplicated, ordered list of playable file
  /// paths and HTTP(S) audio URLs.
  ///
  /// Ignores CLI option flags starting with `'-'`, decodes `file://` URIs,
  /// resolves relative paths against the current working directory, expands
  /// directory paths to supported audio files, and skips missing targets.
  static Future<List<String>> resolveInputs(List<String> rawInputs) async {
    if (rawInputs.isEmpty) return const [];

    final results = <String>[];
    final seen = <String>{};

    void addUnique(String target) {
      final key = io.Platform.isWindows ? target.toLowerCase() : target;
      if (seen.add(key)) {
        results.add(target);
      }
    }

    for (final raw in rawInputs) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed.startsWith('-')) continue;

      if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
        final uri = Uri.tryParse(trimmed);
        if (uri != null && uri.host.isNotEmpty) {
          addUnique(trimmed);
        }
        continue;
      }

      String candidate = trimmed;
      if (trimmed.toLowerCase().startsWith('file://')) {
        candidate = _decodeFileUri(trimmed);
        if (candidate.isEmpty) continue;
      }

      final absPath = p.normalize(io.File(candidate).absolute.path);
      final entityType = io.FileSystemEntity.typeSync(
        absPath,
        followLinks: true,
      );

      if (entityType == io.FileSystemEntityType.directory) {
        final discovered = await PersistentBinaryStorage
            .discoverAudioFilesStream(
              [absPath],
              AppDefaults.supportedAudioExtensions,
            )
            .map((e) => p.normalize(e.path))
            .toList();
        discovered.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        for (final filePath in discovered) {
          addUnique(filePath);
        }
      } else if (entityType == io.FileSystemEntityType.file) {
        addUnique(absPath);
      } else {
        _log.d('Skipping missing external open target: $trimmed');
      }
    }

    return results;
  }

  static String _decodeFileUri(String rawUri) {
    final parsed = Uri.tryParse(rawUri);
    if (parsed != null && parsed.scheme.toLowerCase() == 'file') {
      try {
        return parsed.toFilePath(windows: io.Platform.isWindows);
      } catch (_) {}
    }
    return Uri.decodeFull(rawUri.substring('file://'.length));
  }
}
