import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:tachyon/core/storage/persistent_binary_storage.dart';

/// Runtime permissions Tachyon can request on Android.
enum AppPermission {
  /// Required permission to access audio files in the user's local media library.
  music(isRequired: true),

  /// Optional permission to access video containers (such as MKV and WebM)
  /// containing playable audio tracks.
  video(isRequired: false);

  /// Whether this permission must be granted before entering the main app shell.
  final bool isRequired;

  const AppPermission({required this.isRequired});
}

/// Thin wrapper over `permission_handler` that resolves the right platform
/// permission for each [AppPermission]. Only Android requires runtime grants;
/// on every other platform all permissions are reported as granted.
class PermissionUtils {
  PermissionUtils._();

  static int? _cachedAndroidSdkInt;

  /// Optional test override controlling whether runtime permissions are active.
  @visibleForTesting
  static bool? isRuntimeRequiredOverride;

  /// Optional test override supplying the simulated Android API level.
  @visibleForTesting
  static int? androidSdkIntOverride;

  /// Optional test override supplying permission grant status for [AppPermission].
  @visibleForTesting
  static Future<bool> Function(AppPermission permission)? isGrantedOverride;

  /// Optional test override supplying permanent denial status for [AppPermission].
  @visibleForTesting
  static Future<bool> Function(AppPermission permission)?
      isPermanentlyDeniedOverride;

  /// Optional test override handling runtime permission requests.
  @visibleForTesting
  static Future<bool> Function(AppPermission permission)? requestOverride;

  /// Optional test override handling OS application settings navigation.
  @visibleForTesting
  static Future<bool> Function()? openSettingsOverride;

  /// Resets all test overrides and cached platform metadata.
  @visibleForTesting
  static void resetTestOverrides() {
    isRuntimeRequiredOverride = null;
    androidSdkIntOverride = null;
    isGrantedOverride = null;
    isPermanentlyDeniedOverride = null;
    requestOverride = null;
    openSettingsOverride = null;
    _cachedAndroidSdkInt = null;
  }

  /// Whether runtime permission prompts are required on the current platform.
  static bool get isRuntimeRequired =>
      isRuntimeRequiredOverride ??
      (!kIsWeb && PersistentBinaryStorage.isAndroid);

  static Future<int> _getAndroidSdkInt() async {
    final override = androidSdkIntOverride;
    if (override != null) return override;
    return _cachedAndroidSdkInt ??=
        (await DeviceInfoPlugin().androidInfo).version.sdkInt;
  }

  static Future<Permission> _resolve(AppPermission permission) async {
    final sdkInt = await _getAndroidSdkInt();
    switch (permission) {
      case AppPermission.music:
        return sdkInt >= 33 ? Permission.audio : Permission.storage;
      case AppPermission.video:
        return sdkInt >= 33 ? Permission.videos : Permission.storage;
    }
  }

  /// Returns whether a separate optional video media permission prompt applies
  /// on this device (`true` only on Android 13 / API 33+ where `READ_MEDIA_VIDEO`
  /// is distinct from audio storage access).
  static Future<bool> isSeparateVideoPermissionSupported() async {
    if (!isRuntimeRequired) return false;
    return (await _getAndroidSdkInt()) >= 33;
  }

  /// Returns whether [permission] is currently granted.
  static Future<bool> isGranted(AppPermission permission) async {
    if (!isRuntimeRequired) return true;
    final override = isGrantedOverride;
    if (override != null) return override(permission);
    return (await _resolve(permission)).isGranted;
  }

  /// Returns whether [permission] is permanently denied by the user.
  static Future<bool> isPermanentlyDenied(AppPermission permission) async {
    if (!isRuntimeRequired) return false;
    final override = isPermanentlyDeniedOverride;
    if (override != null) return override(permission);
    return (await _resolve(permission)).isPermanentlyDenied;
  }

  /// Returns whether every required [AppPermission] is currently granted.
  ///
  /// Optional permissions such as [AppPermission.video] are excluded so users
  /// who skip video access are not prompted again on launch.
  static Future<bool> areRequiredGranted() async {
    for (final permission in AppPermission.values) {
      if (permission.isRequired && !await isGranted(permission)) return false;
    }
    return true;
  }

  /// Returns whether all [AppPermission] values are currently granted.
  static Future<bool> areAllGranted() async {
    for (final permission in AppPermission.values) {
      if (!await isGranted(permission)) return false;
    }
    return true;
  }

  /// Requests [permission] and returns whether it ended up granted.
  static Future<bool> request(AppPermission permission) async {
    if (!isRuntimeRequired) return true;
    final override = requestOverride;
    if (override != null) return override(permission);
    return (await (await _resolve(permission)).request()).isGranted;
  }

  /// Opens the operating system settings page for this application.
  static Future<bool> openSettings() {
    final override = openSettingsOverride;
    if (override != null) return override();
    return openAppSettings();
  }
}
