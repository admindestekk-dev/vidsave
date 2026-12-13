import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/auth_gate.dart';
import 'package:vid_downloader_app/auth_service.dart';
import 'package:vid_downloader_app/backend_settings.dart';
import 'package:vid_downloader_app/screens/onboarding_screen.dart';

class _MockTokenStore implements AuthTokenStore {
  @override
  Future<void> clearToken() async {}
  @override
  Future<String?> readToken() async => null;
  @override
  Future<String?> readUserId() async => null;
  @override
  Future<void> saveToken(String value) async {}
  @override
  Future<void> saveUserId(String value) async {}
}

class _MockSettingsStore implements BackendSettingsStore {
  @override
  Future<BackendSettings> load() async =>
      const BackendSettings(baseUrl: 'https://api.example.test');
  @override
  Future<void> save(BackendSettings settings) async {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('OnboardingScreen & SharedPreferences Flow', () {
    testWidgets(
      'renders all 4 steps with PageView, Dots and Next/Finish buttons',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: OnboardingScreen(
              homeBuilder: (_) => const Scaffold(body: Text('Home Page')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final overlay = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
        );
        expect(overlay.value.statusBarColor, isNull);
        expect(overlay.value.systemNavigationBarColor, isNull);
        expect(overlay.value.statusBarIconBrightness, Brightness.light);
        expect(overlay.value.systemNavigationBarIconBrightness, Brightness.light);

        // 1. Adım kontrolü
        expect(find.text('ADIM 1'), findsOneWidget);
        expect(find.text('Linki Kopyala'), findsOneWidget);
        expect(
          find.textContaining('Paylaş’a dokun ve Bağlantıyı Kopyala'),
          findsOneWidget,
        );
        expect(find.text('İLERİ'), findsOneWidget);
        expect(find.text('GEÇ'), findsOneWidget);

        // 2. Adıma ilerle
        await tester.tap(find.byKey(const Key('onboarding_action_button')));
        await tester.pumpAndSettle();

        expect(find.text('ADIM 2'), findsOneWidget);
        expect(find.text('Kopyala ve Anında Aç'), findsOneWidget);
        expect(
          find.textContaining('bağlantıyı kopyaladığın an VidSave indirme penceresi'),
          findsOneWidget,
        );
        expect(find.text('İLERİ'), findsOneWidget);

        // 3. Adıma ilerle
        await tester.tap(find.byKey(const Key('onboarding_action_button')));
        await tester.pumpAndSettle();

        expect(find.text('ADIM 3'), findsOneWidget);
        expect(find.text('Formatı Seç ve İndir'), findsOneWidget);
        expect(
          find.textContaining('İndirilenler/VidSave klasörüne kaydedilir'),
          findsOneWidget,
        );
        expect(find.textContaining('4K'), findsNothing);
        expect(find.textContaining('320 kbps'), findsNothing);
        expect(find.text('İLERİ'), findsOneWidget);

        // 4. Adıma ilerle: diğer uygulamalardaki kısayol kurulumu
        await tester.tap(find.byKey(const Key('onboarding_action_button')));
        await tester.pumpAndSettle();

        expect(find.text('ADIM 4 · ANDROID'), findsOneWidget);
        expect(find.text('Diğer Uygulamalarda Otomatik İndir'), findsOneWidget);
        expect(find.text('Tek izinle anında etkinleştir'), findsOneWidget);
        expect(find.textContaining('Bağlantıyı kopyala'), findsOneWidget);
        expect(find.text('BAŞLA'), findsOneWidget);

        // BAŞLA butonuna tıklandığında SharedPreferences kaydedilir ve ana sayfaya geçilir
        await tester.tap(find.byKey(const Key('onboarding_action_button')));
        await tester.pumpAndSettle();

        expect(find.text('Home Page'), findsOneWidget);

        final isFirstTime = await OnboardingScreen.checkIsFirstTime();
        expect(isFirstTime, isFalse);
      },
    );

    testWidgets('tapping GEÇ (Skip) completes onboarding immediately', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: OnboardingScreen(
            homeBuilder: (_) => const Scaffold(body: Text('Home Page')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('GEÇ'), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding_skip_button')));
      await tester.pumpAndSettle();

      expect(find.text('Home Page'), findsOneWidget);

      final isFirstTime = await OnboardingScreen.checkIsFirstTime();
      expect(isFirstTime, isFalse);
    });

    testWidgets('AuthGate displays OnboardingScreen when isFirstTime is true', (
      WidgetTester tester,
    ) async {
      final auth = AuthService(
        settingsStore: _MockSettingsStore(),
        tokenStore: _MockTokenStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AuthGate(
            authService: auth,
            isFirstTime: true,
            authenticatedBuilder: (_) =>
                const Scaffold(body: Text('Authenticated Home')),
            guestBuilder: (_) => const Scaffold(body: Text('Welcome Guest')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(OnboardingScreen), findsOneWidget);
      expect(find.text('Linki Kopyala'), findsOneWidget);
    });
  });
}
