import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jsonc/jsonc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tachyon/core/platform/permission_utils.dart';
import 'package:tachyon/core/store/library_store.dart';
import 'package:tachyon/features/library/presentation/controllers/library_controller.dart';
import 'package:tachyon/features/locales/data/locale_repository.dart';
import 'package:tachyon/features/locales/domain/locale.dart';
import 'package:tachyon/features/locales/presentation/controllers/locale_controller.dart';
import 'package:tachyon/features/permissions/presentation/permissions_gate.dart';
import 'package:tachyon/features/settings/data/settings_repository.dart';
import 'package:tachyon/features/settings/presentation/controllers/settings_controller.dart';
import 'package:tachyon/features/settings/presentation/widgets/music_sources_section.dart';

class _FileLocaleRepo extends LocaleRepository {
  @override
  Future<Map<String, String>> getLocaleStrings(String localeCode) async {
    final file = File('i18n/$localeCode.jsonc');
    final decoded =
        jsoncDecode(await file.readAsString()) as Map<String, dynamic>;
    return decoded.map((k, v) => MapEntry(k, v.toString()));
  }
}

class _TestSettingsController extends SettingsController {
  int ensureDefaultCalls = 0;

  _TestSettingsController({required super.repository});

  @override
  Future<bool> ensureDefaultMusicDirectory() async {
    ensureDefaultCalls++;
    return false;
  }
}

class _SpyLibraryController extends LibraryController {
  int loadLibraryCalls = 0;
  int scanDirectoriesCalls = 0;

  _SpyLibraryController({
    required super.settingsRepository,
    required LibraryStore super.store,
  });

  @override
  Future<void> loadLibrary({bool autoScan = true}) async {
    loadLibraryCalls++;
  }

  @override
  Future<void> scanDirectories() async {
    scanDirectoriesCalls++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LocaleController localeController;
  late SettingsRepository settingsRepo;
  late LibraryStore store;
  late _TestSettingsController settingsController;
  late _SpyLibraryController libraryController;

  setUp(() async {
    PermissionUtils.resetTestOverrides();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    settingsRepo = SettingsRepository(prefs);
    store = LibraryStore();
    settingsController = _TestSettingsController(repository: settingsRepo);
    await settingsController.init();
    libraryController = _SpyLibraryController(
      settingsRepository: settingsRepo,
      store: store,
    );
    localeController = LocaleController(_FileLocaleRepo(), 'en');
    await localeController.whenReady;
  });

  tearDown(() {
    PermissionUtils.resetTestOverrides();
    libraryController.dispose();
    settingsController.dispose();
    store.dispose();
    localeController.dispose();
  });

  Widget wrapWithProviders(Widget child) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<LocaleController>.value(value: localeController),
        ChangeNotifierProvider<SettingsController>.value(
          value: settingsController,
        ),
        ChangeNotifierProvider<LibraryController>.value(
          value: libraryController,
        ),
      ],
      child: MaterialApp(home: Scaffold(body: child)),
    );
  }

  group('Localization Sync', () {
    test('English and Spanish locale files include all AppStringKey keys', () async {
      for (final code in ['en', 'es']) {
        final raw = await File('i18n/$code.jsonc').readAsString();
        final map = (jsoncDecode(raw) as Map<String, dynamic>).map(
          (k, v) => MapEntry(k, v.toString()),
        );
        final keySet = AppStringKey();
        await keySet.updateFromJson(map, assertAllKeysPresent: true);
        expect(keySet.permVideoTitle, isNotEmpty);
        expect(keySet.permVideoDesc, isNotEmpty);
        expect(keySet.permOptionalBadge, isNotEmpty);
      }
    });
  });

  group('PermissionUtils Unit Tests', () {
    test(
      'areRequiredGranted ignores optional video permission while areAllGranted requires all',
      () async {
        PermissionUtils.isRuntimeRequiredOverride = true;
        PermissionUtils.androidSdkIntOverride = 33;
        PermissionUtils.isGrantedOverride = (p) async =>
            p == AppPermission.music;

        expect(await PermissionUtils.areRequiredGranted(), isTrue);
        expect(await PermissionUtils.areAllGranted(), isFalse);

        PermissionUtils.isGrantedOverride = (p) async =>
            p == AppPermission.video;
        expect(await PermissionUtils.areRequiredGranted(), isFalse);
        expect(await PermissionUtils.areAllGranted(), isFalse);
      },
    );

    test(
      'isSeparateVideoPermissionSupported is true only on Android API 33+',
      () async {
        PermissionUtils.isRuntimeRequiredOverride = true;
        PermissionUtils.androidSdkIntOverride = 33;
        expect(
          await PermissionUtils.isSeparateVideoPermissionSupported(),
          isTrue,
        );

        PermissionUtils.androidSdkIntOverride = 32;
        expect(
          await PermissionUtils.isSeparateVideoPermissionSupported(),
          isFalse,
        );

        PermissionUtils.isRuntimeRequiredOverride = false;
        PermissionUtils.androidSdkIntOverride = 33;
        expect(
          await PermissionUtils.isSeparateVideoPermissionSupported(),
          isFalse,
        );
      },
    );
  });

  group('PermissionsGate Widget Tests', () {
    testWidgets(
      'Android 13+: shows optional video card, enables Continue after music grant, and enters shell when skipping video',
      (tester) async {
        final grantedState = <AppPermission, bool>{
          AppPermission.music: false,
          AppPermission.video: false,
        };
        PermissionUtils.isRuntimeRequiredOverride = true;
        PermissionUtils.androidSdkIntOverride = 33;
        PermissionUtils.isGrantedOverride = (p) async =>
            grantedState[p] ?? false;
        PermissionUtils.isPermanentlyDeniedOverride = (_) async => false;
        PermissionUtils.requestOverride = (p) async {
          if (p == AppPermission.music) grantedState[p] = true;
          return grantedState[p] ?? false;
        };

        var onGrantedCalls = 0;
        await tester.pumpWidget(
          wrapWithProviders(
            PermissionsGate(
              initiallyGranted: false,
              onGranted: () => onGrantedCalls++,
              child: const Text('MAIN_SHELL'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('perm_card_music')), findsOneWidget);
        expect(find.byKey(const Key('perm_card_video')), findsOneWidget);
        expect(
          find.text(localeController.localeStrings.permOptionalBadge),
          findsOneWidget,
        );
        final continueFinder = find.byKey(const Key('perm_btn_continue'));
        expect(continueFinder, findsOneWidget);
        expect(
          tester.widget<FilledButton>(continueFinder).onPressed,
          isNull,
        );
        expect(find.text('MAIN_SHELL'), findsNothing);

        // Grant required music permission; gate stays open so user can optionally allow video or skip.
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('perm_card_music')),
            matching: find.text(localeController.localeStrings.permGrantAccess),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('MAIN_SHELL'), findsNothing);
        expect(
          tester.widget<FilledButton>(continueFinder).onPressed,
          isNotNull,
        );

        // Tap Continue without granting video permission.
        await tester.ensureVisible(continueFinder);
        await tester.pumpAndSettle();
        await tester.tap(continueFinder);
        await tester.pumpAndSettle();

        expect(find.text('MAIN_SHELL'), findsOneWidget);
        expect(onGrantedCalls, equals(1));
        expect(settingsController.ensureDefaultCalls, equals(1));
        expect(libraryController.loadLibraryCalls, equals(1));
      },
    );

    testWidgets(
      'Android 13+: permanently denied video shows hint while still allowing Continue after music grant',
      (tester) async {
        final grantedState = <AppPermission, bool>{
          AppPermission.music: true,
          AppPermission.video: false,
        };
        final permDeniedState = <AppPermission, bool>{
          AppPermission.music: false,
          AppPermission.video: false,
        };
        PermissionUtils.isRuntimeRequiredOverride = true;
        PermissionUtils.androidSdkIntOverride = 33;
        PermissionUtils.isGrantedOverride = (p) async =>
            grantedState[p] ?? false;
        PermissionUtils.isPermanentlyDeniedOverride = (p) async =>
            permDeniedState[p] ?? false;
        PermissionUtils.requestOverride = (p) async {
          if (p == AppPermission.video) {
            permDeniedState[p] = true;
          }
          return false;
        };

        await tester.pumpWidget(
          wrapWithProviders(
            const PermissionsGate(
              initiallyGranted: false,
              child: Text('MAIN_SHELL'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('perm_card_video')),
            matching: find.text(localeController.localeStrings.permGrantAccess),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(const Key('perm_card_video')),
            matching: find.text(localeController.localeStrings.permDeniedHint),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('perm_card_video')),
            matching: find.text(
              localeController.localeStrings.permOpenSettings,
            ),
          ),
          findsOneWidget,
        );

        final continueBtn = find.byKey(const Key('perm_btn_continue'));
        expect(tester.widget<FilledButton>(continueBtn).onPressed, isNotNull);
        await tester.ensureVisible(continueBtn);
        await tester.pumpAndSettle();
        await tester.tap(continueBtn);
        await tester.pumpAndSettle();

        expect(find.text('MAIN_SHELL'), findsOneWidget);
      },
    );

    testWidgets(
      'Android 13+: granting both music and video automatically enters the main shell',
      (tester) async {
        final grantedState = <AppPermission, bool>{
          AppPermission.music: true,
          AppPermission.video: false,
        };
        PermissionUtils.isRuntimeRequiredOverride = true;
        PermissionUtils.androidSdkIntOverride = 33;
        PermissionUtils.isGrantedOverride = (p) async =>
            grantedState[p] ?? false;
        PermissionUtils.isPermanentlyDeniedOverride = (_) async => false;
        PermissionUtils.requestOverride = (p) async {
          grantedState[p] = true;
          return true;
        };

        var onGrantedCalls = 0;
        await tester.pumpWidget(
          wrapWithProviders(
            PermissionsGate(
              initiallyGranted: false,
              onGranted: () => onGrantedCalls++,
              child: const Text('MAIN_SHELL'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('perm_card_video')),
            matching: find.text(localeController.localeStrings.permGrantAccess),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('MAIN_SHELL'), findsOneWidget);
        expect(onGrantedCalls, equals(1));
      },
    );

    testWidgets(
      'Android 12 (API 32): hides separate video card and enters automatically on music grant',
      (tester) async {
        final grantedState = <AppPermission, bool>{
          AppPermission.music: false,
          AppPermission.video: false,
        };
        PermissionUtils.isRuntimeRequiredOverride = true;
        PermissionUtils.androidSdkIntOverride = 32;
        PermissionUtils.isGrantedOverride = (p) async =>
            grantedState[p] ?? false;
        PermissionUtils.isPermanentlyDeniedOverride = (_) async => false;
        PermissionUtils.requestOverride = (p) async {
          grantedState[p] = true;
          return true;
        };

        await tester.pumpWidget(
          wrapWithProviders(
            const PermissionsGate(
              initiallyGranted: false,
              child: Text('MAIN_SHELL'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('perm_card_music')), findsOneWidget);
        expect(find.byKey(const Key('perm_card_video')), findsNothing);
        expect(find.byKey(const Key('perm_btn_continue')), findsNothing);

        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('perm_card_music')),
            matching: find.text(localeController.localeStrings.permGrantAccess),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('MAIN_SHELL'), findsOneWidget);
      },
    );
  });

  group('MusicSourcesSection Optional Video Permission Card', () {
    testWidgets(
      'Android 13+: renders optional video card in Settings and rescans when granted',
      (tester) async {
        var videoGranted = false;
        PermissionUtils.isRuntimeRequiredOverride = true;
        PermissionUtils.androidSdkIntOverride = 33;
        PermissionUtils.isGrantedOverride = (p) async =>
            p == AppPermission.video ? videoGranted : true;
        PermissionUtils.isPermanentlyDeniedOverride = (_) async => false;
        PermissionUtils.requestOverride = (p) async {
          if (p == AppPermission.video) videoGranted = true;
          return true;
        };

        await tester.pumpWidget(
          wrapWithProviders(
            SingleChildScrollView(
              child: MusicSourcesSection(
                settings: settingsController,
                strings: localeController.localeStrings,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('settings_optional_video_permission')),
          findsOneWidget,
        );
        final grantBtn = find.byKey(const Key('btn_grant_video_permission'));
        expect(grantBtn, findsOneWidget);
        expect(libraryController.scanDirectoriesCalls, equals(0));

        await tester.tap(grantBtn);
        await tester.pumpAndSettle();

        expect(grantBtn, findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('settings_optional_video_permission')),
            matching: find.text(localeController.localeStrings.permGranted),
          ),
          findsOneWidget,
        );
        expect(libraryController.scanDirectoriesCalls, equals(1));
      },
    );

    testWidgets(
      'Desktop & Android 12: hides optional video card in Settings',
      (tester) async {
        PermissionUtils.isRuntimeRequiredOverride = false;
        await tester.pumpWidget(
          wrapWithProviders(
            SingleChildScrollView(
              child: MusicSourcesSection(
                settings: settingsController,
                strings: localeController.localeStrings,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings_optional_video_permission')),
          findsNothing,
        );

        PermissionUtils.isRuntimeRequiredOverride = true;
        PermissionUtils.androidSdkIntOverride = 32;
        await tester.pumpWidget(
          wrapWithProviders(
            SingleChildScrollView(
              key: const ValueKey('api32'),
              child: MusicSourcesSection(
                settings: settingsController,
                strings: localeController.localeStrings,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings_optional_video_permission')),
          findsNothing,
        );
      },
    );
  });
}
