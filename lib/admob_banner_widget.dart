import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import 'admob_service.dart';
import 'services/ad_shield_service.dart';

/// Uyarlanabilir banner reklam bileşeni.
///
/// Özellikler:
/// - AdShield engeli altında reklam isteği göndermez ve tamamen gizlenir.
/// - Test ve Web ortamlarında çökmeyi önler (`SizedBox.shrink()` döner).
/// - İçerikle karışmaması için net bir reklam etiketi ("REKLAM") ve ayracı içerir (Politika gereksinimi).
/// - Widget bellekten atıldığında `BannerAd` kaynağını güvenle dispose eder.
class AdmobBannerWidget extends StatefulWidget {
  const AdmobBannerWidget({
    super.key,
    this.showBadge = true,
    this.margin = const EdgeInsets.symmetric(vertical: 8),
  });

  final bool showBadge;
  final EdgeInsetsGeometry margin;

  @override
  State<AdmobBannerWidget> createState() => _AdmobBannerWidgetState();
}

class _AdmobBannerWidgetState extends State<AdmobBannerWidget> {
  BannerAd? _bannerAd;
  bool _isLoaded = false;
  bool _isSuppressed = false;
  int _loadGeneration = 0;
  int? _requestedWidth;

  Future<void> _checkAdShieldAndLoad(int width) async {
    final generation = ++_loadGeneration;
    if (!AdmobService.enableAds || !AdmobService.supportsAds) {
      return;
    }
    if (AdmobService.instance.isRunningInTest) return;

    final isBlocked = await AdShieldService.instance.isAdBlocked();
    if (!mounted || generation != _loadGeneration) return;
    if (isBlocked) {
      setState(() {
        _isSuppressed = true;
        _isLoaded = false;
      });
      _bannerAd?.dispose();
      _bannerAd = null;
      return;
    }
    if (_isSuppressed) setState(() => _isSuppressed = false);
    if (_bannerAd != null) return;

    await AdmobService.instance.initialize();
    if (!mounted ||
        generation != _loadGeneration ||
        await AdShieldService.instance.isAdBlocked()) {
      return;
    }
    if (!mounted || generation != _loadGeneration) return;
    if (!AdmobService.instance.isInitialized ||
        !AdmobService.instance.canRequestAds) {
      return;
    }

    final size = await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(
      width,
    );
    if (!mounted || generation != _loadGeneration) return;
    if (size == null) {
      debugPrint('AdmobBannerWidget: Uyarlanabilir banner boyutu alınamadı.');
      return;
    }
    _loadBannerAd(size);
  }

  void _loadBannerAd(AnchoredAdaptiveBannerAdSize size) {
    _bannerAd?.dispose();
    final ad = BannerAd(
      adUnitId: AdmobService.bannerAdUnitId,
      size: size,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdClicked: (ad) {
          debugPrint(
            'AdmobBannerWidget: Banner tıklandı, AdShieldService kaydı alınıyor.',
          );
          AdShieldService.instance.registerAdClick().then((newlyBlocked) {
            if (newlyBlocked && mounted) {
              setState(() {
                _isSuppressed = true;
                _isLoaded = false;
              });
              _bannerAd?.dispose();
              _bannerAd = null;
            }
          });
        },
        onAdLoaded: (ad) async {
          final isBlocked = await AdShieldService.instance.isAdBlocked();
          if (!mounted || isBlocked || !identical(_bannerAd, ad)) {
            if (identical(_bannerAd, ad)) _bannerAd = null;
            ad.dispose();
            return;
          }
          setState(() {
            _bannerAd = ad as BannerAd;
            _isLoaded = true;
          });
        },
        onAdFailedToLoad: (ad, error) {
          ad.dispose();
          if (mounted && identical(_bannerAd, ad)) {
            setState(() {
              _bannerAd = null;
              _isLoaded = false;
            });
          }
          debugPrint('AdmobBannerWidget: Banner yüklenemedi: $error');
        },
      ),
    );

    _bannerAd = ad;
    ad.load();
  }

  @override
  void dispose() {
    _loadGeneration++;
    _bannerAd?.dispose();
    _bannerAd = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AdmobService.enableAds ||
        (!AdmobService.supportsAds && !AdmobService.instance.isRunningInTest) ||
        kIsWeb ||
        AdmobService.instance.isRunningInTest) {
      return const SizedBox.shrink();
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;

    return LayoutBuilder(
      builder: (context, constraints) {
        final margin = widget.margin.resolve(Directionality.of(context));
        final availableWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final width = (availableWidth - margin.horizontal).floor();
        if (width > 0 && width != _requestedWidth) {
          _requestedWidth = width;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _requestedWidth != width) return;
            setState(() {
              _isLoaded = false;
              _bannerAd?.dispose();
              _bannerAd = null;
            });
            _checkAdShieldAndLoad(width);
          });
        }
        if (_isSuppressed || !_isLoaded || _bannerAd == null) {
          return const SizedBox.shrink();
        }
        return Container(
          margin: widget.margin,
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.showBadge) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: isDark ? Colors.white10 : Colors.black12,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'REKLAM',
                          style: TextStyle(
                            fontSize: 9,
                            letterSpacing: 0.6,
                            fontWeight: FontWeight.w700,
                            color: isDark ? Colors.white38 : Colors.black45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              SizedBox(
                width: _bannerAd!.size.width.toDouble(),
                height: _bannerAd!.size.height.toDouble(),
                child: AdWidget(ad: _bannerAd!),
              ),
            ],
          ),
        );
      },
    );
  }
}
