import 'package:flutter/services.dart';
import 'package:tachyon/core/logging/app_logger.dart';

/// Platform MethodChannel bridge receiving initial and warm-start file-open
/// intents, forwarded CLI launches, and OS "Open with..." requests.
class ExternalOpenBridge {
  static const _log = ScopedLogger('ExternalOpenBridge');

  /// MethodChannel name shared across Linux, Windows, macOS, and Android runners.
  static const String channelName = 'dev.chomusuke.tachyon/external_open';

  final MethodChannel _channel;
  Future<void> Function(List<String> paths)? _onFilesOpened;
  bool _initialized = false;

  /// Creates an [ExternalOpenBridge], optionally backed by a custom [channel] for tests.
  ExternalOpenBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  /// Registers [onFilesOpened] for warm-start open events and fetches any
  /// initial paths queued by the native runner prior to Dart startup.
  Future<List<String>> initialize({
    required Future<void> Function(List<String> paths) onFilesOpened,
  }) async {
    _onFilesOpened = onFilesOpened;
    if (!_initialized) {
      _channel.setMethodCallHandler(_handleMethodCall);
      _initialized = true;
    }

    try {
      final raw = await _channel.invokeListMethod<dynamic>('getInitialFiles');
      if (raw == null || raw.isEmpty) return const [];
      final paths = _extractStringList(raw);
      _log.d('Received ${paths.length} initial file(s) from native runner');
      return paths;
    } on MissingPluginException {
      return const [];
    } catch (e, st) {
      _log.w('Failed to query initial external files: $e');
      _log.vLazy(() => '$st');
      return const [];
    }
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'onExternalFilesOpened':
        final paths = _extractStringList(call.arguments);
        _log.d('Warm-start external open received (${paths.length} path(s))');
        if (paths.isNotEmpty) {
          await _onFilesOpened?.call(paths);
        }
        return true;
      default:
        throw MissingPluginException(
          'Method ${call.method} is not implemented on ExternalOpenBridge',
        );
    }
  }

  static List<String> _extractStringList(Object? raw) {
    if (raw is! Iterable) return const [];
    final out = <String>[];
    for (final entry in raw) {
      if (entry is String) {
        final trimmed = entry.trim();
        if (trimmed.isNotEmpty) {
          out.add(trimmed);
        }
      }
    }
    return out;
  }

  /// Unregisters the native MethodChannel handler and clears callbacks.
  void dispose() {
    if (_initialized) {
      _channel.setMethodCallHandler(null);
      _initialized = false;
    }
    _onFilesOpened = null;
  }
}
