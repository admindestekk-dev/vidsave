import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/app_localizations.dart';
import 'package:vid_downloader_app/auth_service.dart';
import 'package:vid_downloader_app/backend_media_resolver.dart';
import 'package:vid_downloader_app/backend_settings.dart';
import 'package:vid_downloader_app/more_screen.dart';

class _FakeSettingsStore implements BackendSettingsStore {
  @override
  Future<BackendSettings> load() async => const BackendSettings(
    baseUrl: 'https://example.test',
    apiKey: 'test-key',
  );

  @override
  Future<void> save(BackendSettings settings) async {}
}
class _FakeResolver extends Fake implements BackendMediaResolver {}

class _MemoryTokenStore implements AuthTokenStore {
  String? token;
  String? userId;
  Future<String?> Function()? readUserIdOverride;

  @override
  Future<void> clearToken() async {
    token = null;
    userId = null;
  }

  @override
  Future<String?> readToken() async => token;

  @override
  Future<String?> readUserId() async =>
      readUserIdOverride == null ? userId : readUserIdOverride!();

  @override
  Future<void> saveToken(String value) async => token = value;

  @override
  Future<void> saveUserId(String value) async => userId = value;
}

Widget _buildMoreScreenApp({required AuthService authService}) {
  return MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('tr'),
    home: Scaffold(
      body: MoreScreen(
        store: _FakeSettingsStore(),
        resolver: _FakeResolver(),
        authService: authService,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'Support & Contact section shows dynamic User ID, copies to clipboard on tap with SnackBar, and renders email tile',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tokenStore = _MemoryTokenStore();
      await tokenStore.saveToken('jwt-session-abc');
      await tokenStore.saveUserId('user-pro-999-uuid');

      final authService = AuthService(
        settingsStore: _FakeSettingsStore(),
        tokenStore: tokenStore,
      );

      // Intercept system clipboard
      String? copiedClipboardText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall methodCall) async {
          if (methodCall.method == 'Clipboard.setData') {
            final args = methodCall.arguments as Map<dynamic, dynamic>;
            copiedClipboardText = args['text'] as String?;
            return null;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      await tester.pumpWidget(_buildMoreScreenApp(authService: authService));
      await tester.pumpAndSettle();

      // 1. Destek Kodu / Kullanıcı Kimliği başlığını ve kullanıcının ID'sini doğrula
      final supportCodeTitle = find.text('Kullanıcı Kimliğiniz (ID)');
      expect(supportCodeTitle, findsOneWidget);
      await tester.ensureVisible(supportCodeTitle);

      expect(find.text('user-pro-999-uuid'), findsOneWidget);

      // 2. Destek Kodu satırına tıkla ve panoya kopyalama ile SnackBar'ı doğrula
      await tester.tap(supportCodeTitle);
      await tester.pumpAndSettle();

      expect(copiedClipboardText, 'user-pro-999-uuid');
      expect(find.text('Destek kodu panoya kopyalandı!'), findsOneWidget);

      // 3. E-posta iletişim butonunu (ListTile) doğrula
      final emailTileTitle = find.text('Bize Ulaşın / Destek Alın');
      expect(emailTileTitle, findsOneWidget);
      expect(find.text('admindestekk@gmail.com'), findsOneWidget);
      expect(find.byIcon(Icons.mail_outline_rounded), findsOneWidget);
    },
  );

  testWidgets('support actions wait for the real ID and prepare an email', (
    tester,
  ) async {
    final id = Completer<String?>();
    final tokenStore = _MemoryTokenStore()
      ..token = 'session'
      ..readUserIdOverride = () => id.future;
    final authService = AuthService(
      settingsStore: _FakeSettingsStore(),
      tokenStore: tokenStore,
    );
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    String? launchedUrl;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      launcher,
      (call) async {
        if (call.method == 'launch') {
          launchedUrl = (call.arguments as Map)['url'] as String;
          return true;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, null);
    });

    await tester.pumpWidget(_buildMoreScreenApp(authService: authService));
    await tester.pump();
    expect(find.text('Destek kodu yükleniyor…'), findsOneWidget);
    final idTile = find.ancestor(
      of: find.text('Kullanıcı Kimliğiniz (ID)'),
      matching: find.byType(ListTile),
    );
    final emailTile = find.ancestor(
      of: find.text('Bize Ulaşın / Destek Alın'),
      matching: find.byType(ListTile),
    );
    expect(tester.widget<ListTile>(idTile).onTap, isNull);
    expect(tester.widget<ListTile>(emailTile).onTap, isNull);

    id.complete('user-123');
    await tester.pumpAndSettle();
    await tester.ensureVisible(emailTile);
    await tester.tap(emailTile);
    await tester.pumpAndSettle();
    final uri = Uri.parse(launchedUrl!);
    expect(uri.scheme, 'mailto');
    expect(uri.path, 'admindestekk@gmail.com');
    expect(uri.queryParameters['subject'], '[VidSave Destek - ID: user-123]');
    expect(uri.queryParameters['body'], contains('Kullanıcı ID / Destek Kodu: user-123'));
    expect(uri.query, isNot(contains('+')));
  });

  testWidgets('failed ID load allows email without a fake ID and retry', (
    tester,
  ) async {
    final tokenStore = _MemoryTokenStore()
      ..token = 'session'
      ..userId = 'recovered-user'
      ..readUserIdOverride = () async => throw StateError('storage failure');
    final authService = AuthService(
      settingsStore: _FakeSettingsStore(),
      tokenStore: tokenStore,
    );
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    String? launchedUrl;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      launcher,
      (call) async {
        if (call.method == 'launch') {
          launchedUrl = (call.arguments as Map)['url'] as String;
          return true;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, null);
    });

    await tester.pumpWidget(_buildMoreScreenApp(authService: authService));
    await tester.pumpAndSettle();
    expect(find.text('Destek kodu alınamadı. Tekrar deneyin.'), findsOneWidget);
    final idTile = find.ancestor(
      of: find.text('Kullanıcı Kimliğiniz (ID)'),
      matching: find.byType(ListTile),
    );
    expect(tester.widget<ListTile>(idTile).onTap, isNull);

    final emailTitle = find.text('Bize Ulaşın / Destek Alın');
    await tester.ensureVisible(emailTitle);
    await tester.tap(emailTitle);
    await tester.pumpAndSettle();
    final uri = Uri.parse(launchedUrl!);
    expect(uri.queryParameters['subject'], '[VidSave Destek]');
    expect(uri.queryParameters['body'], contains('Destek kodu alınamadı.'));

    final retry = find.byTooltip('Destek kodunu yeniden yükle');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('Destek kodu alınamadı. Tekrar deneyin.'), findsOneWidget);

    tokenStore.readUserIdOverride = null;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('recovered-user'), findsOneWidget);
  });

  testWidgets('email address is copied when no mail app is available', (
    tester,
  ) async {
    final tokenStore = _MemoryTokenStore()
      ..token = 'session'
      ..userId = 'user-123';
    final authService = AuthService(
      settingsStore: _FakeSettingsStore(),
      tokenStore: tokenStore,
    );
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      launcher,
      (call) async => call.method == 'launch' ? false : null,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, null);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(_buildMoreScreenApp(authService: authService));
    await tester.pumpAndSettle();
    final emailTitle = find.text('Bize Ulaşın / Destek Alın');
    await tester.ensureVisible(emailTitle);
    await tester.tap(emailTitle);
    await tester.pumpAndSettle();
    expect(copied, 'admindestekk@gmail.com');
    expect(find.textContaining('E-posta uygulaması açılamadı.'), findsOneWidget);
  });
}
