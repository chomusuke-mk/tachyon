import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:tachyon/features/library/presentation/controllers/library_controller.dart';
import 'package:tachyon/features/locales/presentation/controllers/locale_controller.dart';
import 'package:tachyon/features/settings/presentation/controllers/settings_controller.dart';
import 'package:tachyon/core/platform/permission_utils.dart';

/// Shows [child] once every required runtime permission is granted.
///
/// Until all permissions are granted, displays a prompt screen to request them.
/// When permissions transition from missing to granted, registers the default
/// music folder if the folder list has never been set and scans the library.
class PermissionsGate extends StatefulWidget {
  /// Widget displayed once all required permissions are granted.
  final Widget child;

  /// Whether required permissions are already granted when the widget mounts.
  final bool initiallyGranted;

  /// Optional callback invoked once all required runtime permissions are granted.
  final VoidCallback? onGranted;

  /// Creates a [PermissionsGate] wrapping [child].
  const PermissionsGate({
    super.key,
    required this.child,
    this.initiallyGranted = true,
    this.onGranted,
  });

  @override
  State<PermissionsGate> createState() => _PermissionsGateState();
}

class _PermissionsGateState extends State<PermissionsGate>
    with WidgetsBindingObserver {
  late bool _enteredShell = widget.initiallyGranted;
  final Map<AppPermission, bool> _granted = {};
  final Map<AppPermission, bool> _permanentlyDenied = {};
  bool _showVideoPermission = false;
  bool _busy = false;
  bool _completing = false;

  List<AppPermission> get _visiblePermissions => [
    AppPermission.music,
    if (_showVideoPermission) AppPermission.video,
  ];

  bool get _requiredGranted => AppPermission.values
      .where((p) => p.isRequired)
      .every((p) => _granted[p] ?? false);

  bool get _allVisibleGranted =>
      _visiblePermissions.every((p) => _granted[p] ?? false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!_enteredShell) _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_enteredShell) _refresh();
  }

  Future<void> _refresh() async {
    _showVideoPermission =
        await PermissionUtils.isSeparateVideoPermissionSupported();
    for (final permission in _visiblePermissions) {
      final isGranted = await PermissionUtils.isGranted(permission);
      _granted[permission] = isGranted;
      _permanentlyDenied[permission] = !isGranted
          ? await PermissionUtils.isPermanentlyDenied(permission)
          : false;
    }
    if (!mounted) return;
    if (_allVisibleGranted) {
      await _completeAndEnter();
    } else {
      setState(() {});
    }
  }

  Future<void> _completeAndEnter() async {
    if (_enteredShell || _completing) return;
    _completing = true;
    try {
      final settings = context.read<SettingsController>();
      final library = context.read<LibraryController>();
      await settings.ensureDefaultMusicDirectory();
      if (!mounted) return;
      widget.onGranted?.call();
      setState(() => _enteredShell = true);
      library.loadLibrary(autoScan: true);
    } finally {
      _completing = false;
    }
  }

  Future<void> _onAction(AppPermission permission) async {
    if (_busy) return;
    _busy = true;
    try {
      if (_permanentlyDenied[permission] ?? false) {
        await PermissionUtils.openSettings();
      } else {
        await PermissionUtils.request(permission);
      }
    } finally {
      _busy = false;
    }
    if (mounted) {
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_enteredShell) return widget.child;

    final strings = context.watch<LocaleController>().localeStrings;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 88,
                    height: 88,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          scheme.primaryContainer,
                          scheme.tertiaryContainer,
                        ],
                      ),
                    ),
                    child: Icon(
                      Icons.library_music_rounded,
                      size: 44,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 28),
                  Text(
                    strings.permTitle,
                    textAlign: TextAlign.center,
                    style: textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    strings.permSubtitle,
                    textAlign: TextAlign.center,
                    style: textTheme.bodyLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 32),
                  _PermissionCard(
                    key: const Key('perm_card_music'),
                    icon: Icons.audio_file_rounded,
                    title: strings.permMusicTitle,
                    description: strings.permMusicDesc,
                    granted: _granted[AppPermission.music] ?? false,
                    permanentlyDenied:
                        _permanentlyDenied[AppPermission.music] ?? false,
                    onPressed: () => _onAction(AppPermission.music),
                  ),
                  if (_showVideoPermission) ...[
                    const SizedBox(height: 12),
                    _PermissionCard(
                      key: const Key('perm_card_video'),
                      icon: Icons.video_file_rounded,
                      title: strings.permVideoTitle,
                      description: strings.permVideoDesc,
                      isOptional: true,
                      granted: _granted[AppPermission.video] ?? false,
                      permanentlyDenied:
                          _permanentlyDenied[AppPermission.video] ?? false,
                      onPressed: () => _onAction(AppPermission.video),
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        key: const Key('perm_btn_continue'),
                        onPressed:
                            _requiredGranted && !_busy ? _completeAndEnter : null,
                        child: Text(strings.permContinue),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PermissionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;
  final bool isOptional;
  final bool granted;
  final bool permanentlyDenied;
  final VoidCallback onPressed;

  const _PermissionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.isOptional = false,
    required this.granted,
    required this.permanentlyDenied,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final strings = context.watch<LocaleController>().localeStrings;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: granted
              ? scheme.primary.withValues(alpha: 0.5)
              : Colors.transparent,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: scheme.secondaryContainer,
                  foregroundColor: scheme.onSecondaryContainer,
                  child: Icon(icon),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              style: textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (isOptional) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                strings.permOptionalBadge,
                                style: textTheme.labelSmall?.copyWith(
                                  color: scheme.onSecondaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        description,
                        style: textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (permanentlyDenied && !granted) ...[
              const SizedBox(height: 10),
              Text(
                strings.permDeniedHint,
                style: textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: granted
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.check_circle_rounded,
                          size: 20,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          strings.permGranted,
                          style: textTheme.labelLarge?.copyWith(
                            color: scheme.primary,
                          ),
                        ),
                      ],
                    )
                  : FilledButton.tonal(
                      onPressed: onPressed,
                      child: Text(
                        permanentlyDenied
                            ? strings.permOpenSettings
                            : strings.permGrantAccess,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
