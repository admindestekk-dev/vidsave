import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/backend_media_resolver.dart';
import 'package:vid_downloader_app/backend_settings.dart';
import 'package:vid_downloader_app/more_screen.dart';

class _FakeSettingsStore implements BackendSettingsStore {
  @override
  Future<BackendSettings> load() async =>
      BackendSettings.fromInput(baseUrl: 'https://example.test', apiKey: '');

  @override
  Future<void> save(BackendSettings value) async {}
}

class _FakeResolver extends Fake implements BackendMediaResolver {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vidsave/external_app_download_overlay');
  const permissionChannel = MethodChannel('flutter.baseflow.com/permissions/methods');

  late bool canDrawOverlays;
  late bool hasUsageAccess;
  late bool enabled;
  late bool notificationsEnabled;
  late bool ignoringBatteryOptimizations;
  late List<String> methods;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    canDrawOverlays = false;
    hasUsageAccess = false;
    enabled = false;
    notificationsEnabled = true;
    ignoringBatteryOptimizations = true;
    methods = [];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionChannel, (call) async {
          switch (call.method) {
            case 'checkPermissionStatus':
              return 1;
            case 'requestPermissions':
              return {for (final p in call.arguments as List) p as int: 1};
            default:
              return null;
          }
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          methods.add(call.method);
          switch (call.method) {
            case 'getStatus':
              return {
                'canDrawOverlays': canDrawOverlays,
                'hasUsageAccess': hasUsageAccess,
                'enabled': enabled,
                'notificationsEnabled': notificationsEnabled,
              };
            case 'start':
              enabled = true;
              return null;
            case 'isIgnoringBatteryOptimizations':
              return ignoringBatteryOptimizations;
            case 'openBatteryOptimizationSettings':
              return null;
            default:
              return null;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('enables immediately on the first permission grant', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final store = _FakeSettingsStore();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MoreScreen(store: store, resolver: _FakeResolver()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final switchFinder = find.byKey(
        const ValueKey('external_app_download_overlay_switch'),
      );
      await tester.ensureVisible(switchFinder);
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();
      expect(
        methods.where((method) => method == 'requestNextPermission').length,
        1,
      );

      // Kullanıcı ilk izni (canDrawOverlays) onaylayıp uygulamaya geri döndüğünde
      // ikinci bir izin istemeden doğrudan etkinleşmelidir.
      canDrawOverlays = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(
        methods.where((method) => method == 'requestNextPermission').length,
        1,
      );
      expect(methods, contains('start'));
      expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('warns when overlay notifications are disabled and opens settings', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    canDrawOverlays = true;
    enabled = true;
    notificationsEnabled = false;
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MoreScreen(store: _FakeSettingsStore(), resolver: _FakeResolver()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final settings = find.text('Bildirim Ayarları');
      await tester.ensureVisible(settings);
      expect(find.textContaining('Bildirim kapalı'), findsOneWidget);
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(methods, contains('openNotificationSettings'));

      notificationsEnabled = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Bildirim Ayarları'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('offers battery settings when first enabling the overlay', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    canDrawOverlays = true;
    ignoringBatteryOptimizations = false;
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MoreScreen(
              store: _FakeSettingsStore(),
              resolver: _FakeResolver(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final switchFinder = find.byKey(
        const ValueKey('external_app_download_overlay_switch'),
      );
      await tester.ensureVisible(switchFinder);
      await tester.tap(switchFinder);
      await tester.pump();

      expect(find.text('Battery settings'), findsOneWidget);
      await tester.tap(find.text('Open battery settings'));
      await tester.pumpAndSettle();

      expect(methods, contains('openBatteryOptimizationSettings'));
      expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
