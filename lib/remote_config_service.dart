import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';

import 'backend_settings.dart';

/// Firebase Remote Config Dinamik Kod ve Regex Yönetim Servisi
///
/// Google Play Store güncellemesine gerek kalmadan buluttan anlık olarak:
/// 1. `tiktok_regex`
/// 2. `instagram_regex`
/// 3. `facebook_regex`
/// 4. `twitter_regex`
/// 5. `pinterest_regex`
/// 6. `user_agent_string`
/// 7. `backup_api_url` (Python Backend Fallback URL)
/// parametrelerini yönetir.
class RemoteConfigService {
  RemoteConfigService._();

  static final RemoteConfigService instance = RemoteConfigService._();

  FirebaseRemoteConfig? _remoteConfig;
  bool _initialized = false;

  /// Yerel varsayılan (fallback) kurallar
  static const Map<String, dynamic> _defaultParameters = {
    'tiktok_regex': r'"download_url":"(.*?)"|"playAddr":\s*"([^"]+)"|"downloadAddr":\s*"([^"]+)"|"url":\s*"(https://[^"]*tiktokcdn\.com[^"]+\.mp4[^"]*)"',
    'instagram_regex': r'"download_url":"(.*?)"|<meta\s+property="og:video"\s+content="([^"]+)"|<meta\s+content="([^"]+)"\s+property="og:video"|"video_url":\s*"([^"]+)"',
    'facebook_regex': r'"download_url":"(.*?)"|"playable_url_quality_hd":\s*"([^"]+)"|"hd_src":\s*"([^"]+)"|"playable_url":\s*"([^"]+)"|"sd_src":\s*"([^"]+)"',
    'twitter_regex': r'"download_url":"(.*?)"|(https://video\.twimg\.com/[^"\\]+\.mp4[^"\\]*)|"video_url":\s*"([^"]+)"|<meta\s+property="og:video:url"\s+content="([^"]+)"',
    'pinterest_regex': r'"download_url":"(.*?)"|"url":\s*"(https://[^"]+\.mp4[^"]*)"|"url":\s*"(https://i\.pinimg\.com/originals/[^"]+)"',
    'user_agent_string': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
    'backup_api_url': BackendSettings.defaultBaseUrl,
    // Uygulama Güncelleme (App Update & Play Store) Parametreleri
    'latest_app_version': '1.0.0',
    'min_required_version': '1.0.0',
    'force_update_enabled': 'false',
    'update_release_notes': 'Yeni video indirme motoru ve performans iyileştirmeleri!',
    'play_store_url': 'https://play.google.com/store/apps/details?id=dev.admindestekk.vidsave',
  };

  /// Bellekteki aktif konfigürasyon önbelleği
  final Map<String, String> _customOverrides = {};

  /// Firebase Remote Config servisini başlatır ve buluttan anlık çeker.
  Future<void> initialize({FirebaseRemoteConfig? remoteConfigInstance}) async {
    if (_initialized) return;

    if (remoteConfigInstance != null) {
      _remoteConfig = remoteConfigInstance;
      _initialized = true;
      return;
    }

    try {
      // Firebase Core ilklendirilmemişse güvenle dene
      try {
        await Firebase.initializeApp();
      } catch (_) {
        // Zaten ilklendirilmiş veya test ortamında
      }

      _remoteConfig = FirebaseRemoteConfig.instance;

      await _remoteConfig!.setConfigSettings(
        RemoteConfigSettings(
          fetchTimeout: const Duration(seconds: 10),
          minimumFetchInterval: kDebugMode
              ? const Duration(seconds: 0)
              : const Duration(hours: 1),
        ),
      );

      await _remoteConfig!.setDefaults(_defaultParameters);
      await fetchAndActivate();
      _initialized = true;
      debugPrint(
        'RemoteConfigService: Firebase Remote Config başarıyla hazırlandı.',
      );
    } catch (e) {
      debugPrint(
        'RemoteConfigService başlatma uyarısı (Varsayılan yerel kurallar kullanılacak): $e',
      );
      _initialized = true;
    }
  }

  /// Buluttaki en güncel parametreleri çeker ve aktif eder
  Future<bool> fetchAndActivate() async {
    if (_remoteConfig == null) return false;
    try {
      final updated = await _remoteConfig!.fetchAndActivate();
      debugPrint(
        'RemoteConfigService: fetchAndActivate tamamlandı (Güncelleme: $updated)',
      );
      return updated;
    } catch (e) {
      debugPrint('RemoteConfigService fetch hatası: $e');
      return false;
    }
  }

  /// Parametreyi dinamik olarak okur (Bulut -> Yerel Fallback)
  String getString(String key) {
    if (_customOverrides.containsKey(key) &&
        _customOverrides[key]!.isNotEmpty) {
      return _customOverrides[key]!;
    }

    if (_remoteConfig != null) {
      final val = _remoteConfig!.getString(key).trim();
      if (val.isNotEmpty) {
        return val;
      }
    }

    final defaultVal = _defaultParameters[key];
    if (defaultVal != null) {
      return defaultVal.toString();
    }
    return '';
  }

  /// Test veya dinamik override için değer atama
  void setOverride(String key, String value) {
    _customOverrides[key] = value;
  }

  /// Override temizleme
  void clearOverrides() {
    _customOverrides.clear();
  }

  /// 3. AŞAMA: OTOMATİK TAMİR SİNYALİ (REMOTE CONFIG ENTEGRASYONU)
  ///
  /// Eğer bir link güvenlik kalkanına takılırsa (sahte HTML, bot koruması, 1 MB altı vb.),
  /// bu metot Remote Config servisine gizlice hata sinyali raporlar ve buluttan en güncel
  /// konfigürasyonu (yedek hat `backup_api_url` vb.) anında yenileyip çeker.
  Future<void> reportBotBlockSignal({
    required Uri failedUrl,
    required String reason,
    String? contentType,
    int? contentLength,
  }) async {
    debugPrint(
      'RemoteConfigService [GİZLİ HATA SİNYALİ]: Bot koruması veya sahte HTML tespit edildi! '
      'Link: $failedUrl | Sebep: $reason | Type: $contentType | Length: $contentLength bayt',
    );

    // Buluttan en güncel ayarları hemen yenile (anlık fetch & activate)
    try {
      await fetchAndActivate();
    } catch (e) {
      debugPrint('RemoteConfigService: Sinyal sonrası fetch uyarısı: $e');
    }
  }

  // Kolay erişim metotları
  String get tiktokRegex => getString('tiktok_regex');
  String get instagramRegex => getString('instagram_regex');
  String get facebookRegex => getString('facebook_regex');
  String get twitterRegex => getString('twitter_regex');
  String get pinterestRegex => getString('pinterest_regex');
  String get userAgent => getString('user_agent_string');
  String get backupApiUrl => getString('backup_api_url');

  // Güncelleme parametreleri erişim metotları
  String get latestAppVersion => getString('latest_app_version');
  String get minRequiredVersion => getString('min_required_version');
  String get updateReleaseNotes => getString('update_release_notes');
  String get playStoreUrl => getString('play_store_url');
  bool get isForceUpdateEnabled {
    if (_remoteConfig != null) {
      try {
        return _remoteConfig!.getBool('force_update_enabled');
      } catch (_) {}
    }
    final raw = getString('force_update_enabled').toLowerCase();
    return raw == 'true' || raw == '1';
  }
}
