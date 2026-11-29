import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:tachyon/core/logging/app_logger.dart';
import 'package:tachyon/core/playback/tachyon_audio_handler.dart';
import 'package:tachyon/core/storage/persistent_binary_storage.dart';
import 'package:tachyon/shared/utils/crypto_utils.dart';

/// Normalizes non-square track artwork on Linux into bounded 1:1 square PNG
/// files for MPRIS2 `mpris:artUrl`.
///
/// Linux desktop notification shells such as GNOME Shell stretch non-square
/// artwork into a fixed square box. Already-square local files are kept as-is
/// without re-encoding or extra disk writes, while non-square images and
/// in-memory artwork buffers are aspect-preserving decoded, center-cropped to
/// `1:1` (at most [maxSquareSize] px), and cached with strict memory and disk
/// bounds.
class LinuxMprisArtwork {
  static const _log = ScopedLogger('LinuxMprisArtwork');

  /// Maximum width and height in pixels for normalized square MPRIS artwork.
  static const int maxSquareSize = 256;

  static const double _squareAspectTolerance = 1.02;
  static const int _maxMemoryEntries = 128;
  static const int _maxDiskEntries = 32;

  /// Optional test override replacing the default system cache subdirectory.
  @visibleForTesting
  static Directory? cacheDirectoryOverride;

  final LinkedHashMap<String, String> _resolvedCache = LinkedHashMap();
  final Map<String, Future<String?>> _inFlight = {};

  /// Builds a deterministic cache lookup key for a raw [artworkUri].
  static String keyForUri(String artworkUri) => 'uri:${artworkUri.trim()}';

  /// Builds a session lookup key for raw in-memory artwork [bytes].
  static String keyForBytes(Uint8List bytes) =>
      'bytes:${identityHashCode(bytes)}:${bytes.length}';

  /// Returns a previously resolved `mpris:artUrl` URI for [key] in $O(1)$,
  /// refreshing its LRU position when found.
  String? getCachedUri(String key) {
    final hit = _resolvedCache.remove(key);
    if (hit == null) return null;
    _resolvedCache[key] = hit;
    return hit;
  }

  /// Clears in-memory cache mappings and detaches pending lookups.
  void clearMemoryCache() {
    _resolvedCache.clear();
    _inFlight.clear();
  }

  /// Resolves [rawArtworkUri] into a distortion-free `mpris:artUrl` string.
  ///
  /// Remote URLs, non-existent local paths, and already-square local files are
  /// returned directly without creating derived PNG files. Non-square local
  /// images are center-cropped to an exact `1:1` square (up to [maxSquareSize] px)
  /// and persisted under the bounded MPRIS artwork cache directory.
  Future<String?> prepareFromArtworkUri(String rawArtworkUri) async {
    final clean = rawArtworkUri.trim();
    if (clean.isEmpty) return null;

    final key = keyForUri(clean);
    final cached = getCachedUri(key);
    if (cached != null) return cached;

    final pending = _inFlight[key];
    if (pending != null) return pending;

    final future = _prepareFromArtworkUriImpl(key, clean);
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  /// Encodes in-memory [bytes] into a bounded `1:1` square PNG file in the
  /// MPRIS artwork cache directory and returns its `file://` URI string.
  Future<String?> prepareFromBytes(Uint8List bytes) async {
    if (bytes.isEmpty) return null;

    final key = keyForBytes(bytes);
    final cached = getCachedUri(key);
    if (cached != null) return cached;

    final pending = _inFlight[key];
    if (pending != null) return pending;

    final future = _prepareFromBytesImpl(key, bytes);
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  Future<String?> _prepareFromArtworkUriImpl(String key, String clean) async {
    final resolvedUri = TachyonAudioHandler.resolveArtworkUri(clean);
    if (resolvedUri == null) return null;
    final resolvedStr = resolvedUri.toString();

    if (resolvedUri.scheme != 'file') {
      _recordMemoryCache(key, resolvedStr);
      return resolvedStr;
    }

    final String localPath;
    try {
      localPath = resolvedUri.toFilePath();
    } catch (_) {
      _recordMemoryCache(key, resolvedStr);
      return resolvedStr;
    }

    final file = File(localPath);
    if (!await file.exists()) {
      _recordMemoryCache(key, resolvedStr);
      return resolvedStr;
    }

    final FileStat stat;
    try {
      stat = await file.stat();
    } catch (_) {
      _recordMemoryCache(key, resolvedStr);
      return resolvedStr;
    }
    if (stat.size <= 0) {
      _recordMemoryCache(key, resolvedStr);
      return resolvedStr;
    }

    final cacheDir = _resolveCacheDir();
    final cacheId = CryptoUtils.computeStringHash(
      '$localPath|${stat.size}|${stat.modified.millisecondsSinceEpoch}',
    );
    final targetPath = p.join(cacheDir.path, '${cacheId}_sq256.png');
    final targetFile = File(targetPath);

    try {
      if (await targetFile.exists() && await targetFile.length() > 0) {
        final targetUri = Uri.file(targetPath).toString();
        _recordMemoryCache(key, targetUri);
        return targetUri;
      }
    } catch (_) {}

    final Uint8List sourceBytes;
    try {
      sourceBytes = await file.readAsBytes();
    } catch (e) {
      _log.d('Failed reading artwork file "$localPath": $e');
      _recordMemoryCache(key, resolvedStr);
      return resolvedStr;
    }
    if (sourceBytes.isEmpty) {
      _recordMemoryCache(key, resolvedStr);
      return resolvedStr;
    }

    final normalizedPng = await _normalizeBytesToSquarePng(
      sourceBytes,
      forceEncodeIfSquare: false,
    );
    if (normalizedPng == null) {
      _recordMemoryCache(key, resolvedStr);
      return resolvedStr;
    }

    final written = await _writeCacheFileAtomic(
      cacheDir,
      targetPath,
      normalizedPng,
    );
    final resultUri = written ? Uri.file(targetPath).toString() : resolvedStr;
    _recordMemoryCache(key, resultUri);
    return resultUri;
  }

  Future<String?> _prepareFromBytesImpl(String key, Uint8List bytes) async {
    final cacheDir = _resolveCacheDir();
    final hash = CryptoUtils.computeBytesHash(bytes);
    final targetPath = p.join(cacheDir.path, 'live_${hash}_sq256.png');
    final targetFile = File(targetPath);

    try {
      if (await targetFile.exists() && await targetFile.length() > 0) {
        final targetUri = Uri.file(targetPath).toString();
        _recordMemoryCache(key, targetUri);
        return targetUri;
      }
    } catch (_) {}

    final normalizedPng = await _normalizeBytesToSquarePng(
      bytes,
      forceEncodeIfSquare: true,
    );
    if (normalizedPng == null) return null;

    final written = await _writeCacheFileAtomic(
      cacheDir,
      targetPath,
      normalizedPng,
    );
    if (!written) return null;

    final targetUri = Uri.file(targetPath).toString();
    _recordMemoryCache(key, targetUri);
    return targetUri;
  }

  void _recordMemoryCache(String key, String uri) {
    _resolvedCache.remove(key);
    _resolvedCache[key] = uri;
    while (_resolvedCache.length > _maxMemoryEntries) {
      _resolvedCache.remove(_resolvedCache.keys.first);
    }
  }

  static Directory _resolveCacheDir() {
    final override = cacheDirectoryOverride;
    if (override != null) return override;
    final baseDir = PersistentBinaryStorage.tempDirectory?.parent ?? Directory.systemTemp;
    return Directory(p.join(baseDir.path, 'mpris_art'));
  }

  static Future<bool> _writeCacheFileAtomic(
    Directory cacheDir,
    String targetPath,
    Uint8List bytes,
  ) async {
    try {
      if (!await cacheDir.exists()) {
        await cacheDir.create(recursive: true);
      }
      final rand = math.Random().nextInt(1 << 30);
      final tempFile = File('$targetPath.$pid.$rand.tmp');
      try {
        await tempFile.writeAsBytes(bytes, flush: false);
        await tempFile.rename(targetPath);
      } catch (_) {
        try {
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
        } catch (_) {}
        final targetFile = File(targetPath);
        if (!await targetFile.exists() || await targetFile.length() <= 0) {
          await targetFile.writeAsBytes(bytes, flush: false);
        }
      }
      await _pruneDiskCache(cacheDir, targetPath);
      return true;
    } catch (e) {
      _log.d('Failed writing cached MPRIS artwork "$targetPath": $e');
      return false;
    }
  }

  static Future<void> _pruneDiskCache(Directory cacheDir, String keepPath) async {
    try {
      final pngFiles = <({File file, DateTime modified})>[];
      await for (final entity in cacheDir.list(
        recursive: false,
        followLinks: false,
      )) {
        if (entity is File && entity.path.endsWith('.png')) {
          final st = await entity.stat();
          pngFiles.add((file: entity, modified: st.modified));
        }
      }
      if (pngFiles.length <= _maxDiskEntries) return;
      pngFiles.sort((a, b) => a.modified.compareTo(b.modified));
      var toDelete = pngFiles.length - _maxDiskEntries;
      for (final entry in pngFiles) {
        if (toDelete <= 0) break;
        if (entry.file.path == keepPath) continue;
        try {
          await entry.file.delete();
          toDelete--;
        } catch (_) {}
      }
    } catch (_) {}
  }

  static Future<Uint8List?> _normalizeBytesToSquarePng(
    Uint8List sourceBytes, {
    required bool forceEncodeIfSquare,
  }) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(sourceBytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final srcW = descriptor.width;
      final srcH = descriptor.height;
      if (srcW <= 0 || srcH <= 0) return null;

      final minSide = math.min(srcW, srcH);
      final maxSide = math.max(srcW, srcH);
      final isAlreadySquare = maxSide <= minSide * _squareAspectTolerance;
      if (isAlreadySquare && !forceEncodeIfSquare) {
        return null;
      }

      // Constrain only the shorter axis when downscaling so aspect ratio is
      // strictly preserved prior to center-cropping.
      final targetSize = math.min(minSide, maxSquareSize);
      if (minSide > targetSize) {
        if (srcW >= srcH) {
          codec = await descriptor.instantiateCodec(targetHeight: targetSize);
        } else {
          codec = await descriptor.instantiateCodec(targetWidth: targetSize);
        }
      } else {
        codec = await descriptor.instantiateCodec();
      }

      final frame = await codec.getNextFrame();
      image = frame.image;
      final decW = image.width;
      final decH = image.height;
      if (decW <= 0 || decH <= 0) return null;

      final byteData = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      if (byteData == null) return null;

      final cropSide = math.min(decW, decH);
      final srcRgba = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      final croppedRgba = cropCenterSquareRgba(
        srcRgba,
        srcWidth: decW,
        srcHeight: decH,
      );
      return encodeRgbaToPng(croppedRgba, cropSide, cropSide);
    } catch (e) {
      _log.d('Failed to normalize MPRIS artwork bytes: $e');
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  /// Extracts a centered `side x side` square from unassociated RGBA pixels of
  /// dimensions [srcWidth] by [srcHeight], where `side = min(srcWidth, srcHeight)`.
  @visibleForTesting
  static Uint8List cropCenterSquareRgba(
    Uint8List srcRgba, {
    required int srcWidth,
    required int srcHeight,
  }) {
    final side = math.min(srcWidth, srcHeight);
    if (srcWidth == side && srcHeight == side) {
      return srcRgba;
    }
    final offsetX = (srcWidth - side) ~/ 2;
    final offsetY = (srcHeight - side) ~/ 2;
    final dst = Uint8List(side * side * 4);
    final srcRowBytes = srcWidth * 4;
    final dstRowBytes = side * 4;
    for (var y = 0; y < side; y++) {
      final srcStart = (offsetY + y) * srcRowBytes + offsetX * 4;
      final dstStart = y * dstRowBytes;
      dst.setRange(dstStart, dstStart + dstRowBytes, srcRgba, srcStart);
    }
    return dst;
  }

  static const List<int> _pngSignature = <int>[
    137,
    80,
    78,
    71,
    13,
    10,
    26,
    10,
  ];
  static const List<int> _ihdrType = <int>[73, 72, 68, 82];
  static const List<int> _idatType = <int>[73, 68, 65, 84];
  static const List<int> _iendType = <int>[73, 69, 78, 68];

  static final Uint32List _crcTable = _buildCrcTable();

  static Uint32List _buildCrcTable() {
    final table = Uint32List(256);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[n] = c;
    }
    return table;
  }

  static int _crc32(List<int> typeBytes, Uint8List data) {
    var c = 0xffffffff;
    for (final b in typeBytes) {
      c = _crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
    }
    for (var i = 0; i < data.length; i++) {
      c = _crcTable[(c ^ data[i]) & 0xff] ^ (c >>> 8);
    }
    return (c ^ 0xffffffff) & 0xffffffff;
  }

  static void _appendChunk(
    BytesBuilder builder,
    List<int> typeBytes,
    Uint8List data,
  ) {
    final header = ByteData(8);
    header.setUint32(0, data.length, Endian.big);
    builder.add(header.buffer.asUint8List(0, 4));
    builder.add(typeBytes);
    builder.add(data);
    final crcBytes = ByteData(4);
    crcBytes.setUint32(0, _crc32(typeBytes, data), Endian.big);
    builder.add(crcBytes.buffer.asUint8List());
  }

  /// Encodes unassociated 8-bit [rgba] pixel data of size [width] by [height]
  /// into an RFC 2083 RGBA PNG byte buffer.
  @visibleForTesting
  static Uint8List encodeRgbaToPng(Uint8List rgba, int width, int height) {
    final rowBytes = width * 4;
    final rawScanlines = Uint8List(height * (1 + rowBytes));
    for (var y = 0; y < height; y++) {
      final dstOffset = y * (1 + rowBytes);
      rawScanlines[dstOffset] = 0;
      rawScanlines.setRange(
        dstOffset + 1,
        dstOffset + 1 + rowBytes,
        rgba,
        y * rowBytes,
      );
    }

    final compressed = Uint8List.fromList(
      ZLibEncoder(level: 3).convert(rawScanlines),
    );

    final ihdrData = ByteData(13)
      ..setUint32(0, width, Endian.big)
      ..setUint32(4, height, Endian.big)
      ..setUint8(8, 8)
      ..setUint8(9, 6)
      ..setUint8(10, 0)
      ..setUint8(11, 0)
      ..setUint8(12, 0);

    final out = BytesBuilder(copy: false);
    out.add(_pngSignature);
    _appendChunk(out, _ihdrType, ihdrData.buffer.asUint8List());
    _appendChunk(out, _idatType, compressed);
    _appendChunk(out, _iendType, Uint8List(0));
    return out.toBytes();
  }
}
