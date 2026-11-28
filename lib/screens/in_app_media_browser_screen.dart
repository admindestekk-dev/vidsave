import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:http/http.dart' as http;

import '../admob_service.dart';
import '../downloads_screen.dart';
import '../download_exception_handler.dart';
import '../clipboard_auto_download_service.dart';
import '../download_format_sheet.dart';
import '../media_downloader.dart';
import '../services/micro_toast.dart';
import '../services/api_service.dart';
import '../services/unified_download_engine.dart';
import '../social_webview_policy.dart';
import '../universal_scraper.dart';
import '../youtube_restriction.dart';

const List<String> _adBlockUrlFilters = [
  r'.*googleads.*',
  r'.*doubleclick.*',
  r'.*adservice.*',
  r'.*popads.*',
  r'.*adsterra.*',
  r'.*googlesyndication.*',
  r'.*googleadservices.*',
  r'.*googletagmanager.*',
  r'.*google-analytics.*',
  r'.*adnxs.*',
  r'.*adsrvr.*',
  r'.*adform.*',
  r'.*adroll.*',
  r'.*taboola.*',
  r'.*outbrain.*',
  r'.*criteo.*',
  r'.*scorecardresearch.*',
  r'.*doubleverify.*',
  r'.*propellerads.*',
];

final List<inapp.ContentBlocker> initialContentBlockers =
    List<inapp.ContentBlocker>.unmodifiable(
      _adBlockUrlFilters.map(
        (urlFilter) => inapp.ContentBlocker(
          trigger: inapp.ContentBlockerTrigger(
            urlFilter: urlFilter,
            urlFilterIsCaseSensitive: false,
          ),
          action: inapp.ContentBlockerAction(
            type: inapp.ContentBlockerActionType.BLOCK,
          ),
        ),
      ),
    );

/// Web tarayıcısı yönlendirme politikası (Navigation Policy)
enum NavigationActionPolicy {
  /// İsteği iptal eder, tarayıcının harici şemaya geçmesini engeller.
  CANCEL,

  /// İsteğe izin verir, sayfanın normal akışında yüklenmesini sağlar.
  ALLOW,
}

bool isDownloadButtonAllowedUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      uri.host.isEmpty ||
      (!uri.isScheme('http') && !uri.isScheme('https'))) {
    return false;
  }
  return !isYouTubeUrl(url);
}

bool openInstagramBrowserFallback(
  BuildContext context,
  Object error,
  String url,
) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      (!uri.isScheme('http') && !uri.isScheme('https')) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return false;
  }

  final instagramLoginRequired =
      error is ApiException &&
      error.code == 'INSTAGRAM_LOGIN_REQUIRED' &&
      uri.isScheme('https') &&
      _isInstagramHost(uri.host) &&
      _sameInstagramPost(url, url);
  if (!instagramLoginRequired &&
      !DownloadExceptionHandler.isAccessRestricted(error)) {
    return false;
  }

  unawaited(
    DownloadExceptionHandler.showAccessRestrictedDialog(
      context,
      error: error,
      onOpenBrowser: () => openInAppMediaBrowser(context, url),
    ),
  );
  return true;
}

bool openInAppMediaBrowser(BuildContext context, String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      (!uri.isScheme('http') && !uri.isScheme('https')) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return false;
  }

  unawaited(
    Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        builder: (_) => InAppMediaBrowserScreen(
          initialUrl: uri.toString(),
          showDownloadButton: false,
          enableMediaDetection: false,
          watchClipboard: false,
        ),
      ),
    ),
  );
  return true;
}

bool openSocialBrowserDownload(
  BuildContext context,
  String url, {
  required DownloadKind kind,
  bool applyWatermark = true,
  bool autoDownload = true,
}) {
  final normalized = normalizeSocialWebUrl(url);
  if (normalized == null) return false;
  unawaited(
    Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        builder: (_) => InAppMediaBrowserScreen(
          initialUrl: normalized,
          automaticSocialKind: autoDownload ? kind : null,
          automaticApplyWatermark: applyWatermark,
          watchClipboard: false,
        ),
      ),
    ),
  );
  return true;
}

bool _isInstagramHost(String host) {
  final normalized = host.toLowerCase();
  return normalized == 'instagram.com' ||
      normalized.endsWith('.instagram.com') ||
      normalized == 'instagr.am' ||
      normalized.endsWith('.instagr.am');
}

bool _sameInstagramPost(String first, String second) {
  final a = Uri.tryParse(first);
  final b = Uri.tryParse(second);
  if (a == null || b == null ||
      !a.isScheme('https') || !b.isScheme('https') ||
      !_isInstagramHost(a.host) || !_isInstagramHost(b.host)) {
    return false;
  }
  final path = a.path.replaceAll(RegExp(r'/+$'), '');
  return RegExp(r'^/(reel|p|tv)/[^/]+$').hasMatch(path) &&
      path == b.path.replaceAll(RegExp(r'/+$'), '');
}

bool _isInstagramMediaUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.isScheme('https') ||
      uri.userInfo.isNotEmpty || uri.port != 443) {
    return false;
  }
  final host = uri.host.toLowerCase();
  return host == 'cdninstagram.com' || host.endsWith('.cdninstagram.com') ||
      host == 'fbcdn.net' || host.endsWith('.fbcdn.net');
}

class _CapturedSocialMediaResolver implements MediaResolver {
  _CapturedSocialMediaResolver(this.pageUrl, this.platform, this.controller);

  final String pageUrl;
  final SocialWebPlatform platform;
  final inapp.InAppWebViewController? controller;

  @override
  Future<ResolvedMedia> resolve(
    Uri source,
    DownloadKind kind, {
    int? height,
    double? startTime,
    double? endTime,
    String? audioEffect,
  }) async {
    if (!isSocialMediaCdn(source.toString(), platform)) {
      throw const MediaDownloadException('Güvenilir bir video adresi bulunamadı.');
    }
    return ResolvedMedia(
      url: source,
      fileName: '${platform.name}_${DateTime.now().millisecondsSinceEpoch}.mp4',
      mimeType: 'video/mp4',
      byteStreamProvider: () => _downloadFromWebView(source),
    );
  }

  Stream<List<int>> _downloadFromWebView(Uri source) async* {
    if (platform == SocialWebPlatform.tiktok && controller != null) {
      yield* downloadCapturedWebViewStream(
        source,
        Uri.parse(pageUrl),
        platform,
        execute: (body, arguments) async {
          final result = await controller!.callAsyncJavaScript(
            functionBody: body,
            arguments: arguments,
          );
          if (result == null || result.error != null) {
            throw MediaDownloadException(
              'Tarayıcıdaki video okunamadı: ${result?.error ?? "yanıt alınamadı"}.',
            );
          }
          return result.value;
        },
        currentPage: () async => (await controller!.getUrl())?.toString(),
      );
      return;
    }
    final cookies = await inapp.CookieManager.instance().getCookies(
      url: inapp.WebUri(source.toString()),
    );
    yield* downloadCapturedSocialStream(
      source,
      Uri.parse(pageUrl),
      platform,
      cookies.map((cookie) => '${cookie.name}=${cookie.value}').join('; '),
    );
  }

  @override
  Future<MediaPreview> preview(Uri source, DownloadKind kind) =>
      throw UnsupportedError('Yakalanan video için önizleme desteklenmiyor.');

  @override
  Future<List<SearchResultItem>> search(String query) =>
      throw UnsupportedError('Yakalanan video için arama desteklenmiyor.');
}

@visibleForTesting
Stream<List<int>> downloadCapturedWebViewStream(
  Uri source,
  Uri page,
  SocialWebPlatform platform, {
  required Future<dynamic> Function(String, Map<String, dynamic>) execute,
  required Future<String?> Function() currentPage,
}) async* {
  final post = socialPostIdentity(page.toString(), platform);
  if (post == null || !isSocialMediaCdn(source.toString(), platform)) {
    throw const MediaDownloadException('Güvenilir bir video adresi bulunamadı.');
  }
  Future<void> checkPage() async {
    final current = await currentPage();
    if (current == null || socialPostIdentity(current, platform) != post) {
      throw const MediaDownloadException('Video sayfası değişti; indirme durduruldu.');
    }
  }

  var started = false;
  try {
    await checkPage();
    final result = await execute('''
      if (![...document.querySelectorAll('video')].some(v => v.currentSrc === url)) {
        throw new Error('Aktif video artık bulunamadı');
      }
      const response = await fetch(url, {credentials: 'include', redirect: 'error'});
      const type = (response.headers.get('content-type') || '').toLowerCase();
      if (response.status !== 200 || !type.startsWith('video/mp4') || !response.body) {
        throw new Error('MP4 akışına erişilemedi (HTTP ' + response.status + ')');
      }
      const length = response.headers.get('content-length');
      window.__vidsaveStream = {
        reader: response.body.getReader(), pending: null, offset: 0,
        length: length && /^\\d+\$/.test(length) ? Number(length) : null,
        received: 0
      };
      return true;
    ''', {'url': source.toString()});
    if (result != true) {
      throw const MediaDownloadException('Tarayıcıdaki video akışı başlatılamadı.');
    }
    started = true;
    while (true) {
      await checkPage();
      final result = await execute('''
        const state = window.__vidsaveStream;
        if (!state) throw new Error('Video akışı bulunamadı');
        if (!state.pending || state.offset >= state.pending.length) {
          const next = await state.reader.read();
          if (next.done) {
            if (state.length !== null && state.received !== state.length) {
              throw new Error('Video akışı eksik');
            }
            return {done: true};
          }
          state.pending = next.value;
          state.offset = 0;
        }
        const part = state.pending.subarray(state.offset, state.offset + 65536);
        state.offset += part.length;
        state.received += part.length;
        let binary = '';
        for (let i = 0; i < part.length; i++) binary += String.fromCharCode(part[i]);
        return {done: false, data: btoa(binary)};
      ''', const {});
      if (result is! Map || result['done'] is! bool) {
        throw const MediaDownloadException('Tarayıcıdan geçersiz video verisi alındı.');
      }
      if (result['done'] == true) break;
      final data = result['data'];
      if (data is! String || data.isEmpty) {
        throw const MediaDownloadException('Tarayıcıdan boş video verisi alındı.');
      }
      yield base64Decode(data);
    }
  } finally {
    if (started) {
      try {
        await execute('''
          const state = window.__vidsaveStream;
          delete window.__vidsaveStream;
          if (state) await state.reader.cancel();
          return true;
        ''', const {});
      } catch (error) {
        debugPrint('Tarayıcı video akışı kapatılamadı: $error');
      }
    }
  }
}

@visibleForTesting
Stream<List<int>> downloadCapturedSocialStream(
  Uri source,
  Uri page,
  SocialWebPlatform platform,
  String cookieHeader, {
  http.Client Function()? clientFactory,
}) async* {
    if (!isSocialMediaCdn(source.toString(), platform) ||
        socialWebPlatform(page.toString()) != platform) {
      throw const MediaDownloadException('Güvenilir bir video adresi bulunamadı.');
    }
    final client = clientFactory?.call() ?? http.Client();
    try {
      final request = http.Request('GET', source)
        ..followRedirects = false
        ..headers['User-Agent'] = kUniversalMobileUserAgent
        ..headers['Referer'] = '${page.origin}/'
        ..headers['Accept-Encoding'] = 'identity';
      if (cookieHeader.isNotEmpty) {
        request.headers['Cookie'] = cookieHeader;
      }
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw MediaDownloadException(
          'Video akışına erişilemedi (HTTP ${response.statusCode}).',
        );
      }
      final contentType = (response.headers['content-type'] ?? '').toLowerCase();
      if (contentType.isNotEmpty &&
          !contentType.startsWith('video/mp4') &&
          !contentType.startsWith('application/octet-stream')) {
        throw const MediaDownloadException('Desteklenen MP4 video akışı bulunamadı.');
      }
      yield* response.stream;
    } finally {
      client.close();
    }
}

/// Harici şemaları (fb://, whatsapp://, intent:// vb.) havada yakalayan ve
/// net::ERR_UNKNOWN_URL_SCHEME beyaz ekran hatasını önleyen güvenlik filtresi.
NavigationActionPolicy shouldOverrideUrlLoading(String url) {
  final cleanUrl = url.trim().toLowerCase();
  final isHttp =
      cleanUrl.startsWith('http://') || cleanUrl.startsWith('https://');

  if (!isHttp) {
    debugPrint('[VidSave Koruma] Harici uygulama linki engellendi: $url');
    return NavigationActionPolicy.CANCEL;
  }

  return NavigationActionPolicy.ALLOW;
}

/// VidSave Dahili Sosyal Medya Tarayıcısı (In-App Media Browser)
///
/// Özellikler:
/// - Kullanıcı Instagram, TikTok, YouTube vb. gezinirken arka planda çalışan
///   JavaScript Injection ile DOM'daki `<video src="...">`, `source` ve medya linklerini anlık yakalar.
/// - Video yakalandığında sağ altta parlayan neon turuncu 'VidSave İndir' aksiyon butonu belirir.
/// - Tıklandığında doğrudan uygulamanın Hızlı İndirme diyaloğunu açar.
class InAppMediaBrowserScreen extends StatefulWidget {
  const InAppMediaBrowserScreen({
    super.key,
    this.initialUrl = 'https://www.google.com',
    this.onCloseTab,
    this.showDownloadButton = true,
    this.enableMediaDetection = true,
    this.watchClipboard = true,
    this.automaticInstagramDownload = false,
    this.automaticSocialKind,
    this.automaticApplyWatermark = true,
    @visibleForTesting this.webViewBuilder,
    @visibleForTesting this.onAutomaticMediaDownload,
  });

  final String initialUrl;
  final VoidCallback? onCloseTab;
  final bool showDownloadButton;
  final bool enableMediaDetection;
  final bool watchClipboard;
  final bool automaticInstagramDownload;
  final DownloadKind? automaticSocialKind;
  final bool automaticApplyWatermark;
  final WidgetBuilder? webViewBuilder;
  final Future<void> Function(String url)? onAutomaticMediaDownload;

  @override
  State<InAppMediaBrowserScreen> createState() =>
      InAppMediaBrowserScreenState();
}

class InAppMediaBrowserScreenState extends State<InAppMediaBrowserScreen> {
  static const MethodChannel _downloadsChannel = MethodChannel(
    'vidsave/public_downloads',
  );

  inapp.InAppWebViewController? _controller;
  final TextEditingController _urlBarController = TextEditingController();

  bool _isLoading = true;
  String? _detectedVideoUrl;
  bool _isVideoActive = false;
  String _pageTitle = '';
  bool _isInlineDownloading = false;
  double? _inlineDownloadProgress;
  String _inlineDownloadSpeed = '';
  bool _automaticDownloadStarted = false;
  bool _automaticUnsupportedStream = false;
  bool _automaticDownloadFailed = false;
  late String _currentPageUrl;
  String? _requestedSocialPost;
  SocialWebPlatform? get _socialPlatform => socialWebPlatform(widget.initialUrl);
  DownloadKind? get _automaticKind => widget.automaticSocialKind ??
      (widget.automaticInstagramDownload ? DownloadKind.video : null);
  static const Color _neonOrange = Color(0xFFFF5436);

  @visibleForTesting
  String? get detectedVideoUrl => _detectedVideoUrl;

  @visibleForTesting
  bool get isVideoActive => _isVideoActive;

  @visibleForTesting
  String get pageTitle => _pageTitle;

  @visibleForTesting
  void handleIncomingDetectorMessage(String message) =>
      _handleIncomingDetectorMessage(message);

  void _onVideoDetected(String url) {
    if (!mounted) return;
    final clean = url.trim();
    if (clean.isEmpty) return;

    setState(() {
      _detectedVideoUrl = clean;
      _isVideoActive = true;
    });
  }

  void _handleIncomingDetectorMessage(String rawMsg) {
    if (!mounted) return;
    final message = rawMsg.trim();
    if (message.isEmpty) return;

    try {
      if (message.startsWith('{') && message.endsWith('}')) {
        final data = jsonDecode(message) as Map<String, dynamic>;
        if (data['type'] == 'video_reset') {
          setState(() {
            _detectedVideoUrl = null;
            _isVideoActive = false;
          });
          return;
        }

        final mediaUrl = data['mediaUrl'] as String?;
        final pageUrl = data['pageUrl'] as String?;
        final title = data['title'] as String?;

        final validMedia =
            (mediaUrl != null &&
                mediaUrl.isNotEmpty &&
                mediaUrl.startsWith('http') &&
                !mediaUrl.startsWith('blob:'))
            ? mediaUrl
            : null;

        final validPage =
            (pageUrl != null &&
                pageUrl.isNotEmpty &&
                pageUrl.startsWith('http'))
            ? pageUrl
            : null;

        final target = validMedia ?? validPage;
        if (target != null) {
          final platform = _socialPlatform;
          final currentPost = platform == null
              ? null
              : socialPostIdentity(_currentPageUrl, platform);
          final detectedPost = platform == null || validPage == null
              ? null
              : socialPostIdentity(validPage, platform);
          final matchesRequested = currentPost != null &&
              currentPost == _requestedSocialPost &&
              currentPost == detectedPost;
          final shouldDownload = _automaticKind != null &&
              !_automaticDownloadStarted &&
              data['type'] == 'video_active' &&
              data['mediaType'] == 'video' &&
              validMedia != null &&
              platform != null &&
              isSocialMediaCdn(validMedia, platform) &&
              matchesRequested;
          final unsupportedStream = _automaticKind != null &&
              data['type'] == 'video_active' &&
              data['mediaType'] == 'video' &&
              (validMedia == null ||
                  platform == null ||
                  !isSocialMediaCdn(validMedia, platform)) &&
              matchesRequested;
          setState(() {
            _detectedVideoUrl = target;
            _isVideoActive = true;
            if (title != null && title.trim().isNotEmpty) {
              _pageTitle = title.trim();
            }
            if (_automaticKind == null && validPage != null && validPage.isNotEmpty) {
              _urlBarController.text = validPage;
            }
            if (shouldDownload) _automaticDownloadStarted = true;
            _automaticUnsupportedStream = unsupportedStream;
          });
          if (shouldDownload) {
            final capturedUrl = validMedia;
            final testDownload = widget.onAutomaticMediaDownload;
            if (testDownload != null) {
              unawaited(testDownload(capturedUrl));
            } else {
              unawaited(_startInlineDownload(
                url: capturedUrl,
                kind: _automaticKind!,
                capturedSocialPlatform: platform,
                socialPageUrl: _currentPageUrl,
              ));
            }
          }
          return;
        }
      }
    } catch (_) {
      // Düz URL formatı desteği
    }

    _onVideoDetected(message);
  }

  // Sayfada o an aktif olarak izlenen/oynatılan videoyu anlık tespit eden ve
  // kullanıcı video değiştirdiğinde (Instagram Reels, TikTok, Facebook Watch, YouTube)
  // buton hedefini otomatik güncelleyen akıllı JavaScript avcısı
  static const String _videoDetectionScript = '''
    (function() {
      if (window.__vidsaveObserverInstalled) {
        if (window.__vidsaveCheckActiveVideo) {
          window.__vidsaveCheckActiveVideo();
        }
        return;
      }
      window.__vidsaveObserverInstalled = true;

      var selectedVideo = null;
      var lastReportedMedia = null;
      var lastReportedPage = null;
      var checkScheduled = false;

      function postToFlutter(payload) {
        try {
          var jsonStr = typeof payload === 'string' ? payload : JSON.stringify(payload);
          if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
            return window.flutter_inappwebview.callHandler('VidSaveVideoYakalandi', jsonStr);
          }
          if (window.VidSaveDetector && window.VidSaveDetector.postMessage) {
            window.VidSaveDetector.postMessage(jsonStr);
          }
        } catch(e) {}
        return Promise.resolve();
      }

      function resetReportedVideo() {
        var hadSelection = selectedVideo !== null;
        selectedVideo = null;
        lastReportedMedia = null;
        lastReportedPage = null;
        if (hadSelection) {
          return postToFlutter({ type: 'video_reset' });
        }
        return Promise.resolve();
      }

      function cleanMediaUrl(raw) {
        if (!raw || typeof raw !== 'string') return null;
        var s = raw.trim();
        if ((s.startsWith('http://') || s.startsWith('https://')) && !s.startsWith('blob:')) {
          return s;
        }
        return null;
      }

      function extractMediaSrc(videoEl) {
        if (!videoEl) return null;
        if (videoEl.tagName === 'A' && videoEl.href) {
          return cleanMediaUrl(videoEl.href);
        }
        var direct = cleanMediaUrl(videoEl.currentSrc) ||
                     cleanMediaUrl(videoEl.src) ||
                     cleanMediaUrl(videoEl.getAttribute('src')) ||
                     cleanMediaUrl(videoEl.getAttribute('data-src')) ||
                     cleanMediaUrl(videoEl.getAttribute('data-video-url')) ||
                     cleanMediaUrl(videoEl.getAttribute('data-orig-src'));
        if (direct) return direct;

        var sources = videoEl.querySelectorAll('source');
        for (var i = 0; i < sources.length; i++) {
          var sSrc = sources[i].src || sources[i].getAttribute('src') || sources[i].getAttribute('data-src');
          var cleaned = cleanMediaUrl(sSrc);
          if (cleaned) return cleaned;
        }

        try {
          var parent = videoEl.parentElement;
          if (parent) {
            var pSrc = parent.getAttribute('data-video-url') || parent.getAttribute('data-src');
            var cleanedP = cleanMediaUrl(pSrc);
            if (cleanedP) return cleanedP;
          }
        } catch(e) {}

        return null;
      }

      function findPostUrl(videoEl) {
        if (!videoEl) return window.location.href;
        try {
          var anchor = videoEl.closest('a[href*="/reel/"], a[href*="/p/"], a[href*="/watch"], a[href*="/video/"], a[href*="/status/"], a[href*="/shorts/"]');
          if (anchor && anchor.href) {
            return anchor.href;
          }
        } catch(e) {}
        return window.location.href;
      }

      function reportActiveVideo(videoEl, isPlaying) {
        if (!videoEl) return;
        var mediaUrl = extractMediaSrc(videoEl);
        var pageUrl = findPostUrl(videoEl);
        var title = document.title || '';
        var selectionChanged = selectedVideo !== videoEl;
        var linkChanged = mediaUrl !== lastReportedMedia ||
            pageUrl !== lastReportedPage;
        var hadPreviousSelection = selectedVideo !== null;

        if (!selectionChanged && !linkChanged) {
          return;
        }

        selectedVideo = videoEl;
        lastReportedMedia = mediaUrl;
        lastReportedPage = pageUrl;

        var report = function() {
          if (selectedVideo !== videoEl ||
              lastReportedMedia !== mediaUrl ||
              lastReportedPage !== pageUrl) {
            return;
          }
          postToFlutter({
            type: 'video_active',
            mediaUrl: mediaUrl || '',
            pageUrl: pageUrl,
            title: title,
            mediaType: videoEl.tagName.toLowerCase(),
            isPlaying: !!isPlaying
          });
        };
        if ((selectionChanged || linkChanged) && hadPreviousSelection) {
          postToFlutter({ type: 'video_reset' }).then(report);
          return;
        }
        report();
      }

      function attachVideoListeners(videoEl) {
        if (!videoEl || videoEl.__vidsaveAttached || videoEl.tagName === 'A') return;
        videoEl.__vidsaveAttached = true;

        videoEl.addEventListener('play', scheduleVideoCheck, { passive: true });
        videoEl.addEventListener('playing', scheduleVideoCheck, { passive: true });

        videoEl.addEventListener('timeupdate', function() {
          if (!videoEl.paused && !videoEl.ended) {
            scheduleVideoCheck();
          }
        }, { passive: true });

        videoEl.addEventListener('pause', scheduleVideoCheck, { passive: true });
        videoEl.addEventListener('ended', scheduleVideoCheck, { passive: true });
        videoEl.addEventListener('loadedmetadata', scheduleVideoCheck, { passive: true });
      }

      function getVisibleVideo(videoEl, viewportWidth, viewportHeight) {
        if (videoEl.tagName === 'AUDIO') {
          return { video: videoEl, area: 50000 };
        }
        var rect = videoEl.getBoundingClientRect();
        var visibleWidth = Math.max(
          0,
          Math.min(rect.right, viewportWidth) - Math.max(rect.left, 0)
        );
        var visibleHeight = Math.max(
          0,
          Math.min(rect.bottom, viewportHeight) - Math.max(rect.top, 0)
        );
        var visibleArea = visibleWidth * visibleHeight;
        if (visibleWidth < 80 || visibleHeight < 80 || visibleArea < 10000) {
          return null;
        }

        var style = window.getComputedStyle(videoEl);
        if (style.display === 'none' ||
            style.visibility === 'hidden' ||
            Number(style.opacity) === 0) {
          return null;
        }
        return { video: videoEl, area: visibleArea };
      }

      function checkPlayingOrVisibleVideo() {
        var vids = document.querySelectorAll('video, audio');
        var viewportWidth = window.innerWidth ||
            document.documentElement.clientWidth || 800;
        var viewportHeight = window.innerHeight ||
            document.documentElement.clientHeight || 800;
        var bestPlaying = null;
        var bestVisible = null;

        for (var i = 0; i < vids.length; i++) {
          var video = vids[i];
          attachVideoListeners(video);
          var visible = getVisibleVideo(video, viewportWidth, viewportHeight);
          if (!visible) continue;

          if (!bestVisible || visible.area > bestVisible.area) {
            bestVisible = visible;
          }
          if (!video.paused && !video.ended &&
              (!bestPlaying || visible.area > bestPlaying.area)) {
            bestPlaying = visible;
          }
        }

        var active = bestPlaying || bestVisible;
        if (active) {
          reportActiveVideo(active.video, !active.video.paused && !active.video.ended);
        } else {
          // Sayfada doğrudan video veya ses (.mp4, .mp3 vb.) bağlantısı var mı kontrol et
          try {
            var mediaLink = document.querySelector('a[href*=".mp4"], a[href*=".mp3"], a[href*=".m4a"], a[href*=".webm"], a[href*=".wav"], a[href*=".mov"]');
            if (mediaLink && mediaLink.href) {
              reportActiveVideo(mediaLink, false);
              return;
            }
          } catch(e) {}
          resetReportedVideo();
        }
      }

      function scheduleVideoCheck() {
        if (checkScheduled) return;
        checkScheduled = true;
        window.requestAnimationFrame(function() {
          checkScheduled = false;
          checkPlayingOrVisibleVideo();
        });
      }

      window.__vidsaveCheckActiveVideo = checkPlayingOrVisibleVideo;

      // İlk kontrol
      checkPlayingOrVisibleVideo();

      // Kullanıcı sayfayı kaydırdıkça izlenen videoyu anlık güncelle
      window.addEventListener('scroll', scheduleVideoCheck, { passive: true });
      window.addEventListener('resize', scheduleVideoCheck, { passive: true });

      // SPA (Single Page Application) geçişlerinde URL değiştiğinde hemen yeni videoyu tespit et
      function onRouteChanged() {
        resetReportedVideo();
        setTimeout(function() {
          scheduleVideoCheck();
        }, 350);
      }

      var origPushState = history.pushState;
      if (origPushState) {
        history.pushState = function() {
          var res = origPushState.apply(this, arguments);
          onRouteChanged();
          return res;
        };
      }

      var origReplaceState = history.replaceState;
      if (origReplaceState) {
        history.replaceState = function() {
          var res = origReplaceState.apply(this, arguments);
          onRouteChanged();
          return res;
        };
      }

      window.addEventListener('popstate', onRouteChanged, { passive: true });

      // MutationObserver: Dinamik eklenen (lazy-load) videoları yakala ve dinleyicileri bağla
      try {
        var observer = new MutationObserver(function(mutations) {
          var hasNewNodes = false;
          for (var i = 0; i < mutations.length; i++) {
            if (mutations[i].addedNodes && mutations[i].addedNodes.length > 0) {
              hasNewNodes = true;
              break;
            }
          }
          if (hasNewNodes) {
            scheduleVideoCheck();
          }
        });
        observer.observe(document.body || document.documentElement, {
          childList: true,
          subtree: true
        });
      } catch(e) {}

      // Harici şemaları (fb://, intent:// vb.) DOM tıklamalarında da havada yakala ve sustur
      try {
        document.addEventListener('click', function(e) {
          var target = e.target;
          while (target && target.tagName !== 'A') {
            target = target.parentElement;
          }
          if (target && target.href) {
            var href = target.href.toLowerCase();
            if (!href.startsWith('http://') && !href.startsWith('https://') && !href.startsWith('javascript:')) {
              e.preventDefault();
              e.stopPropagation();
              console.log('[VidSave Koruma] Harici uygulama linki engellendi: ' + target.href);
            }
          }
        }, true);
      } catch(e) {}

      // Periyodik kontrol
      setInterval(scheduleVideoCheck, 1200);
    })();
  ''';

  Timer? _clipboardCheckTimer;

  @override
  void initState() {
    super.initState();
    _urlBarController.text = widget.initialUrl;
    _currentPageUrl = widget.initialUrl;
    final platform = _socialPlatform;
    _requestedSocialPost = platform == null
        ? null
        : socialPostIdentity(widget.initialUrl, platform);
    _startClipboardWatcher();
  }

  void _startClipboardWatcher() {
    if (!widget.watchClipboard || AdmobService.instance.isRunningInTest) return;
    _clipboardCheckTimer = Timer.periodic(
      const Duration(milliseconds: 1200),
      (_) => _checkLocalClipboard(),
    );
  }

  bool _isFormatSheetOpen = false;

  Future<void> triggerDownloadForUrl(String? url) async {
    if (!mounted) return;
    if (url != null && url.trim().isNotEmpty) {
      setState(() {
        _detectedVideoUrl = url.trim();
        _isVideoActive = true;
      });
    }
    if (!_isFormatSheetOpen && !_isInlineDownloading) {
      await _triggerDownload();
    }
  }

  Future<void> _checkLocalClipboard() async {
    if (!mounted || _isInlineDownloading || _isFormatSheetOpen) return;
    try {
      final url = await ClipboardAutoDownloadService.checkClipboardForDownloadUrl();
      if (mounted && url != null && !_isInlineDownloading && !_isFormatSheetOpen) {
        await triggerDownloadForUrl(url);
      }
    } catch (error) {
      debugPrint('Tarayıcı pano kontrolü başarısız: $error');
    }
  }

  @override
  void dispose() {
    _clipboardCheckTimer?.cancel();
    _urlBarController.dispose();
    super.dispose();
  }

  void _loadEnteredUrl() {
    var raw = _urlBarController.text.trim();
    if (raw.isEmpty) return;

    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      if (raw.contains('.') && !raw.contains(' ')) {
        raw = 'https://$raw';
      } else {
        raw = 'https://www.google.com/search?q=${Uri.encodeComponent(raw)}';
      }
    }
    _controller?.loadUrl(urlRequest: inapp.URLRequest(url: inapp.WebUri(raw)));
  }

  void _openInstagramLogin() {
    final initial = Uri.parse(widget.initialUrl);
    final login = Uri.https('www.instagram.com', '/accounts/login/', {
      'next': initial.hasQuery ? '${initial.path}?${initial.query}' : initial.path,
    });
    _controller?.loadUrl(
      urlRequest: inapp.URLRequest(url: inapp.WebUri(login.toString())),
    );
  }

  Future<void> _triggerDownload() async {
    final targetUrl = _detectedVideoUrl ?? _urlBarController.text.trim();
    if (targetUrl.isEmpty) return;
    if (checkAndShowYouTubeRestriction(context, _urlBarController.text) ||
        checkAndShowYouTubeRestriction(context, targetUrl)) {
      return;
    }

    final platform = _socialPlatform;
    if (_automaticKind != null &&
        platform != null &&
        _detectedVideoUrl == targetUrl &&
        isSocialMediaCdn(targetUrl, platform) &&
        socialPostIdentity(_currentPageUrl, platform) == _requestedSocialPost) {
      await _startInlineDownload(
        url: targetUrl,
        kind: _automaticKind!,
        capturedSocialPlatform: platform,
        socialPageUrl: _currentPageUrl,
      );
      return;
    }
    if (_automaticKind != null) {
      DownloadExceptionHandler.showErrorSnackBar(
        context,
        const MediaDownloadException('Bu video için doğrudan MP4 akışı bulunamadı.'),
      );
      return;
    }

    _isFormatSheetOpen = true;
    try {
      await DownloadFormatBottomSheet.show(
        context: context,
        url: targetUrl,
        initialTitle: _pageTitle.isNotEmpty ? _pageTitle : null,
        onFormatSelected: (kind, selectedUrl) {
          final pageUrl = _urlBarController.text.trim();
          final capturedInstagram = kind == DownloadKind.video &&
              selectedUrl == _detectedVideoUrl &&
              _isInstagramMediaUrl(selectedUrl) &&
              _sameInstagramPost(pageUrl, pageUrl);
          _startInlineDownload(
            url: selectedUrl,
            kind: kind,
            capturedSocialPlatform:
                capturedInstagram ? SocialWebPlatform.instagram : null,
            socialPageUrl: capturedInstagram ? pageUrl : null,
          );
        },
      );
    } finally {
      _isFormatSheetOpen = false;
      await ClipboardAutoDownloadService.markUrlAsHandled(targetUrl);
    }
  }

  Future<void> _startInlineDownload({
    required String url,
    required DownloadKind kind,
    SocialWebPlatform? capturedSocialPlatform,
    String? socialPageUrl,
  }) async {
    if (!mounted) return;

    // Her İndirme Sonrası Link Hafızasını Sıfırla (Cache Cleansing)
    // Bir indirme butonu tetiklendiği an, ilgili link değişkenini (_detectedVideoUrl)
    // derhal null veya boş metin haline getir.
    setState(() {
      _detectedVideoUrl = null;
      _isVideoActive = false;
      _isInlineDownloading = true;
      _automaticDownloadFailed = false;
      _inlineDownloadProgress = null;
      _inlineDownloadSpeed = 'Başlatılıyor…';
    });

    final isAudio = kind == DownloadKind.audio;
    final isPhoto = kind == DownloadKind.photo;

    // Profesyonel Mikro Bildirim (Micro Toast): 2 saniyelik minimal turuncu toast
    showMicroToast(
      context,
      message: isAudio
          ? 'MP3 indirmesi başlatılıyor…'
          : (isPhoto ? 'Fotoğraf indirmesi başlatılıyor…' : 'Video indirmesi başlatılıyor…'),
      isLoading: true,
    );

    try {
      final file = await UnifiedDownloadEngine.instance.download(
        rawUrl: url,
        type: isAudio ? 'mp3' : (isPhoto ? 'photo' : 'video'),
        applyWatermark: capturedSocialPlatform != null
            ? widget.automaticApplyWatermark
            : true,
        fallbackResolver: capturedSocialPlatform != null
            ? _CapturedSocialMediaResolver(
                socialPageUrl!, capturedSocialPlatform, _controller)
            : null,
        onProgress: (received, total, progress, speed, status) {
          if (!mounted) return;
          final pct = progress == null ? null : (progress * 100).clamp(0.0, 100.0);
          setState(() {
            _inlineDownloadProgress = pct;
            _inlineDownloadSpeed = speed;
          });
        },
      );

      if (!mounted) return;
      setState(() {
        _detectedVideoUrl = null;
        _isVideoActive = false;
        _isInlineDownloading = false;
        _inlineDownloadProgress = null;
        _inlineDownloadSpeed = '';
      });

      final fileName = file.path.split(Platform.pathSeparator).last;
      showMicroToast(
        context,
        message: 'Başarıyla indirildi: $fileName',
        isSuccess: true,
        action: SnackBarAction(
          label: 'GÖRÜNTÜLE',
          textColor: Colors.white,
          onPressed: () {
            Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => DownloadsScreen(
                  initialFilter: isAudio ? 'audio' : 'video',
                ),
              ),
            );
          },
        ),
      );
    } catch (error) {
      // Birincil link doğrudan CDN veya geçici token URL'si olup başarısız olduysa,
      // adres çubuğundaki asıl sayfa/post URL'si üzerinden otomatik tekrar dene (Akıllı Emniyet Supabı)
      final pageUrl = _urlBarController.text.trim();
      final alternateUrl = (capturedSocialPlatform == null && url != pageUrl &&
              pageUrl.isNotEmpty &&
              pageUrl.startsWith('http') &&
              !isYouTubeUrl(pageUrl))
          ? pageUrl
          : null;

      if (alternateUrl != null && mounted) {
        try {
          final file = await UnifiedDownloadEngine.instance.download(
            rawUrl: alternateUrl,
            type: isAudio ? 'mp3' : 'video',
            onProgress: (received, total, progress, speed, status) {
              if (!mounted) return;
              final pct = progress == null ? null : (progress * 100).clamp(0.0, 100.0);
              setState(() {
                _inlineDownloadProgress = pct;
                _inlineDownloadSpeed = speed;
              });
            },
          );

          if (!mounted) return;
          setState(() {
            _detectedVideoUrl = capturedSocialPlatform != null ? url : null;
            _isVideoActive = capturedSocialPlatform != null;
            _automaticDownloadFailed = capturedSocialPlatform != null &&
                _automaticKind != null;
            _isInlineDownloading = false;
            _inlineDownloadProgress = null;
            _inlineDownloadSpeed = '';
          });

          final fileName = file.path.split(Platform.pathSeparator).last;
          showMicroToast(
            context,
            message: 'Başarıyla indirildi: $fileName',
            isSuccess: true,
            action: SnackBarAction(
              label: 'GÖRÜNTÜLE',
              textColor: Colors.white,
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => DownloadsScreen(
                      initialFilter: isAudio ? 'audio' : 'video',
                    ),
                  ),
                );
              },
            ),
          );
          return;
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() {
        _detectedVideoUrl = null;
        _isVideoActive = false;
        _isInlineDownloading = false;
        _inlineDownloadProgress = null;
        _inlineDownloadSpeed = '';
      });
      DownloadExceptionHandler.showErrorSnackBar(context, error);
    }
  }

  /// Geri tuşu aksiyonunu yönetir.
  /// Tarayıcı geçmişinde geri gidilebiliyorsa bir önceki sayfaya döner ve `true` döner.
  /// Sayfa geçmişi bittiğinde modal/sekme kapanır ve `true` döner.
  Future<bool> handleBackAction() async {
    final controller = _controller;
    final canGoBack = controller != null && await controller.canGoBack();
    if (canGoBack) {
      await controller.goBack();
      return true;
    }
    if (!mounted) return false;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
      return true;
    } else if (widget.onCloseTab != null) {
      widget.onCloseTab!();
      return true;
    }
    return false;
  }

  Widget _buildWebView() {
    final testBuilder = widget.webViewBuilder;
    if (testBuilder != null) return testBuilder(context);

    if (inapp.InAppWebViewPlatform.instance == null) {
      return const Center(
        child: Text(
          'Dahili tarayıcı bu platformda kullanılamıyor.',
          style: TextStyle(color: Colors.white70),
        ),
      );
    }

    final supportsContentBlockers =
        !kIsWeb &&
        {
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.macOS,
        }.contains(defaultTargetPlatform);

    return inapp.InAppWebView(
      initialUrlRequest: inapp.URLRequest(url: inapp.WebUri(widget.initialUrl)),
      initialSettings: inapp.InAppWebViewSettings(
        userAgent: kUniversalMobileUserAgent,
        javaScriptEnabled: true,
        javaScriptCanOpenWindowsAutomatically: false,
        supportMultipleWindows: true,
        useShouldOverrideUrlLoading: true,
        allowsInlineMediaPlayback: true,
        mediaPlaybackRequiresUserGesture: false,
        contentBlockers: supportsContentBlockers
            ? initialContentBlockers
            : const [],
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
        if (widget.enableMediaDetection) {
          for (final handlerName in [
            'VidSaveDetector',
            'VidSaveVideoYakalandi',
          ]) {
            controller.addJavaScriptHandler(
              handlerName: handlerName,
              callback: (args) {
                if (args.isNotEmpty && args.first is String) {
                  _handleIncomingDetectorMessage(args.first as String);
                }
                return null;
              },
            );
          }
        }
      },
      onDownloadStartRequest: _handleDownloadStartRequest,
      shouldOverrideUrlLoading: (controller, navigationAction) async {
        final url = navigationAction.request.url?.toString() ?? '';
        if (shouldOverrideUrlLoading(url) == NavigationActionPolicy.CANCEL) {
          return inapp.NavigationActionPolicy.CANCEL;
        }
        return inapp.NavigationActionPolicy.ALLOW;
      },
      onCreateWindow: (controller, createWindowAction) async {
        debugPrint('[VidSave Koruma] Açılır pencere engellendi.');
        return false;
      },
      onLoadStart: (controller, url) {
        if (!mounted) return;
        final pageUrl = url?.toString() ?? '';
        _currentPageUrl = pageUrl;
        setState(() {
          _isLoading = true;
          _urlBarController.text = pageUrl;
          _detectedVideoUrl = null;
          _isVideoActive = false;
        });
      },
      onLoadStop: (controller, url) async {
        final pageUrl = url?.toString() ?? '';
        _currentPageUrl = pageUrl;
        final platform = _socialPlatform;
        if (platform != null) {
          _requestedSocialPost ??= socialPostIdentity(pageUrl, platform);
        }
        if (mounted) {
          setState(() => _isLoading = false);
        }
        final title = await controller.getTitle();
        if (mounted && title != null) {
          setState(() => _pageTitle = title);
        }
        if (widget.enableMediaDetection) {
          await controller.evaluateJavascript(source: _videoDetectionScript);
        }
      },
      onUpdateVisitedHistory: (controller, url, isReload) {
        final pageUrl = url?.toString() ?? '';
        _currentPageUrl = pageUrl;
        final platform = _socialPlatform;
        if (platform != null) {
          _requestedSocialPost ??= socialPostIdentity(pageUrl, platform);
        }
        if (mounted) setState(() => _urlBarController.text = pageUrl);
      },
      onReceivedError: (controller, request, error) {
        debugPrint(
          '[VidSave Tarayıcı] WebResourceError (${error.type}): ${error.description}',
        );
      },
    );
  }

  Future<void> _handleDownloadStartRequest(
    inapp.InAppWebViewController controller,
    inapp.DownloadStartRequest request,
  ) async {
    final uri = Uri.tryParse(request.url.toString());
    if (uri == null ||
        (!uri.isScheme('http') && !uri.isScheme('https')) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return;
    }

    final mimeType = request.mimeType?.trim().toLowerCase();
    final isMediaMime =
        mimeType?.startsWith('video/') == true ||
        mimeType?.startsWith('audio/') == true;
    if (!isDirectMediaUrl(uri) && !isMediaMime) return;

    final suggestedName = request.suggestedFilename?.trim();
    final pathName = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
    var fileName = (suggestedName?.isNotEmpty == true)
        ? suggestedName!
        : pathName;
    if (fileName.isEmpty || fileName == '.' || fileName == '..') {
      fileName = mimeType?.startsWith('audio/') == true
          ? 'vidsave_audio.mp3'
          : 'vidsave_video.mp4';
    }
    fileName = fileName.replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]+'), '_').trim();
    final mimeExtension = switch (mimeType) {
      'video/mp4' => 'mp4',
      'video/webm' => 'webm',
      'video/quicktime' => 'mov',
      'audio/mpeg' => 'mp3',
      'audio/mp4' => 'm4a',
      'audio/wav' => 'wav',
      'audio/aac' => 'aac',
      'audio/ogg' => 'ogg',
      'audio/flac' => 'flac',
      _ => null,
    };
    if (mimeExtension != null &&
        !fileName.toLowerCase().endsWith('.$mimeExtension')) {
      fileName = '$fileName.$mimeExtension';
    }

    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        await _downloadsChannel.invokeMethod<int>('enqueueBrowserDownload', {
          'url': uri.toString(),
          'fileName': fileName,
          'mimeType': mimeType,
          'userAgent': request.userAgent,
        });
      } else {
        final downloadedFile = await MediaDownloader().download(
          ResolvedMedia(
            url: uri,
            fileName: fileName,
            mimeType: mimeType,
            downloadHeaders: {
              if (request.userAgent?.isNotEmpty == true)
                'User-Agent': request.userAgent!,
            },
          ),
        );
        if (!mounted) return;
        showMicroToast(
          context,
          message:
              'Başarıyla indirildi: ${downloadedFile.path.split(Platform.pathSeparator).last}',
          isSuccess: true,
        );
        return;
      }

      if (mounted) {
        showMicroToast(
          context,
          message: 'İndirme cihazın İndirilenler kuyruğuna eklendi.',
          isSuccess: true,
        );
      }
    } on PlatformException catch (error) {
      if (mounted) DownloadExceptionHandler.showErrorSnackBar(context, error);
    } catch (error) {
      if (mounted) DownloadExceptionHandler.showErrorSnackBar(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        await handleBackAction();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF14191F),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1E2630),
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
            onPressed: handleBackAction,
          ),
          title: Container(
            height: 40,
            decoration: BoxDecoration(
              color: Colors.black26,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: TextField(
              controller: _urlBarController,
              style: const TextStyle(color: Colors.white, fontSize: 13),
              decoration: const InputDecoration(
                hintText: 'Arayın veya link girin...',
                hintStyle: TextStyle(color: Colors.white38, fontSize: 13),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: Colors.white38,
                  size: 18,
                ),
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 10),
              ),
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _loadEnteredUrl(),
            ),
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => _controller?.reload(),
            ),
          ],
        ),
        body: Stack(
          children: [
            _buildWebView(),
            if (_automaticKind != null && !_automaticDownloadStarted)
              Positioned(
                left: 8,
                right: 8,
                top: 8,
                child: Material(
                  color: const Color(0xFF1E2630),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _automaticUnsupportedStream
                              ? 'Video doğrudan bir bağlantı sunmuyor; '
                                    'otomatik indirme bu akışta desteklenmeyebilir.'
                              : 'Gerekirse hesabınıza giriş yapın ve bu videoyu açın. '
                                    'Video bağlantısı yakalandığında indirme başlayacak.',
                          style: const TextStyle(color: Colors.white),
                        ),
                        if (_socialPlatform == SocialWebPlatform.instagram)
                          Wrap(
                            spacing: 8,
                            children: [
                              TextButton(
                                onPressed: _openInstagramLogin,
                                child: const Text('Instagram’a giriş yap'),
                              ),
                              TextButton(
                                onPressed: () => _controller?.loadUrl(
                                  urlRequest: inapp.URLRequest(
                                    url: inapp.WebUri(widget.initialUrl),
                                  ),
                                ),
                                child: const Text('Videoya dön'),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            if (_isLoading && _controller != null)
              const LinearProgressIndicator(
                minHeight: 3,
                backgroundColor: Colors.transparent,
                valueColor: AlwaysStoppedAnimation<Color>(_neonOrange),
              ),
          ],
        ),
        floatingActionButton: _isInlineDownloading
            ? Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E2630),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'İndiriliyor${_inlineDownloadProgress == null ? '' : ': %${_inlineDownloadProgress!.toInt()}'}${_inlineDownloadSpeed.isNotEmpty ? ' • $_inlineDownloadSpeed' : ''}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              )
            : _automaticDownloadFailed
            ? FloatingActionButton.extended(
                onPressed: _triggerDownload,
                icon: const Icon(Icons.refresh),
                label: const Text('Tekrar dene'),
              )
            : null,
      ),
    );
  }
}
