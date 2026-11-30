import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/app_localizations.dart';
import 'package:vid_downloader_app/auth_service.dart';
import 'package:vid_downloader_app/backend_settings.dart';
import 'package:vid_downloader_app/subscription_screen.dart';
import 'package:vid_downloader_app/theme_service.dart';

class _MemoryTokenStore implements AuthTokenStore {
  String? token;
  String? userId;

  @override
  Future<void> clearToken() async {
    token = null;
    userId = null;
  }

  @override
  Future<String?> readToken() async => token;

  @override
  Future<String?> readUserId() async => userId;

  @override
  Future<void> saveToken(String value) async => token = value;

  @override
  Future<void> saveUserId(String value) async => userId = value;
}

class _SettingsStore implements BackendSettingsStore {
  @override
  Future<BackendSettings> load() async =>
      const BackendSettings(baseUrl: 'https://api.example.test');

  @override
  Future<void> save(BackendSettings settings) async {}
}

class _FakeInAppPurchase extends Fake implements InAppPurchase {
  _FakeInAppPurchase({
    this.price = '9,99 TL',
    this.hasProduct = true,
    this.buyError,
  });

  final String price;
  final bool hasProduct;
  final PlatformException? buyError;
  final purchaseStreamController =
      StreamController<List<PurchaseDetails>>.broadcast();
  bool buyNonConsumableCalled = false;
  bool restorePurchasesCalled = false;
  int restorePurchasesCount = 0;
  bool completePurchaseCalled = false;

  @override
  Stream<List<PurchaseDetails>> get purchaseStream =>
      purchaseStreamController.stream;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<ProductDetailsResponse> queryProductDetails(
    Set<String> identifiers,
  ) async {
    return ProductDetailsResponse(
      productDetails: hasProduct
          ? [
              ProductDetails(
                id: SubscriptionScreen.productId,
                title: 'VidSave Premium Monthly',
                description: 'Monthly unlimited access',
                price: price,
                rawPrice: 9.99,
                currencyCode: 'TRY',
              ),
            ]
          : const [],
      notFoundIDs: hasProduct ? const [] : [SubscriptionScreen.productId],
    );
  }

  @override
  Future<bool> buyNonConsumable({required PurchaseParam purchaseParam}) async {
    buyNonConsumableCalled = true;
    if (buyError != null) throw buyError!;
    purchaseStreamController.add([
      PurchaseDetails(
        purchaseID: 'google_order_12345',
        productID: purchaseParam.productDetails.id,
        verificationData: PurchaseVerificationData(
          localVerificationData: 'test_local_data',
          serverVerificationData: 'test_google_play_token_xyz',
          source: 'google_play',
        ),
        transactionDate: DateTime.now().millisecondsSinceEpoch.toString(),
        status: PurchaseStatus.purchased,
      )..pendingCompletePurchase = true,
    ]);
    return true;
  }

  @override
  Future<void> completePurchase(PurchaseDetails purchase) async {
    completePurchaseCalled = true;
  }

  @override
  Future<void> restorePurchases({String? applicationUserName}) async {
    restorePurchasesCalled = true;
    restorePurchasesCount++;
  }
}

PurchaseDetails _purchaseDetails(
  PurchaseStatus status, {
  bool pendingCompletePurchase = false,
  IAPError? error,
}) {
  return PurchaseDetails(
    purchaseID: 'google_order_12345',
    productID: SubscriptionScreen.productId,
    verificationData: PurchaseVerificationData(
      localVerificationData: 'test_local_data',
      serverVerificationData: 'test_google_play_token_xyz',
      source: 'google_play',
    ),
    transactionDate: null,
    status: status,
  )
    ..pendingCompletePurchase = pendingCompletePurchase
    ..error = error;
}

AuthService _testAuthService(http.Client client) =>
    AuthService(tokenStore: _MemoryTokenStore(), httpClient: client);

Widget _buildTestApp({required Locale locale, required Widget home}) {
  return MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    locale: locale,
    home: home,
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('legacy unverified local premium is not accepted', () async {
    SharedPreferences.setMockInitialValues({
      'vidsave_is_premium': true,
      'vidsave_premium_until': '2099-12-31T23:59:59Z',
    });

    expect(await SubscriptionScreen.readPremiumStatus(), isFalse);
  });

  for (final dark in [false, true]) {
    testWidgets(
      'premium header is visible and below status bar in ${dark ? "dark" : "light"} theme',
      (tester) async {
        final purchase = _FakeInAppPurchase();
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? ThemeService.darkTheme : ThemeService.lightTheme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(top: 32),
                viewPadding: const EdgeInsets.only(top: 32),
              ),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => SubscriptionScreen(inAppPurchase: purchase),
                    ),
                  ),
                  child: const Text('Open premium'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open premium'));
        await tester.pumpAndSettle();

        final appBar = tester.widget<AppBar>(find.byType(AppBar));
        expect(appBar.foregroundColor, Colors.white);
        expect(
          appBar.systemOverlayStyle?.statusBarIconBrightness,
          Brightness.light,
        );
        expect(appBar.systemOverlayStyle?.statusBarBrightness, Brightness.dark);
        final title = find.text('VidSave Premium');
        final back = find.byType(BackButton);
        expect(tester.getTopLeft(title).dy, greaterThanOrEqualTo(32));
        expect(tester.getTopLeft(back).dy, greaterThanOrEqualTo(32));
        final titleRichText = tester.widget<RichText>(
          find.descendant(of: title, matching: find.byType(RichText)),
        );
        expect(titleRichText.text.style?.color, Colors.white);
        final backIcon = find.descendant(of: back, matching: find.byType(Icon));
        expect(IconTheme.of(tester.element(backIcon)).color, Colors.white);
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(find.text('Open premium'), findsOneWidget);
        await purchase.purchaseStreamController.close();
      },
    );
  }

  testWidgets('SubscriptionScreen displays localized store pricing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _buildTestApp(
        locale: const Locale('tr'),
        home: SubscriptionScreen(
          inAppPurchase: _FakeInAppPurchase(price: '9,99 TL'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Aylık 9,99 TL'), findsOneWidget);
    expect(
      find.text('Fiyat ve vergilendirme mağaza tarafından belirlenir.'),
      findsOneWidget,
    );
    expect(find.text('9,99 TL / Ay - Abone Ol'), findsOneWidget);
  });

  testWidgets('missing store product cannot start a simulated subscription', (
    tester,
  ) async {
    final fakeIap = _FakeInAppPurchase(hasProduct: false);
    await tester.pumpWidget(
      _buildTestApp(
        locale: const Locale('tr'),
        home: SubscriptionScreen(inAppPurchase: fakeIap),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Mağaza fiyatı alınamadı'), findsOneWidget);
    expect(find.text('Ürün yüklenemedi'), findsOneWidget);
    expect(find.textContaining('Test Satın Alımı'), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton).first).onPressed,
      isNull,
    );
    await fakeIap.purchaseStreamController.close();
  });

  testWidgets(
    'SubscriptionScreen uses the store price regardless of app locale',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _buildTestApp(
          locale: const Locale('en'),
          home: SubscriptionScreen(
            inAppPurchase: _FakeInAppPurchase(price: '\$0.99'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('\$0.99 / month'), findsOneWidget);
      expect(
        find.text('Price and applicable taxes are set by the store.'),
        findsOneWidget,
      );
      expect(find.text('Subscribe - \$0.99 / month'), findsOneWidget);
    },
  );

  testWidgets(
    'InAppPurchase triggers Google Play purchase and verifies on backend verify-purchase endpoint',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeIap = _FakeInAppPurchase();
      final mockClient = MockClient((request) async {
        expect(request.url.path, '/api/auth/verify-purchase');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['purchaseToken'], 'test_google_play_token_xyz');
        expect(body['productId'], 'vidsave_premium_monthly');
        expect(body['lang'], 'tr');
        expect(body['userId'], matches(RegExp(r'^[0-9a-f-]{36}$')));
        expect(body['userId'], matches(RegExp(r'^[0-9a-f-]{36}$')));

        return http.Response(
          jsonEncode({
            'status': 'ok',
            'success': true,
            'verified': true,
            'premiumUntil': '2099-11-18T12:00:00Z',
            'receiptMessage': 'Faturanız onaylandı: Google Play aboneliğiniz doğrulandı ve Premium süreniz 30 gün uzatıldı!',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      await tester.pumpWidget(
        _buildTestApp(
          locale: const Locale('tr'),
          home: SubscriptionScreen(
            inAppPurchase: fakeIap,
            httpClient: mockClient,
            store: _SettingsStore(),
            authService: _testAuthService(mockClient),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify price is displayed
      expect(find.text('Aylık 9,99 TL'), findsOneWidget);

      final subscribeButton = find.text('9,99 TL / Ay - Abone Ol');
      expect(subscribeButton, findsOneWidget);
      await tester.ensureVisible(subscribeButton);
      await tester.tap(subscribeButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Verify buyNonConsumable was called on Google Play billing
      expect(fakeIap.buyNonConsumableCalled, isTrue);
      expect(fakeIap.completePurchaseCalled, isTrue);

      // Verify backend confirmation message appears and premium is activated
      expect(
        find.text(
          'Faturanız onaylandı: Google Play aboneliğiniz doğrulandı ve Premium süreniz 30 gün uzatıldı!',
        ),
        findsWidgets,
      );
      expect(find.text('PREMIUM AKTİF'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(SubscriptionScreen.prefKeyIsPremium), isTrue);
      expect(
        prefs.getString(SubscriptionScreen.prefKeyPremiumUntil),
        '2099-11-18T12:00:00.000Z',
      );

      await tester.tap(find.byKey(const Key('restore_purchases')));
      await tester.pump();
      expect(fakeIap.restorePurchasesCalled, isTrue);
      fakeIap.purchaseStreamController.close();
    },
  );

  testWidgets('failed purchase verification never activates premium', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fakeIap = _FakeInAppPurchase();
    final client = MockClient((_) async => http.Response('{}', 503));
    await tester.pumpWidget(_buildTestApp(
      locale: const Locale('tr'),
      home: SubscriptionScreen(
        inAppPurchase: fakeIap,
        store: _SettingsStore(),
        httpClient: client,
        authService: _testAuthService(client),
      ),
    ));
    await tester.pumpAndSettle();
    final button = find.text('9,99 TL / Ay - Abone Ol');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(await SubscriptionScreen.readPremiumStatus(), isFalse);
    expect(find.textContaining('Satın alma doğrulanamadı'), findsOneWidget);
    expect(fakeIap.completePurchaseCalled, isTrue);
    await fakeIap.purchaseStreamController.close();
  });

  for (final pending in [true, false]) {
    testWidgets('restored purchase verifies and acknowledges only when pending: $pending', (
      tester,
    ) async {
      final fakeIap = _FakeInAppPurchase();
      final client = MockClient((_) async => http.Response(
        jsonEncode({'verified': true, 'premiumUntil': '2099-11-18T12:00:00Z'}),
        200,
      ));
      await tester.pumpWidget(_buildTestApp(
        locale: const Locale('tr'),
        home: SubscriptionScreen(
          inAppPurchase: fakeIap,
          store: _SettingsStore(),
          httpClient: client,
          authService: _testAuthService(client),
        ),
      ));
      await tester.pumpAndSettle();
      fakeIap.purchaseStreamController.add([
        _purchaseDetails(
          PurchaseStatus.restored,
          pendingCompletePurchase: pending,
        ),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(await SubscriptionScreen.readPremiumStatus(), isTrue);
      expect(fakeIap.completePurchaseCalled, pending);
      await fakeIap.purchaseStreamController.close();
    });
  }

  testWidgets('failed restored purchase verification still acknowledges Play', (
    tester,
  ) async {
    final fakeIap = _FakeInAppPurchase();
    final client = MockClient((_) async => http.Response('{}', 503));
    await tester.pumpWidget(_buildTestApp(
      locale: const Locale('tr'),
      home: SubscriptionScreen(
        inAppPurchase: fakeIap,
        store: _SettingsStore(),
        httpClient: client,
        authService: _testAuthService(client),
      ),
    ));
    await tester.pumpAndSettle();
    fakeIap.purchaseStreamController.add([
      _purchaseDetails(PurchaseStatus.restored, pendingCompletePurchase: true),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(await SubscriptionScreen.readPremiumStatus(), isFalse);
    expect(fakeIap.completePurchaseCalled, isTrue);
    await fakeIap.purchaseStreamController.close();
  });

  for (final response in ['BillingResponse.itemAlreadyOwned', 'BillingResponse.developerError']) {
    testWidgets('owned billing error restores purchases: $response', (tester) async {
      final fakeIap = _FakeInAppPurchase();
      final client = MockClient((_) async => http.Response(
        jsonEncode({'verified': true, 'premiumUntil': '2099-11-18T12:00:00Z'}),
        200,
      ));
      await tester.pumpWidget(_buildTestApp(
        locale: const Locale('tr'),
        home: SubscriptionScreen(
          inAppPurchase: fakeIap,
          store: _SettingsStore(),
          httpClient: client,
          authService: _testAuthService(client),
        ),
      ));
      await tester.pumpAndSettle();
      fakeIap.purchaseStreamController.add([
        _purchaseDetails(
          PurchaseStatus.error,
          error: IAPError(source: 'google_play', code: 'purchase_error', message: response),
        ),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(fakeIap.restorePurchasesCalled, isTrue);
      expect(find.text('Zaten aktif aboneliğiniz bulunuyor'), findsOneWidget);

      fakeIap.purchaseStreamController.add([
        _purchaseDetails(PurchaseStatus.restored, pendingCompletePurchase: true),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(await SubscriptionScreen.readPremiumStatus(), isTrue);
      expect(fakeIap.completePurchaseCalled, isTrue);
      await fakeIap.purchaseStreamController.close();
    });
  }

  testWidgets('owned platform exception restores purchases', (tester) async {
    final fakeIap = _FakeInAppPurchase(
      buyError: PlatformException(code: 'item_already_owned'),
    );
    await tester.pumpWidget(_buildTestApp(
      locale: const Locale('tr'),
      home: SubscriptionScreen(inAppPurchase: fakeIap),
    ));
    await tester.pumpAndSettle();
    final button = find.text('9,99 TL / Ay - Abone Ol');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(fakeIap.restorePurchasesCalled, isTrue);
    expect(find.text('Zaten aktif aboneliğiniz bulunuyor'), findsOneWidget);
    await fakeIap.purchaseStreamController.close();
  });

  testWidgets('repeated owned error does not start a restore loop', (tester) async {
    final fakeIap = _FakeInAppPurchase();
    await tester.pumpWidget(_buildTestApp(
      locale: const Locale('tr'),
      home: SubscriptionScreen(inAppPurchase: fakeIap),
    ));
    await tester.pumpAndSettle();
    final error = IAPError(
      source: 'google_play',
      code: 'purchase_error',
      message: 'BillingResponse.developerError',
    );
    fakeIap.purchaseStreamController.add([
      _purchaseDetails(PurchaseStatus.error, error: error),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    fakeIap.purchaseStreamController.add([
      _purchaseDetails(PurchaseStatus.error, error: error),
    ]);
    await tester.pump();
    expect(fakeIap.restorePurchasesCount, 1);
    await fakeIap.purchaseStreamController.close();
  });

  testWidgets(
    'SubscriptionScreen renders Terms of Service and Privacy Policy legal links',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _buildTestApp(
          locale: const Locale('tr'),
          home: const SubscriptionScreen(),
        ),
      );
      await tester.pumpAndSettle();

      final termsButton = find.text('Kullanım Koşulları');
      final privacyButton = find.text('Gizlilik Politikası');
      expect(termsButton, findsOneWidget);
      expect(privacyButton, findsOneWidget);

      await tester.ensureVisible(termsButton);
      await tester.tap(termsButton);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Kullanım Koşulları'), findsWidgets);

      await tester.tap(find.text('Kapat'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

}
