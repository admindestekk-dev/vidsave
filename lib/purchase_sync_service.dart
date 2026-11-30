import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_service.dart';
import 'backend_settings.dart';
import 'subscription_screen.dart';

typedef PurchaseUpdatesHandler = Future<void> Function(
  List<PurchaseDetails> purchases,
);

class VerifiedPurchase {
  const VerifiedPurchase({required this.premiumUntil, this.receiptMessage});

  final DateTime premiumUntil;
  final String? receiptMessage;
}

/// Owns the single `purchaseStream` subscription of the app.
///
/// Without a visible subscription screen, updates (renewals, restores) are
/// verified and acknowledged silently. While the screen is attached it receives
/// the updates instead, so a purchase is never verified twice.
class PurchaseSyncService {
  PurchaseSyncService._();

  static final PurchaseSyncService instance = PurchaseSyncService._();

  InAppPurchase? _iap;
  StreamSubscription<List<PurchaseDetails>>? _subscription;
  PurchaseUpdatesHandler? _uiHandler;
  bool _boundByUi = false;
  bool _restoreStarted = false;
  final Set<String> _inFlight = {};
  BackendSettingsStore? _store;
  http.Client? _httpClient;
  AuthService? _authService;

  /// Starts the global listener and one silent restore per app launch.
  Future<void> startBackgroundSync({
    InAppPurchase? iap,
    BackendSettingsStore? store,
    http.Client? httpClient,
    AuthService? authService,
  }) async {
    if (kIsWeb || (iap == null && defaultTargetPlatform != TargetPlatform.android)) {
      return;
    }
    _store = store;
    _httpClient = httpClient;
    _authService = authService;
    try {
      final store = iap ?? InAppPurchase.instance;
      _bind(store, byUi: false);
      if (_restoreStarted) return;
      _restoreStarted = true;
      if (await store.isAvailable()) {
        await store.restorePurchases();
      }
    } catch (error) {
      debugPrint('Sessiz abonelik geri yükleme başarısız: $error');
    }
  }

  void attachUi(InAppPurchase iap, PurchaseUpdatesHandler handler) {
    _bind(iap, byUi: true);
    _uiHandler = handler;
  }

  void detachUi(PurchaseUpdatesHandler handler) {
    if (!identical(_uiHandler, handler)) return;
    _uiHandler = null;
    if (_boundByUi) {
      _subscription?.cancel();
      _subscription = null;
      _iap = null;
      _boundByUi = false;
    }
  }

  void _bind(InAppPurchase iap, {required bool byUi}) {
    if (identical(_iap, iap) && _subscription != null) return;
    _subscription?.cancel();
    _iap = iap;
    _boundByUi = byUi;
    _subscription = iap.purchaseStream.listen(
      _onPurchases,
      onError: (Object error) => debugPrint('Purchase stream error: $error'),
    );
  }

  Future<void> _onPurchases(List<PurchaseDetails> purchases) {
    final handler = _uiHandler;
    return handler != null ? handler(purchases) : _handleInBackground(purchases);
  }

  Future<void> _handleInBackground(List<PurchaseDetails> purchases) async {
    final iap = _iap;
    for (final purchase in purchases) {
      final owned = purchase.status == PurchaseStatus.purchased ||
          purchase.status == PurchaseStatus.restored;
      if (!owned) {
        if (purchase.status == PurchaseStatus.error &&
            purchase.pendingCompletePurchase) {
          await _complete(iap, purchase);
        }
        continue;
      }
      final key = purchase.verificationData.serverVerificationData;
      if (!_inFlight.add(key)) continue;
      try {
        await verifyPurchase(
          purchase,
          languageCode: 'tr',
          store: _store,
          httpClient: _httpClient,
          authService: _authService,
        );
      } catch (error) {
        debugPrint('Sessiz abonelik doğrulaması başarısız: $error');
      } finally {
        _inFlight.remove(key);
        if (purchase.pendingCompletePurchase) await _complete(iap, purchase);
      }
    }
  }

  Future<void> _complete(InAppPurchase? iap, PurchaseDetails purchase) async {
    try {
      await iap?.completePurchase(purchase);
    } catch (error) {
      debugPrint('Satın alma tamamlanamadı: $error');
    }
  }

  /// Verifies [purchase] on the backend and stores the new Premium expiry.
  /// Throws [StateError] when the backend rejects the receipt.
  static Future<VerifiedPurchase> verifyPurchase(
    PurchaseDetails purchase, {
    required String languageCode,
    BackendSettingsStore? store,
    http.Client? httpClient,
    AuthService? authService,
  }) async {
    final token = purchase.verificationData.serverVerificationData;
    if (purchase.productID != SubscriptionScreen.productId || token.isEmpty) {
      throw StateError('Invalid purchase data');
    }
    http.Client? ownedClient;
    try {
      final settings = await (store ?? SecureBackendSettingsStore()).load();
      final baseUrl = settings.isConfigured
          ? settings.baseUrl
          : BackendSettings.defaultBaseUrl;
      final apiKey = settings.apiKey;
      final uri = Uri.parse(baseUrl).resolve('/api/auth/verify-purchase');
      final client = httpClient ?? (ownedClient = http.Client());
      final auth = authService ?? AuthService.instance;

      final response = await client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              if (apiKey.isNotEmpty) 'X-Api-Key': apiKey,
              ...await auth.authorizationHeaders(),
            },
            body: jsonEncode({
              'purchaseToken': token,
              'productId': purchase.productID,
              'userId': await auth.userIdForRequests(),
              'lang': languageCode,
            }),
          )
          .timeout(const Duration(seconds: 15));

      Map<String, dynamic> data = {};
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } catch (jsonErr) {
        debugPrint('Abonelik doğrulama JSON ayrıştırma hatası: $jsonErr');
      }

      final isSuccess =
          response.statusCode == 200 &&
          (data['success'] == true || data['verified'] == true);
      final premiumUntilValue = data['premiumUntil'] ?? data['premium_until'];
      final premiumUntil = premiumUntilValue is String
          ? DateTime.tryParse(premiumUntilValue)
          : null;

      if (!isSuccess ||
          premiumUntil == null ||
          !premiumUntil.isAfter(DateTime.now())) {
        final errorCode = data['error'] is Map
            ? (data['error'] as Map)['code']
            : null;
        throw StateError(
          'HTTP ${response.statusCode}'
          '${errorCode != null ? ' [$errorCode]' : ''} '
          '${data['message'] ?? 'Makbuz doğrulanamadı veya abonelik süresi geçersiz.'}',
        );
      }

      await SubscriptionScreen.savePremiumStatus(premiumUntil);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        SubscriptionScreen.prefKeySubscribedAt,
        DateTime.now().toIso8601String(),
      );
      return VerifiedPurchase(
        premiumUntil: premiumUntil,
        receiptMessage: data['receiptMessage']?.toString(),
      );
    } finally {
      ownedClient?.close();
    }
  }
}
