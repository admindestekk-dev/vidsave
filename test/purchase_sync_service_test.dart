import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/auth_service.dart';
import 'package:vid_downloader_app/backend_settings.dart';
import 'package:vid_downloader_app/purchase_sync_service.dart';
import 'package:vid_downloader_app/subscription_screen.dart';

class _MemoryTokenStore implements AuthTokenStore {
  @override
  Future<void> clearToken() async {}
  @override
  Future<String?> readToken() async => 'session-token';
  @override
  Future<String?> readUserId() async => 'user-1';
  @override
  Future<void> saveToken(String value) async {}
  @override
  Future<void> saveUserId(String value) async {}
}

class _SettingsStore implements BackendSettingsStore {
  @override
  Future<BackendSettings> load() async =>
      const BackendSettings(baseUrl: 'https://api.example.test');
  @override
  Future<void> save(BackendSettings settings) async {}
}

class _FakeIap extends Fake implements InAppPurchase {
  final controller = StreamController<List<PurchaseDetails>>.broadcast();
  int restoreCount = 0;
  final completed = <String>[];

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => controller.stream;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> restorePurchases({String? applicationUserName}) async {
    restoreCount++;
    controller.add([_purchase()]);
  }

  @override
  Future<void> completePurchase(PurchaseDetails purchase) async {
    completed.add(purchase.purchaseID ?? '');
  }
}

PurchaseDetails _purchase() => PurchaseDetails(
  purchaseID: 'order-1',
  productID: SubscriptionScreen.productId,
  verificationData: PurchaseVerificationData(
    localVerificationData: 'local',
    serverVerificationData: 'play-token',
    source: 'google_play',
  ),
  transactionDate: null,
  status: PurchaseStatus.restored,
)..pendingCompletePurchase = true;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('silent restore verifies on the backend and unlocks Premium', () async {
    final iap = _FakeIap();
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expect(request.url.path, '/api/auth/verify-purchase');
      expect(jsonDecode(request.body)['purchaseToken'], 'play-token');
      return http.Response(
        jsonEncode({'verified': true, 'premiumUntil': '2099-01-01T00:00:00Z'}),
        200,
      );
    });

    await PurchaseSyncService.instance.startBackgroundSync(
      iap: iap,
      store: _SettingsStore(),
      httpClient: client,
      authService: AuthService(tokenStore: _MemoryTokenStore(), httpClient: client),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(iap.restoreCount, 1);
    expect(requests, 1);
    expect(iap.completed, ['order-1']);
    expect(await SubscriptionScreen.readPremiumStatus(), isTrue);
  });

  test('attached UI receives updates instead of the background handler', () async {
    final iap = _FakeIap();
    final received = <PurchaseDetails>[];
    Future<void> handler(List<PurchaseDetails> list) async => received.addAll(list);

    PurchaseSyncService.instance.attachUi(iap, handler);
    iap.controller.add([_purchase()]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    PurchaseSyncService.instance.detachUi(handler);

    expect(received, hasLength(1));
    expect(iap.completed, isEmpty);
    expect(iap.controller.hasListener, isFalse);
  });
}
