import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
class AdBannerWidget extends StatefulWidget {
  const AdBannerWidget({
    super.key,
    this.showBadge = true,
    this.margin = EdgeInsets.zero,
    this.respectBottomSafeArea = false,
  });

  final bool showBadge;
  final EdgeInsetsGeometry margin;
  final bool respectBottomSafeArea;

  @override
  State<AdBannerWidget> createState() => _AdBannerWidgetState();
}

class _AdBannerWidgetState extends State<AdBannerWidget> {
  BannerAd? _bannerAd;
  bool _isLoaded = false;
  bool _isSuppressed = false;
  int _loadGeneration = 0;
  int? _requestedWidth;
  int? _requestedMaxAdHeight;
  Orientation? _requestedOrientation;

  Future<void> _checkAdShieldAndLoad(
    int width,
    int maxAdHeight,
    int generation,
  ) async {
    if (width <= 0 || maxAdHeight <= 0) return;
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
    final selectedSize = selectBannerSize(size, width, maxAdHeight);
    if (selectedSize == null) {
      debugPrint('AdBannerWidget: Kullanılabilir alana uygun banner boyutu yok.');
      return;
    }
    await _loadBannerAd(selectedSize, generation);
  }

  Future<void> _loadBannerAd(
    AdSize size,
    int generation,
  ) async {
    _bannerAd?.dispose();
    final ad = BannerAd(
      adUnitId: AdmobService.bannerAdUnitId,
      size: size,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdClicked: (ad) {
          debugPrint(
            'AdBannerWidget: Banner tıklandı, AdShieldService kaydı alınıyor.',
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
          if (!identical(_bannerAd, ad)) return;
          if (!mounted || isBlocked || generation != _loadGeneration) {
            _bannerAd = null;
            ad.dispose();
            return;
          }
          setState(() {
            _bannerAd = ad as BannerAd;
            _isLoaded = true;
          });
        },
        onAdFailedToLoad: (ad, error) {
          _discardBanner(ad);
          debugPrint('AdBannerWidget: Banner yüklenemedi: $error');
        },
      ),
    );

    _bannerAd = ad;
    try {
      await ad.load();
    } on PlatformException catch (error, stackTrace) {
      _discardBanner(ad);
      debugPrint('AdBannerWidget: Banner yüklenemedi: $error\n$stackTrace');
    } on MissingPluginException catch (error, stackTrace) {
      _discardBanner(ad);
      debugPrint('AdBannerWidget: Banner yüklenemedi: $error\n$stackTrace');
    }
  }

  void _discardBanner(Ad ad) {
    if (!identical(_bannerAd, ad)) return;
    if (mounted) {
      setState(() {
        _bannerAd = null;
        _isLoaded = false;
      });
    } else {
      _bannerAd = null;
    }
    ad.dispose();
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
        final safeBottom = widget.respectBottomSafeArea
            ? MediaQuery.paddingOf(context).bottom
            : 0.0;
        final availableHeight = constraints.maxHeight.isFinite
            ? math.min(65.0, constraints.maxHeight - safeBottom)
            : 65.0;
        final maxAdHeight = (availableHeight -
                margin.vertical -
                (widget.showBadge ? 15 : 0))
            .floor();
        final orientation = MediaQuery.orientationOf(context);
        if (width != _requestedWidth ||
            maxAdHeight != _requestedMaxAdHeight ||
            orientation != _requestedOrientation) {
          _requestedWidth = width;
          _requestedMaxAdHeight = maxAdHeight;
          _requestedOrientation = orientation;
          final generation = ++_loadGeneration;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                _requestedWidth != width ||
                _requestedMaxAdHeight != maxAdHeight ||
                _requestedOrientation != orientation ||
                generation != _loadGeneration) {
              return;
            }
            setState(() {
              _isLoaded = false;
              _bannerAd?.dispose();
              _bannerAd = null;
            });
            _checkAdShieldAndLoad(width, maxAdHeight, generation);
          });
        }
        final bannerAd = _bannerAd;
        if (_isSuppressed ||
            !_isLoaded ||
            bannerAd == null ||
            bannerAd.size.width > width ||
            bannerAd.size.height > maxAdHeight) {
          return const SizedBox.shrink();
        }
        final banner = buildBannerContent(
          bannerAd: bannerAd,
          margin: widget.margin,
          showBadge: widget.showBadge,
          isDark: isDark,
          child: AdWidget(ad: bannerAd),
        );
        return widget.respectBottomSafeArea
            ? SafeArea(left: false, top: false, right: false, child: banner)
            : banner;
      },
    );
  }
}

@visibleForTesting
AdSize? selectBannerSize(AdSize? adaptive, int width, int maxHeight) {
  bool fits(AdSize size) =>
      size.width > 0 &&
      size.height > 0 &&
      size.width <= width &&
      size.height <= maxHeight;

  if (adaptive != null && fits(adaptive)) return adaptive;
  return fits(AdSize.banner) ? AdSize.banner : null;
}

@visibleForTesting
Widget buildBannerContent({
  required BannerAd bannerAd,
  required EdgeInsetsGeometry margin,
  required bool showBadge,
  required bool isDark,
  required Widget child,
}) {
  return Padding(
    padding: margin,
    child: Center(
      heightFactor: 1,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showBadge)
            SizedBox(
              height: 15,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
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
                ),
              ),
            ),
          SizedBox(
            width: bannerAd.size.width.toDouble(),
            height: bannerAd.size.height.toDouble(),
            child: child,
          ),
        ],
      ),
    ),
  );
}
