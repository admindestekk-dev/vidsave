import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'auth_service.dart';
import 'admob_banner_widget.dart';
import 'admob_service.dart';
import 'backend_media_resolver.dart';
import 'backend_settings.dart';
import 'admob_test_screen.dart';
import 'external_app_download_overlay.dart';
import 'locale_service.dart';
import 'media_downloader.dart';
import 'privacy_policy_screen.dart';
import 'profile_screen.dart';
import 'screens/private_vault_screen.dart';
import 'storage_service.dart';
import 'subscription_screen.dart';
import 'home_screen.dart';
import 'theme_service.dart';
import 'user_identity_service.dart';
import 'welcome_screen.dart';
import 'l10n/l10n_extension.dart';
import 'services/app_update_service.dart';
import 'services/update_dialog.dart';

/// "Ayarlar" sekmesi.
///
/// Başlığa arka arkaya 5 kez dokunulduğunda gizli geliştirici bölümü açılır ve
/// backend bağlantı ayarları görünür hâle gelir.
class MoreScreen extends StatefulWidget {
  const MoreScreen({
    super.key,
    required this.store,
    required this.resolver,
    this.authService,
    this.promptExternalOverlayOnStartup = false,
    this.onPremiumActivated,
  });

  final BackendSettingsStore store;
  final BackendMediaResolver resolver;
  final AuthService? authService;
  final bool promptExternalOverlayOnStartup;
  final VoidCallback? onPremiumActivated;

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> with WidgetsBindingObserver {
  static const _accent = Color(0xFF006673);

  AuthService get _authService => widget.authService ?? AuthService.instance;
  late Future<bool> _hasStoredSession = _authService.hasStoredSession;
  late Future<String?> _supportUserId = _loadSupportUserId();
  late Future<bool> _privacyOptionsRequired;

  /// Kaç kez başlığa dokunulduğunu sayar.
  int _clickCount = 0;

  /// Gizli geliştirici bölümünün açık olup olmadığı.
  bool _isDeveloperModeActive = false;
  ExternalAppDownloadOverlayStatus? _externalOverlayStatus;
  bool _externalOverlayLoading = false;
  bool _enableOverlayAfterPermissions = false;
  String? _externalOverlayError;

  bool get _supportsExternalAppOverlay =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _privacyOptionsRequired = AdmobService.instance.isPrivacyOptionsRequired();
    if (_supportsExternalAppOverlay) {
      _refreshExternalOverlayStatus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _supportsExternalAppOverlay) {
      _refreshExternalOverlayStatus();
    }
  }

  Future<void> _refreshExternalOverlayStatus() async {
    try {
      var status = await ExternalAppDownloadOverlay.getStatus();
      if (_enableOverlayAfterPermissions) {
        if (status.hasRequiredPermissions) {
          _enableOverlayAfterPermissions = false;
          if (!status.enabled) {
            await ExternalAppDownloadOverlay.start();
            status = await ExternalAppDownloadOverlay.getStatus();
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _externalOverlayStatus = status;
        _externalOverlayError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _externalOverlayError = 'Düğme durumu alınamadı: $error');
    }
  }

  Future<void> _toggleExternalOverlay(bool enabled) async {
    if (_externalOverlayLoading) return;
    setState(() {
      _externalOverlayLoading = true;
      _externalOverlayError = null;
    });

    try {
      if (enabled &&
          !kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android) {
        final notificationPermission = await Permission.notification.status;
        if (!notificationPermission.isGranted) {
          await Permission.notification.request();
        }
      }

      final status = await ExternalAppDownloadOverlay.getStatus();
      if (!enabled) {
        _enableOverlayAfterPermissions = false;
        await ExternalAppDownloadOverlay.stop();
      } else if (!status.hasRequiredPermissions) {
        _enableOverlayAfterPermissions = true;
        await ExternalAppDownloadOverlay.requestNextPermission();
      } else {
        await ExternalAppDownloadOverlay.start();
      }
      await _refreshExternalOverlayStatus();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _externalOverlayError = 'Dış uygulama düğmesi ayarlanamadı: $error';
      });
    } finally {
      if (mounted) setState(() => _externalOverlayLoading = false);
    }
  }

  void _handleTitleTap() {
    if (_isDeveloperModeActive) return;
    setState(() {
      _clickCount++;
      // Üst üste 5 kez dokunulunca gizli ayarlar açılır.
      if (_clickCount >= 5) {
        _isDeveloperModeActive = true;
        ScaffoldMessenger.of(context).clearSnackBars();
      }
    });
  }

  void _closeDeveloperMode() {
    setState(() {
      _clickCount = 0;
      _isDeveloperModeActive = false;
    });
  }

  String _getLanguageSubtitle(String code) {
    switch (code) {
      case 'tr':
        return '🇹🇷 Türkçe';
      case 'en':
        return '🇺🇸 English';
      case 'es':
        return '🇪🇸 Español';
      case 'de':
        return '🇩🇪 Deutsch';
      case 'fr':
        return '🇫🇷 Français';
      case 'ru':
        return '🇷🇺 Русский';
      case 'ar':
        return '🇸🇦 العربية';
      case 'zh':
        return '🇨🇳 简体中文';
      default:
        return '🇺🇸 English';
    }
  }

  void _showLanguageDialog() {
    final currentCode = LocaleService.currentLanguageCode;

    final languages = [
      {'code': 'tr', 'flag': '🇹🇷', 'name': 'Türkçe', 'native': 'Türkçe'},
      {'code': 'en', 'flag': '🇺🇸', 'name': 'English', 'native': 'English'},
      {'code': 'es', 'flag': '🇪🇸', 'name': 'Spanish', 'native': 'Español'},
      {'code': 'de', 'flag': '🇩🇪', 'name': 'German', 'native': 'Deutsch'},
      {'code': 'fr', 'flag': '🇫🇷', 'name': 'French', 'native': 'Français'},
      {'code': 'ru', 'flag': '🇷🇺', 'name': 'Russian', 'native': 'Русский'},
      {'code': 'ar', 'flag': '🇸🇦', 'name': 'Arabic', 'native': 'العربية'},
      {'code': 'zh', 'flag': '🇨🇳', 'name': 'Chinese', 'native': '简体中文'},
    ];

    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: _accent.withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.language_rounded,
                          color: _accent,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          context.tr('language_dialog_title'),
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                const Divider(height: 1),
                const SizedBox(height: 8),

                // Dikey olarak kaydırılabilen 8 Dilli Liste
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: languages.map((lang) {
                        final code = lang['code']!;
                        final flag = lang['flag']!;
                        final name = lang['name']!;
                        final native = lang['native']!;
                        final isSelected = currentCode == code;

                        return Padding(
                          padding: const EdgeInsets.only(bottom: 4.0),
                          child: ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            leading: Text(
                              flag,
                              style: const TextStyle(fontSize: 26),
                            ),
                            title: Text(
                              native,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                            subtitle: Text(name),
                            trailing: isSelected
                                ? const Icon(
                                    Icons.check_circle_rounded,
                                    color: _accent,
                                  )
                                : null,
                            onTap: () async {
                              await LocaleService.setLocale(Locale(code));
                              if (dialogContext.mounted) {
                                Navigator.pop(dialogContext);
                              }
                            },
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Başlık — Sol üst köşede marka amblemi (assets/app_icon.png) ile şık başlık
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.asset(
                      'assets/app_icon.png',
                      width: 42,
                      height: 42,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.high,
                      errorBuilder: (context, error, stackTrace) => Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: _accent,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.download_rounded,
                          color: Colors.white,
                          size: 24,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: GestureDetector(
                      onTap: _handleTitleTap,
                      behavior: HitTestBehavior.opaque,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'VidSave',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.3,
                            ),
                          ),
                          Text(
                            context.tr('settings_preferences'),
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.grey,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // =============================================================
              // 1. HERKESİN GÖRDÜĞÜ NORMAL AYARLAR
              // =============================================================
              Text(
                context.tr('app_settings'),
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),

              // PREMIUM ABONELİK KARTI
              Container(
                margin: const EdgeInsets.symmetric(vertical: 6),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFFFF5436), Color(0xFFFF7E40)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFFFF5436).withValues(alpha: 0.3),
                      blurRadius: 14,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () {
                      handlePremiumClick(
                        context,
                        authService: _authService,
                        store: widget.store,
                        onSubscribed: widget.onPremiumActivated,
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.workspace_premium_rounded,
                              color: Colors.white,
                              size: 26,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  context.tr('premium_subscription'),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  context.tr('pro_banner_sub_inactive'),
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.arrow_forward_ios_rounded,
                            color: Colors.white,
                            size: 16,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              FutureBuilder<bool>(
                future: _hasStoredSession,
                builder: (context, snapshot) {
                  if (snapshot.data != true) return const SizedBox.shrink();
                  return Column(
                    children: [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(
                          Icons.account_circle_outlined,
                          color: _accent,
                        ),
                        title: Text(context.tr('account_profile')),
                        subtitle: Text(context.tr('account_details')),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.logout_rounded, size: 20),
                              tooltip: context.tr('logout'),
                              onPressed: _logout,
                            ),
                            const Icon(
                              Icons.arrow_forward_ios_rounded,
                              size: 16,
                            ),
                          ],
                        ),
                        onTap: () {
                          Navigator.of(context)
                              .push(
                                MaterialPageRoute<void>(
                                  builder: (_) => ProfileScreen(
                                    authService: _authService,
                                    onLoggedOut: () {
                                      setState(() {
                                        _hasStoredSession =
                                            _authService.hasStoredSession;
                                        _supportUserId = _loadSupportUserId();
                                      });
                                    },
                                  ),
                                ),
                              )
                              .then((_) {
                                if (mounted) {
                                  setState(() {
                                    _hasStoredSession =
                                        _authService.hasStoredSession;
                                    _supportUserId = _loadSupportUserId();
                                  });
                                }
                              });
                        },
                      ),
                      const Divider(),
                    ],
                  );
                },
              ),
              ValueListenableBuilder<Locale?>(
                valueListenable: LocaleService.localeNotifier,
                builder: (context, currentLocale, _) {
                  final code =
                      (currentLocale?.languageCode.toLowerCase() ?? 'tr');
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.language, color: _accent),
                    title: Text(context.tr('language_selection')),
                    subtitle: Text(_getLanguageSubtitle(code)),
                    trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                    onTap: _showLanguageDialog,
                  );
                },
              ),
              const Divider(),

              FutureBuilder<bool>(
                future: _privacyOptionsRequired,
                builder: (context, snapshot) {
                  if (snapshot.data != true) return const SizedBox.shrink();
                  final isTurkish =
                      LocaleService.currentLanguageCode.toLowerCase() == 'tr';
                  return Column(
                    children: [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(
                          Icons.privacy_tip_outlined,
                          color: _accent,
                        ),
                        title: Text(
                          isTurkish
                              ? 'Reklam gizlilik tercihleri'
                              : 'Ad privacy options',
                        ),
                        subtitle: Text(
                          isTurkish
                              ? 'Bölgenizde gerekli reklam izinlerini yönetin'
                              : 'Manage required ad consent for your region',
                        ),
                        trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                        onTap: () async {
                          try {
                            await AdmobService.instance
                                .showPrivacyOptionsForm();
                            if (context.mounted) {
                              setState(() {
                                _privacyOptionsRequired = AdmobService.instance
                                    .isPrivacyOptionsRequired();
                              });
                            }
                          } catch (error) {
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Gizlilik tercihleri açılamadı: $error',
                                ),
                              ),
                            );
                          }
                        },
                      ),
                      const Divider(),
                    ],
                  );
                },
              ),

              ValueListenableBuilder<ThemeMode>(
                valueListenable: ThemeService.themeModeNotifier,
                builder: (context, mode, _) {
                  final isDark = mode == ThemeMode.dark;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      isDark ? Icons.dark_mode : Icons.light_mode,
                      color: ThemeService.primaryColor,
                    ),
                    title: Text(context.tr('dark_mode')),
                    subtitle: Text(
                      isDark
                          ? context.tr('dark_mode_on')
                          : context.tr('dark_mode_off'),
                    ),
                    trailing: Switch(
                      value: isDark,
                      activeThumbColor: Colors.white,
                      activeTrackColor: ThemeService.primaryColor,
                      onChanged: (value) async {
                        await ThemeService.setDarkMode(value);
                      },
                    ),
                  );
                },
              ),
              const Divider(),

              // GİZLİ KASA (PRIVATE VAULT) AYARI
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF5436).withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.shield_rounded,
                    color: Color(0xFFFF5436),
                    size: 22,
                  ),
                ),
                title: Text(
                  context.tr('private_vault'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  context.tr('private_vault_description'),
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const PrivateVaultScreen(),
                    ),
                  );
                },
              ),
              const Divider(),

              // =============================================================
              // DESTEK VE İLETİŞİM (SUPPORT & CONTACT)
              // =============================================================
              Text(
                context.tr('support_and_contact'),
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              FutureBuilder<String?>(
                future: _supportUserId,
                builder: (context, snapshot) {
                  final isLoading = snapshot.connectionState != ConnectionState.done;
                  final userId = !isLoading && !snapshot.hasError
                      ? snapshot.data
                      : null;
                  final isTr = context.l10n.locale.languageCode == 'tr';

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 1. ListTile: Destek Kodu (User ID) ve Panoya Kopyalama
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: _accent.withValues(alpha: 0.12),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.fingerprint_rounded,
                            color: _accent,
                            size: 22,
                          ),
                        ),
                        title: Text(
                          context.tr('support_user_id'),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          isLoading
                              ? context.tr('support_id_loading')
                              : userId ?? context.tr('support_id_error'),
                          style: const TextStyle(
                            fontSize: 12,
                            fontFamily: 'monospace',
                            color: Colors.grey,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: userId == null && !isLoading
                            ? IconButton(
                                tooltip: context.tr('support_id_retry'),
                                icon: const Icon(Icons.refresh_rounded, color: _accent),
                                onPressed: () => setState(() {
                                  _supportUserId = _loadSupportUserId();
                                }),
                              )
                            : const Icon(
                                Icons.copy_rounded,
                                size: 18,
                                color: _accent,
                              ),
                        onTap: userId == null
                            ? null
                            : () => _copyUserIdToClipboard(userId, isTr),
                      ),
                      const Divider(),

                      // 2. ListTile: E-posta İletişim Butonu (mailto)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.12),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.mail_outline_rounded,
                            color: Colors.orange,
                            size: 22,
                          ),
                        ),
                        title: Text(
                          context.tr('contact_support'),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: const Text(
                          supportEmail,
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                        trailing: const Icon(
                          Icons.arrow_forward_ios_rounded,
                          size: 16,
                          color: Colors.grey,
                        ),
                        onTap: isLoading
                            ? null
                            : () => _launchSupportEmail(userId, isTr),
                      ),
                    ],
                  );
                },
              ),
              const Divider(),

              // =============================================================
              // GOOGLE PLAY YASAL ZORUNLULUĞU: HESABIMI SİL (DELETE ACCOUNT)
              // =============================================================
              // =============================================================
              // DİĞERLERİ (OTHERS) - 4 MODERN KART
              // =============================================================
              const SizedBox(height: 24),
              _buildSectionHeader(context, title: context.tr('other_section')),
              const SizedBox(height: 12),
              if (_supportsExternalAppOverlay) ...[
                _buildExternalOverlayCard(context),
                const SizedBox(height: 10),
              ],
              if (kDebugMode) ...[
                _buildModernMenuCard(
                  context,
                  icon: Icons.ads_click_rounded,
                  iconColor: const Color(0xFF006673),
                  iconBgColor: const Color(0xFFE0F2F1),
                  title: 'AdMob test reklamları',
                  subtitle: 'Banner, geçiş, açılış ve yerel reklam biçimlerini test edin',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const AdmobTestScreen(),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 10),
              ],
              _buildModernMenuCard(
                context,
                icon: Icons.system_update_rounded,
                iconColor: const Color(0xFF00B4D8),
                iconBgColor: const Color(0xFFE0F2FE),
                title: context.tr('check_for_updates'),
                subtitle: context.tr('check_for_updates_desc'),
                onTap: () => _manualCheckForUpdate(context),
              ),
              const SizedBox(height: 10),
              _buildModernMenuCard(
                context,
                icon: Icons.star_rounded,
                iconColor: const Color(0xFFF59E0B),
                iconBgColor: const Color(0xFFFEF3C7),
                title: context.tr('rate_app'),
                subtitle: context.tr('rate_app_description'),
                onTap: _rateApp,
              ),
              const SizedBox(height: 10),
              _buildModernMenuCard(
                context,
                icon: Icons.share_rounded,
                iconColor: const Color(0xFF3B82F6),
                iconBgColor: const Color(0xFFDBEAFE),
                title: context.tr('share_app'),
                subtitle: context.tr('share_app_description'),
                onTap: _shareApp,
              ),
              const SizedBox(height: 10),
              _buildModernMenuCard(
                context,
                icon: Icons.shield_rounded,
                iconColor: const Color(0xFF10B981),
                iconBgColor: const Color(0xFFD1FAE5),
                title: context.tr('privacy_policy'),
                subtitle: context.tr('privacy_policy_description'),
                onTap: _openPrivacyPolicy,
              ),
              const SizedBox(height: 10),
              _buildModernMenuCard(
                context,
                icon: Icons.lock_outline_rounded,
                iconColor: const Color(0xFF8B5CF6),
                iconBgColor: const Color(0xFFEDE9FE),
                title: context.tr('disclaimer'),
                subtitle: context.tr('disclaimer_description'),
                onTap: () => _showDisclaimerDialog(context),
              ),
              const SizedBox(height: 16),
              const Divider(),

              // =============================================================
              // GOOGLE PLAY YASAL ZORUNLULUĞU: HESABIMI SİL (DELETE ACCOUNT)
              // =============================================================
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.red.shade50,
                  ),
                  child: const Icon(
                    Icons.delete_forever_rounded,
                    color: Colors.redAccent,
                    size: 20,
                  ),
                ),
                title: Text(
                  context.tr('delete_account'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: Colors.redAccent,
                  ),
                ),
                subtitle: Text(
                  context.tr('delete_account_description'),
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: const Icon(
                  Icons.arrow_forward_ios,
                  size: 16,
                  color: Colors.redAccent,
                ),
                onTap: () => _confirmDeleteAccount(context),
              ),
              const Divider(),
              if (AdmobService.enableAds) ...[
                const SizedBox(height: 12),
                const AdmobBannerWidget(
                  margin: EdgeInsets.symmetric(vertical: 6),
                ),
              ],

              // =============================================================
              // 2. GİZLİ TEKNİK AYARLAR (yalnızca 5 dokunuştan sonra görünür)
              // =============================================================
              if (_isDeveloperModeActive) ...[
                const SizedBox(height: 30),
                Row(
                  children: [
                    const Icon(Icons.build_outlined, color: Colors.redAccent),
                    const SizedBox(width: 8),
                    const Text(
                      'Geliştirici Bölümü',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: Colors.redAccent,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _closeDeveloperMode,
                      child: const Text('Kapat'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                // Gerçek backend ayar formu buraya gömülür.
                BackendSettingsPanel(
                  store: widget.store,
                  resolver: widget.resolver,
                ),
                const SizedBox(height: 12),
                Card(
                  color: Theme.of(context).cardColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Abonelik / Premium Test Araçları',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          key: const Key('dev_activate_premium_button'),
                          onPressed: () async {
                            final until =
                                DateTime.now().add(const Duration(days: 30));
                            await SubscriptionScreen.savePremiumStatus(until);
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Test Premium (30 Gün) başarıyla aktif edildi!',
                                ),
                                backgroundColor: Color(0xFF0E7C4B),
                              ),
                            );
                          },
                          icon: const Icon(Icons.workspace_premium_rounded),
                          label: const Text('Test Premium Aktifleştir (30 Gün)'),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFFF5436),
                          ),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          key: const Key('dev_reset_premium_button'),
                          onPressed: () async {
                            await SubscriptionScreen.clearPremiumStatus();
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Premium durumu sıfırlandı (Ücretsiz mod).',
                                ),
                              ),
                            );
                          },
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Premium Durumunu Sıfırla'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _logout() async {
    try {
      await _authService.logout();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.tr('logout_failed'))));
      return;
    }

    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const WelcomeScreen()),
      (route) => false,
    );
  }

  void _confirmDeleteAccount(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
            const SizedBox(width: 8),
            Text(context.tr('delete_account')),
          ],
        ),
        content: Text(
          context.tr('delete_account_warning'),
          style: const TextStyle(fontSize: 14, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(context.tr('btn_cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () async {
              Navigator.of(dialogCtx).pop();
              await _executeDeleteAccount();
            },
            child: Text(context.tr('delete_account_confirm')),
          ),
        ],
      ),
    );
  }

  Future<void> _executeDeleteAccount() async {
    try {
      final guestUserId = await UserIdentityService.getOrCreateUserId();
      await _authService.deleteAccount(guestUserId: guestUserId);

      await StorageService.clearAll();
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(SubscriptionScreen.prefKeyIsPremium);
      await prefs.remove(SubscriptionScreen.prefKeySubscribedAt);
      await prefs.remove(SubscriptionScreen.prefKeyPremiumUntil);
      await prefs.remove(WelcomeScreen.prefKeyHasSeenWelcome);
      await prefs.remove(SecureAuthTokenStore.prefKeyUserEmail);
      await prefs.remove(SecureAuthTokenStore.prefKeyUserName);
      await prefs.remove(SecureAuthTokenStore.prefKeyUserAvatarUrl);
      await UserIdentityService.clearUserId();

      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const WelcomeScreen()),
        (route) => false,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('account_delete_failed')),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  static const String supportEmail = 'admindestekk@gmail.com';

  Future<String?> _loadSupportUserId() async {
    try {
      return await _getEffectiveUserId();
    } catch (error, stackTrace) {
      debugPrint('Destek kodu alınamadı: $error\n$stackTrace');
      return null;
    }
  }

  /// Kullanıcının benzersiz Destek Kodunu (User ID) dinamik olarak çeker
  Future<String> _getEffectiveUserId() async {
    if (await _authService.hasStoredSession) {
      final userId = await _authService.storedUserId;
      if (userId != null && userId.trim().isNotEmpty) {
        return userId.trim();
      }
      throw StateError('Signed-in user ID is unavailable');
    }

    return UserIdentityService.getOrCreateUserId();
  }

  /// Destek kodunu panoya kopyalar ve kullanıcıya SnackBar bildirimi gösterir
  Future<void> _copyUserIdToClipboard(String userId, bool isTurkish) async {
    try {
      await Clipboard.setData(ClipboardData(text: userId));
    } catch (error) {
      debugPrint('Destek kodu kopyalanamadı: $error');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('support_id_copy_error'))),
      );
      return;
    }
    if (!mounted) return;

    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(
              Icons.check_circle_rounded,
              color: Colors.white,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                isTurkish
                    ? 'Destek kodu panoya kopyalandı!'
                    : 'Support code copied to clipboard!',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF0E7C4B),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  /// E-posta uygulamasını otomatik açarak [VidSave Destek - ID: UserID] konusuyla hazır mail taslağı oluşturur
  Future<void> _launchSupportEmail(String? userId, bool isTurkish) async {
    final subject = userId == null
        ? '[VidSave Destek]'
        : '[VidSave Destek - ID: $userId]';
    final idLine = userId == null
        ? (isTurkish ? 'Destek kodu alınamadı.' : 'Support code unavailable.')
        : (isTurkish ? 'Kullanıcı ID / Destek Kodu: $userId' : 'User ID / Support Code: $userId');
    final body = isTurkish
        ? 'Merhaba VidSave Destek Ekibi,\n\n$idLine\n\nYaşadığım sorun / Geri bildirimim:\n'
        : 'Hello VidSave Support Team,\n\n$idLine\n\nIssue / Feedback:\n';

    final emailLaunchUri = Uri(
      scheme: 'mailto',
      path: supportEmail,
      query: 'subject=${Uri.encodeComponent(subject)}&body=${Uri.encodeComponent(body)}',
    );

    var launched = false;
    try {
      launched = await launchUrl(
        emailLaunchUri,
        mode: LaunchMode.externalApplication,
      );
    } catch (error) {
      debugPrint('Destek e-postası açılamadı: $error');
    }
    if (launched) return;

    try {
      await Clipboard.setData(const ClipboardData(text: supportEmail));
    } catch (error) {
      debugPrint('Destek e-postası kopyalanamadı: $error');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('support_email_copy_error')),
          backgroundColor: Colors.orange.shade800,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          isTurkish
              ? 'E-posta uygulaması açılamadı. $supportEmail adresi panoya kopyalandı.'
              : 'Could not open mail app. $supportEmail copied to clipboard.',
        ),
        backgroundColor: Colors.orange.shade800,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // =============================================================
  // DİĞERLERİ BÖLÜMÜ YARDIMCI WIDGET'LARI VE METODLARI
  // =============================================================

  Widget _buildSectionHeader(BuildContext context, {required String title}) {
    return Row(
      children: [
        Container(
          width: 4,
          height: 20,
          decoration: BoxDecoration(
            color: _accent,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          title,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
          ),
        ),
      ],
    );
  }

  Widget _buildExternalOverlayCard(BuildContext context) {
    final status = _externalOverlayStatus;
    final permissionText = status == null
        ? 'İzin durumu kontrol ediliyor…'
        : !status.canDrawOverlays
        ? 'Kullanmak için “Diğer uygulamaların üzerinde göster” izni gerekir.'
        : status.enabled && !status.notificationsEnabled
        ? 'Bildirim kapalı; indirme bildirimi üst çubukta görünmeyebilir.'
        : 'VidSave düğmesi diğer uygulamaların üzerinde görünür.';

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDF2F7), width: 1.2),
      ),
      child: Material(
        color: Colors.transparent,
        child: Column(
          children: [
            SwitchListTile(
              key: const ValueKey('external_app_download_overlay_switch'),
              value: status?.enabled ?? false,
              onChanged: _externalOverlayLoading || status == null
                  ? null
                  : _toggleExternalOverlay,
              secondary: const Icon(Icons.picture_in_picture_alt_rounded),
              title: const Text(
                'Diğer uygulamalarda İNDİR',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(permissionText),
            ),
            if (_externalOverlayLoading)
              const LinearProgressIndicator(minHeight: 2),
            if (status != null && status.enabled && !status.notificationsEnabled)
              TextButton(
                onPressed: () async {
                  try {
                    await ExternalAppDownloadOverlay.openNotificationSettings();
                  } catch (error) {
                    if (!mounted) return;
                    setState(() => _externalOverlayError =
                        'Bildirim ayarları açılamadı: $error');
                  }
                },
                child: const Text('Bildirim Ayarları'),
              ),
            if (_externalOverlayError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _externalOverlayError!,
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _refreshExternalOverlayStatus,
                      child: const Text('Tekrar Dene'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildModernMenuCard(
    BuildContext context, {
    required IconData icon,
    required Color iconColor,
    required Color iconBgColor,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF1E262B) : Colors.white;
    final borderColor = isDark
        ? const Color(0xFF2C353D)
        : const Color(0xFFEDF2F7);

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: iconBgColor,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: iconColor, size: 24),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark
                              ? Colors.white60
                              : const Color(0xFF718096),
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 16,
                  color: isDark ? Colors.white38 : const Color(0xFFA0AEC0),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 1. Güncellemeleri Denetle: Google Play Store ve Firebase üzerinden kontrol
  Future<void> _manualCheckForUpdate(BuildContext context) async {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(context.tr('checking_updates')),
        duration: const Duration(seconds: 2),
      ),
    );

    final result = await AppUpdateService.instance.checkForUpdate();
    if (!context.mounted) return;

    if (result.hasUpdate) {
      await UpdateDialog.show(context, updateResult: result);
    } else {
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              const Icon(Icons.check_circle_rounded, color: Color(0xFF10B981)),
              const SizedBox(width: 8),
              Text(context.tr('app_up_to_date')),
            ],
          ),
          content: Text(
            '${context.tr('app_up_to_date_desc')}\n(v${result.currentVersion}+${result.currentBuildNumber})',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(context.tr('got_it')),
            ),
          ],
        ),
      );
    }
  }

  /// 1. Bizi Değerlendirin: in_app_review ile Google Play Store puanı & yorumu
  Future<void> _rateApp() async {
    try {
      final InAppReview inAppReview = InAppReview.instance;
      if (await inAppReview.isAvailable()) {
        await inAppReview.requestReview();
      } else {
        await inAppReview.openStoreListing(
          appStoreId: 'dev.admindestekk.vidsave',
        );
      }
    } catch (_) {
      final fallbackUri = Uri.parse(
        'https://play.google.com/store/apps/details?id=dev.admindestekk.vidsave',
      );
      try {
        await launchUrl(fallbackUri, mode: LaunchMode.externalApplication);
      } catch (_) {}
    }
  }

  /// 2. Uygulamayı Paylaş: share_plus ile sistem paylaşım menüsü
  Future<void> _shareApp() async {
    final isTr = LocaleService.currentLanguageCode == 'tr';
    const playStoreLink =
        'https://play.google.com/store/apps/details?id=dev.admindestekk.vidsave';

    final shareText = isTr
        ? 'VidSave ile tüm video ve MP3\'leri ışık hızında indir! Link: $playStoreLink'
        : 'Download all videos & MP3s at lightning speed with VidSave! Link: $playStoreLink';

    try {
      await SharePlus.instance.share(
        ShareParams(
          text: shareText,
          subject: isTr ? 'VidSave Video & MP3 İndirici' : 'VidSave Downloader',
        ),
      );
    } catch (e) {
      debugPrint('Share error: $e');
    }
  }

  /// 3. Gizlilik Politikası: Uygulama içi tam metin ekranını açar (çevrimdışı ve web destekli)
  void _openPrivacyPolicy() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const PrivacyPolicyScreen()),
    );
  }

  /// 4. Sorumluluk Reddi (Disclaimer): Şık yasal bilgilendirme modalı
  void _showDisclaimerDialog(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: isDark ? const Color(0xFF1E262B) : Colors.white,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFF8B5CF6).withValues(alpha: 0.15),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.gavel_rounded,
                color: Color(0xFF8B5CF6),
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              context.tr('disclaimer'),
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr('disclaimer_body'),
              style: const TextStyle(
                fontSize: 14,
                height: 1.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              context.tr('disclaimer_scope'),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: isDark ? Colors.white60 : Colors.grey.shade600,
              ),
            ),
          ],
        ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _accent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            ),
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(context.tr('got_it')),
          ),
        ],
      ),
    );
  }
}

/// Backend adresi ve API anahtarını düzenleyen, kaydeden ve sınayan form.
///
/// Daha önce `main.dart` içinde özel bir sayfa (`_BackendSettingsPage`) olarak
/// duruyordu; artık gizli geliştirici bölümünden gömülebilmesi için bağımsız bir
/// widget hâline getirildi.
class BackendSettingsPanel extends StatefulWidget {
  const BackendSettingsPanel({
    super.key,
    required this.store,
    required this.resolver,
  });

  final BackendSettingsStore store;
  final BackendMediaResolver resolver;

  @override
  State<BackendSettingsPanel> createState() => _BackendSettingsPanelState();
}

class _BackendSettingsPanelState extends State<BackendSettingsPanel> {
  final _formKey = GlobalKey<FormState>();
  final _baseUrlController = TextEditingController();
  final _apiKeyController = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  bool _obscureApiKey = true;
  String? _message;
  bool _messageIsError = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    try {
      final settings = await widget.store.load();
      if (!mounted) return;
      _baseUrlController.text = settings.baseUrl;
      _apiKeyController.text = settings.apiKey;
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _message = 'Ayarlar okunamadı: $error';
        _messageIsError = true;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  BackendSettings? _settingsFromForm() {
    if (!_formKey.currentState!.validate()) return null;
    try {
      return BackendSettings.fromInput(
        baseUrl: _baseUrlController.text,
        apiKey: _apiKeyController.text,
      );
    } on FormatException catch (error) {
      setState(() {
        _message = error.message;
        _messageIsError = true;
      });
      return null;
    }
  }

  Future<void> _saveSettings({bool testConnection = false}) async {
    final settings = _settingsFromForm();
    if (settings == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _message = testConnection ? 'Backend bağlantısı sınanıyor…' : null;
      _messageIsError = false;
    });
    try {
      if (testConnection) {
        await widget.resolver.testConnection(settings: settings);
      }
      await widget.store.save(settings);
      if (!mounted) return;
      _baseUrlController.text = settings.baseUrl;
      setState(() {
        _message = testConnection
            ? 'Bağlantı başarılı; ayarlar güvenli biçimde kaydedildi.'
            : 'Ayarlar güvenli biçimde kaydedildi.';
        _messageIsError = false;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _message = error is MediaResolverException
            ? error.message
            : 'Ayarlar kaydedilemedi: $error';
        _messageIsError = true;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _baseUrlController,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Backend adresi',
              hintText: 'https://vidsave-q7ut.onrender.com',
              prefixIcon: Icon(Icons.dns_outlined),
              border: OutlineInputBorder(),
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Backend adresini girin.';
              }
              try {
                BackendSettings.fromInput(
                  baseUrl: value,
                  apiKey: _apiKeyController.text,
                );
              } on FormatException catch (error) {
                return error.message;
              }
              return null;
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _apiKeyController,
            obscureText: _obscureApiKey,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'API anahtarı (isteğe bağlı)',
              prefixIcon: const Icon(Icons.key_outlined),
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _obscureApiKey ? 'Anahtarı göster' : 'Anahtarı gizle',
                onPressed: () =>
                    setState(() => _obscureApiKey = !_obscureApiKey),
                icon: Icon(
                  _obscureApiKey ? Icons.visibility : Icons.visibility_off,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Emülatör: http://10.0.2.2:8787 · Gerçek telefon: '
            'http://bilgisayarın-LAN-IP:8787. Android yayın sürümünde '
            'HTTP yerine HTTPS gerekir.',
            style: TextStyle(color: Color(0xFF74838D), fontSize: 12),
          ),
          const SizedBox(height: 10),
          const Text(
            'API anahtarı cihazın şifreli güvenli deposunda tutulur. Uygulama '
            'sahibinin cihaz erişimi varsa anahtar yine çıkarılabilir; üretimde '
            'kullanıcıya özel kısa ömürlü kimlik bilgisi tercih edin.',
            style: TextStyle(color: Color(0xFF74838D), fontSize: 12),
          ),
          if (_message != null) ...[
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _messageIsError
                    ? const Color(0xFFFFF0EF)
                    : const Color(0xFFE5F3F4),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                _message!,
                style: TextStyle(
                  color: _messageIsError
                      ? const Color(0xFF9C2F29)
                      : const Color(0xFF17656D),
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _busy ? null : () => _saveSettings(testConnection: true),
            icon: _busy
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.wifi_tethering_rounded),
            label: const Text('Bağlantıyı Sına ve Kaydet'),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _busy ? null : _saveSettings,
            icon: const Icon(Icons.save_outlined),
            label: const Text('Sadece Kaydet'),
          ),
        ],
      ),
    );
  }
}
