import 'package:tachyon/core/storage/persistent_binary_storage.dart';

/// Web resolver filtering OPFS virtual audio paths and HTTP(S) URLs.
abstract final class ExternalPathResolver {
  /// Resolves [rawInputs] into a deduplicated, ordered list of playable OPFS
  /// paths and HTTP(S) audio URLs.
  static Future<List<String>> resolveInputs(List<String> rawInputs) async {
    if (rawInputs.isEmpty) return const [];

    final results = <String>[];
    final seen = <String>{};

    for (final raw in rawInputs) {
      final clean = raw.trim();
      if (clean.isEmpty || clean.startsWith('-')) continue;

      if (clean.startsWith('http://') || clean.startsWith('https://')) {
        final uri = Uri.tryParse(clean);
        if (uri != null && uri.host.isNotEmpty && seen.add(clean)) {
          results.add(clean);
        }
        continue;
      }

      if (await PersistentBinaryStorage.fileExists(clean) && seen.add(clean)) {
        results.add(clean);
      }
    }

    return results;
  }
}
