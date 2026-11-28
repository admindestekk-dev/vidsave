import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt_exp;

import 'app_dio.dart';
import 'download_exception_handler.dart';
import 'media_downloader.dart';
import 'remote_config_service.dart';

/// Tarayıcı çerezlerini ve kimliğini simüle eden güncel User-Agent dizeleri.
const String kUniversalDesktopUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

const String kUniversalMobileUserAgent =
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

/// Bot kalkanlarını (Cloudflare, Akamai, Datadome, PerimeterX vb.) aşmak için
/// standart tarayıcı gezinme başlıkları.
const Map<String, String> kUniversalDefaultHeaders = {
  'User-Agent': kUniversalDesktopUserAgent,
  'Sec-Fetch-Mode': 'navigate',
  'Sec-Fetch-Site': 'cross-site',
  'Sec-Fetch-Dest': 'document',
  'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
  'Accept-Language': 'tr-TR,tr;q=0.9,en-US;q=0.8,en;q=0.7',
  'Upgrade-Insecure-Requests': '1',
};

/// ---------------------------------------------------------------------------
/// 3. EVRENSEL URL TEMİZLİK KALKANI
/// ---------------------------------------------------------------------------
/// Tüm platformlardan gelen çıktıların başında/sonunda yer alan Unicode
/// karakterlerini (\u002F), kaçış çizgilerini (\/) ve ham çift tırnak
/// işaretlerini (") otomatik temizleyen, eksik protokollerin başına https:
/// ekleyen evrensel koruma fonksiyonu.
String evrenselTemizUrlShield(String hamUrl) {
  if (hamUrl.trim().isEmpty) return '';

  final raw = hamUrl.trim()
      .replaceAll('&amp;', '&')
      .replaceAll(r'\u0026', '&')
      .replaceAll(r'\u002F', '/')
      .replaceAll(r'\u002f', '/')
      .replaceAll(r'\/', '/');
  final urlMatch =
      RegExp(r'https?://[^\s<>"{}|\\^\[\]`]+').firstMatch(raw);
  var link = (urlMatch != null ? urlMatch.group(0)! : raw)
      .replaceAll('"', '')
      .replaceAll("'", '')
      .trim();

  link = link.replaceAll(r'\', '/');

  // 4. Hatalı kırpılma sonucu metin olarak kalmış "u002F" veya "u002f" kalıntılarını temizle
  link = link.replaceAll(RegExp(r'u002f', caseSensitive: false), '/');

  // 5. Link başındaki ardışık eğik çizgileri temizle
  while (link.startsWith('/')) {
    link = link.substring(1);
  }

  // Eğer metin bir arama sorgusuysa (boşluk içeriyor ve URL özellikleri taşımıyorsa) protokol ekleme
  final hasUrlTraits =
      link.contains('/') || link.contains('.') || link.startsWith('http');
  if (!hasUrlTraits) {
    return link;
  }

  // 6. Protokol bozukluklarını düzelt veya eksik protokolün başına https: ekle
  if (link.startsWith('http://')) {
    // geçerli http protokolü, koru
  } else if (link.startsWith('https://')) {
    // geçerli https protokolü, koru
  } else if (RegExp(r'^https:/+', caseSensitive: false).hasMatch(link)) {
    link = link.replaceFirst(
      RegExp(r'^https:/+', caseSensitive: false),
      'https://',
    );
  } else if (RegExp(r'^http:/+', caseSensitive: false).hasMatch(link)) {
    link = link.replaceFirst(
      RegExp(r'^http:/+', caseSensitive: false),
      'http://',
    );
  } else {
    link = 'https://$link';
  }

  // 7. Protokolden hemen sonraki (host öncesi) fazla eğik çizgileri temizle
  final protoMatch = RegExp(
    r'^(https?://)(.*)$',
    caseSensitive: false,
  ).firstMatch(link);
  if (protoMatch != null) {
    final scheme = protoMatch.group(1)!;
    var rest = protoMatch.group(2)!;
    while (rest.startsWith('/')) {
      rest = rest.substring(1);
    }
    link = '$scheme$rest';
  }

  return link.trim();
}

/// Evrensel URL Temizlik Kalkanı standart çağrısı
String evrenselTemizUrl(String hamUrl) => evrenselTemizUrlShield(hamUrl);

/// ---------------------------------------------------------------------------
/// InAppWebView / Cihaz Hafızası Oturum Çerez Yöneticisi (CookieManager Bridge)
/// ---------------------------------------------------------------------------
class UniversalCookieManager {
  UniversalCookieManager({InMemoryCookieJar? memoryJar})
    : memoryJar = memoryJar ?? AppDio.cookieJar;

  final InMemoryCookieJar memoryJar;
  WebViewCookieManager? _webViewCookieManager;

  WebViewCookieManager get _cookieManager {
    _webViewCookieManager ??= WebViewCookieManager();
    return _webViewCookieManager!;
  }

  /// Belirtilen hedef URI için WebViewCookieManager (cihaz hafızası) ve
  /// InMemoryCookieJar havuzundaki çerezleri birleştirerek 'Cookie: ...' dizesi üretir.
  Future<String?> getCookieHeader(Uri uri) async {
    // 1. Desteklenen platformlarda InAppWebView / WebViewCookieManager üzerinden oku
    if (!kIsWeb &&
        !Platform.environment.containsKey('FLUTTER_TEST') &&
        (Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) {
      try {
        final cookies = await _cookieManager.getCookies(domain: uri);
        for (final c in cookies) {
          memoryJar.saveCookie(uri.host, c.name, c.value);
        }
      } catch (_) {
        // Platform bağımlılığı henüz hazır değilse sessizce geç
      }
    }

    // 2. InMemoryCookieJar havuzundan geçerli çerezleri al
    return memoryJar.getCookieHeader(uri);
  }

  /// Elle çerez ekleme veya oturum güncelleme
  void saveCookie(String domain, String name, String value) {
    memoryJar.saveCookie(domain, name, value);
  }

  /// Çoklu çerez kaydı
  void setCookies(String domain, Map<String, String> cookies) {
    memoryJar.setCookies(domain, cookies);
  }
}

/// ---------------------------------------------------------------------------
/// 1. GLOBAL KAZICI MOTOR YAPILANDIRMASI (UniversalScraper)
/// ---------------------------------------------------------------------------
class UniversalScraper {
  UniversalScraper({
    Dio? dioClient,
    yt_exp.YoutubeExplode? youtubeExplode,
    UniversalCookieManager? cookieManager,
  }) : _cookieManager = cookieManager ?? UniversalCookieManager(),
       _yt = youtubeExplode ?? yt_exp.YoutubeExplode() {
    _dio = dioClient ?? _createConfiguredDio();
  }

  static UniversalScraper? _instance;

  /// Global tekil motor örneği
  static UniversalScraper get instance {
    _instance ??= UniversalScraper();
    return _instance!;
  }

  late final Dio _dio;
  final yt_exp.YoutubeExplode _yt;
  final UniversalCookieManager _cookieManager;

  Dio get dio => _dio;
  yt_exp.YoutubeExplode get yt => _yt;
  UniversalCookieManager get cookieManager => _cookieManager;

  /// Kullanıcının istediği kesin ayarlarla donatılmış Dio motoru:
  /// • followRedirects: true
  /// • maxRedirects: 8
  /// • validateStatus: (status) => status! < 500
  /// • Headers: güncel User-Agent, Sec-Fetch-Mode: navigate, Origin, Referer
  Dio _createConfiguredDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(minutes: 30),
        followRedirects: true,
        maxRedirects: 8,
        validateStatus: (status) => status != null && status < 500,
        headers: Map<String, dynamic>.from(kUniversalDefaultHeaders),
      ),
    );

    // Evrensel Çerez ve Dinamik Platform Başlık Kalkanı (Interceptor)
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final uri = options.uri;
          final host = uri.host.toLowerCase();

          // A) Dinamik Platform Köken ve Referans Parametreleri
          final dynamicUserAgent = RemoteConfigService.instance.userAgent;
          if (dynamicUserAgent.isNotEmpty) {
            options.headers['User-Agent'] = dynamicUserAgent;
          }

          if (host.contains('youtube.com') ||
              host.contains('googlevideo.com') ||
              host.contains('youtu.be')) {
            options.headers['Referer'] = 'https://youtube.com';
            options.headers['Origin'] = 'https://youtube.com';
          } else if (host.contains('tiktok.com') ||
              host.contains('tiktokcdn.com') ||
              host.contains('byteoversea.com') ||
              host.contains('ibytedtos.com')) {
            options.headers['Referer'] = 'https://www.tiktok.com/';
            options.headers['Origin'] = 'https://www.tiktok.com';
          } else if (host.contains('instagram.com') ||
              host.contains('cdninstagram.com') ||
              host.contains('fbcdn.net')) {
            options.headers['Referer'] = 'https://www.instagram.com/';
            options.headers['Origin'] = 'https://www.instagram.com';
          } else if (host.contains('facebook.com') ||
              host.contains('fb.watch') ||
              host.contains('fb.com')) {
            options.headers['Referer'] = 'https://www.facebook.com/';
            options.headers['Origin'] = 'https://www.facebook.com';
          } else if (host.contains('pinterest.com') ||
              host.contains('pinimg.com') ||
              host.contains('pin.it')) {
            options.headers['Referer'] = 'https://www.pinterest.com/';
            options.headers['Origin'] = 'https://www.pinterest.com';
          } else if (host.contains('twitter.com') ||
              host.contains('x.com') ||
              host.contains('twimg.com')) {
            options.headers['Referer'] = 'https://twitter.com/';
            options.headers['Origin'] = 'https://twitter.com';
          } else if (host.contains('vimeo.com') ||
              host.contains('vimeocdn.com')) {
            options.headers['Referer'] = 'https://vimeo.com/';
            options.headers['Origin'] = 'https://vimeo.com';
          } else if (host.contains('dailymotion.com') ||
              host.contains('dmcdn.net')) {
            options.headers['Referer'] = 'https://www.dailymotion.com/';
            options.headers['Origin'] = 'https://www.dailymotion.com';
          } else if (!options.headers.containsKey('Referer')) {
            options.headers['Referer'] = '${uri.scheme}://${uri.host}';
            options.headers['Origin'] = '${uri.scheme}://${uri.host}';
          }

          // Dailymotion / Akamai CDN (.dmcdn.net) gibi korumalı CDN sunucularına tarayıcı gezinme başlıkları (Sec-Fetch-*, Upgrade-Insecure-Requests) ve çerez gönderildiğinde 403 Forbidden döner
          final isDm = host.contains('dmcdn.net') || host.contains('dailymotion.com');
          if (isDm) {
            options.headers.remove('Sec-Fetch-Mode');
            options.headers.remove('Sec-Fetch-Site');
            options.headers.remove('Sec-Fetch-Dest');
            options.headers.remove('Upgrade-Insecure-Requests');
            options.headers['User-Agent'] = 'okhttp/4.9.2';
          }

          // B) Cihaz Hafızasından Oturum Çerezlerinin (Cookie) Enjeksiyonu
          // Eğer istek 'no_cookie' bayrağı taşıyorsa veya Dailymotion CDN'e gidiyorsa çerez gönderme
          final skipCookie = isDm || options.extra['no_cookie'] == true;
          if (!skipCookie) {
            final cookieHeader = await _cookieManager.getCookieHeader(uri);
            if (cookieHeader != null && cookieHeader.isNotEmpty) {
              options.headers['Cookie'] = cookieHeader;
            }
          }

          handler.next(options);
        },
        onResponse: (response, handler) {
          final setCookies = response.headers['set-cookie'];
          if (setCookies != null && setCookies.isNotEmpty) {
            _cookieManager.memoryJar.saveFromResponse(
              response.requestOptions.uri,
              setCookies,
            );
          }
          handler.next(response);
        },
        onError: (err, handler) {
          if (err.response != null) {
            final setCookies = err.response!.headers['set-cookie'];
            if (setCookies != null && setCookies.isNotEmpty) {
              _cookieManager.memoryJar.saveFromResponse(
                err.response!.requestOptions.uri,
                setCookies,
              );
            }
          }
          handler.next(err);
        },
      ),
    );

    return dio;
  }

  void dispose() {
    _yt.close();
  }

  // ---------------------------------------------------------------------------
  // 2. TÜM PLATFORMLAR İÇİN LOKAL ÇÖZÜMLEYİCİLER (EXTRACTORS)
  // ---------------------------------------------------------------------------

  /// A) YOUTUBE & MP3: youtube_explode_dart streamsClient formatında getManifest
  /// çözüp, en yüksek kalitede video/ses veya saf MP3 akışı sağlar.
  Future<ResolvedMedia> extractYouTube(
    Uri source,
    DownloadKind kind, {
    int? height,
    double? startTime,
    double? endTime,
    String? audioEffect,
  }) async {
    final videoId = _extractYouTubeVideoId(source);
    if (videoId == null) {
      throw const MediaResolverException('Geçersiz YouTube bağlantısı.');
    }

    try {
      final video = await _yt.videos.get(videoId);
      // Güncel streamsClient mimarisi ile manifestoyu çöz
      final manifest = await _yt.videos.streamsClient.getManifest(videoId);
      final sanitizedTitle = _sanitizeFileName(video.title);

      if (kind == DownloadKind.audio) {
        // En yüksek kalitedeki ses kanalı (manifest.audioOnly)
        final audioStreams = manifest.audioOnly;
        if (audioStreams.isEmpty) {
          final muxed = manifest.muxed.withHighestBitrate();
          return ResolvedMedia(
            url: muxed.url,
            fileName: '$sanitizedTitle.mp3',
            fileSizeInBytes: muxed.size.totalBytes,
            byteStreamProvider: () => _yt.videos.streamsClient.get(muxed),
            startTime: startTime,
            endTime: endTime,
            audioEffect: audioEffect,
          );
        }

        final bestAudio = audioStreams.withHighestBitrate();
        return ResolvedMedia(
          url: bestAudio.url,
          fileName: '$sanitizedTitle.mp3',
          fileSizeInBytes: bestAudio.size.totalBytes,
          byteStreamProvider: () => _yt.videos.streamsClient.get(bestAudio),
          startTime: startTime,
          endTime: endTime,
          audioEffect: audioEffect,
        );
      }

      // Video İndirme: İstenilen çözünürlük veya en yüksek çözünürlük
      if (height != null && height > 0) {
        final matching = manifest.videoOnly.where(
          (s) => s.videoResolution.height == height,
        );
        if (matching.isNotEmpty) {
          final videoStream = matching.first;
          final audioStream = manifest.audioOnly.isNotEmpty
              ? manifest.audioOnly.withHighestBitrate()
              : null;

          return ResolvedMedia(
            url: videoStream.url,
            fileName: '$sanitizedTitle.mp4',
            fileSizeInBytes: videoStream.size.totalBytes,
            byteStreamProvider: () => _yt.videos.streamsClient.get(videoStream),
            audioUrl: audioStream?.url,
            audioFileSizeInBytes: audioStream?.size.totalBytes,
            audioByteStreamProvider: audioStream != null
                ? () => _yt.videos.streamsClient.get(audioStream)
                : null,
          );
        }
      }

      // Muxed veya en yüksek video+ses kanalları
      if (manifest.muxed.isNotEmpty) {
        final bestMuxed = manifest.muxed.withHighestBitrate();
        if (bestMuxed.videoResolution.height >= 720 ||
            manifest.videoOnly.isEmpty) {
          return ResolvedMedia(
            url: bestMuxed.url,
            fileName: '$sanitizedTitle.mp4',
            fileSizeInBytes: bestMuxed.size.totalBytes,
            byteStreamProvider: () => _yt.videos.streamsClient.get(bestMuxed),
          );
        }
      }

      final bestVideo = manifest.videoOnly.isNotEmpty
          ? manifest.videoOnly.first
          : (manifest.video.isNotEmpty ? manifest.video.first : null);

      if (bestVideo == null) {
        throw const MediaResolverException(
          'İndirilebilir video akışı bulunamadı.',
        );
      }

      final bestAudio = manifest.audioOnly.isNotEmpty
          ? manifest.audioOnly.withHighestBitrate()
          : null;

      return ResolvedMedia(
        url: bestVideo.url,
        fileName: '$sanitizedTitle.mp4',
        fileSizeInBytes: bestVideo.size.totalBytes,
        byteStreamProvider: () => _yt.videos.streamsClient.get(bestVideo),
        audioUrl: bestAudio?.url,
        audioFileSizeInBytes: bestAudio?.size.totalBytes,
        audioByteStreamProvider: bestAudio != null
            ? () => _yt.videos.streamsClient.get(bestAudio)
            : null,
      );
    } catch (e) {
      if (e is MediaResolverException) rethrow;
      throw MediaResolverException('YouTube videosu çözülemedi: $e');
    }
  }

  /// B) TIKTOK: TikWM ve TikMate yüksek hızlı API köprüleri ve sayfa kaynağı
  /// üzerinden filigransız (no-watermark) doğrudan MP4 video adresini ayıklar.
  Future<ResolvedMedia> extractTikTok(Uri source) async {
    final cleanSource = evrenselTemizUrlShield(source.toString());

    // 1. TikWM Açık İstemci Taraflı Motor (No-Watermark MP4)
    try {
      final tikwmRes = await _dio.post<dynamic>(
        'https://www.tikwm.com/api/',
        data: {'url': cleanSource, 'count': 12, 'cursor': 0, 'web': 1},
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: {'User-Agent': kUniversalMobileUserAgent},
          validateStatus: (status) => status != null && status < 400,
        ),
      );

      final dynamic resBody = tikwmRes.data;
      Map<String, dynamic>? jsonMap;
      if (resBody is Map<String, dynamic>) {
        jsonMap = resBody;
      } else if (resBody is String && resBody.trim().startsWith('{')) {
        try {
          jsonMap = jsonDecode(resBody) as Map<String, dynamic>?;
        } catch (_) {}
      }

      final tikData = jsonMap?['data'];
      if (tikData != null && tikData is Map) {
        final playUrl = tikData['play'] ?? tikData['wmplay'];
        final musicUrl = tikData['music'];
        final title = tikData['title'] as String? ?? 'tiktok_video';
        if (playUrl != null) {
          final uriStr = playUrl.toString().startsWith('http')
              ? playUrl.toString()
              : 'https://www.tikwm.com$playUrl';
          final cleanUrl = evrenselTemizUrlShield(uriStr);

          String? cleanAudio;
          if (musicUrl != null && musicUrl.toString().isNotEmpty) {
            final rawMusic = musicUrl.toString().startsWith('http')
                ? musicUrl.toString()
                : 'https://www.tikwm.com$musicUrl';
            cleanAudio = evrenselTemizUrlShield(rawMusic);
          }

          return ResolvedMedia(
            url: Uri.parse(cleanUrl),
            fileName: '${_sanitizeFileName(title)}.mp4',
            audioUrl: cleanAudio != null ? Uri.tryParse(cleanAudio) : null,
            downloadHeaders: {
              'Referer': 'https://www.tiktok.com/',
              'User-Agent': kUniversalMobileUserAgent,
            },
          );
        }
      }
    } catch (e) {
      debugPrint('UniversalScraper: TikWM API denemesi başarısız: $e');
    }

    // 2. TikMate Açık İstemci Taraflı Yedek Motor (HD No-Watermark MP4)
    try {
      final tikmateRes = await _dio.post<dynamic>(
        'https://api.tikmate.app/api/lookup',
        data: {'url': cleanSource},
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: {'User-Agent': kUniversalDesktopUserAgent},
          validateStatus: (status) => status != null && status < 400,
        ),
      );

      final dynamic resBody = tikmateRes.data;
      Map<String, dynamic>? jsonMap;
      if (resBody is Map<String, dynamic>) {
        jsonMap = resBody;
      } else if (resBody is String && resBody.trim().startsWith('{')) {
        try {
          jsonMap = jsonDecode(resBody) as Map<String, dynamic>?;
        } catch (_) {}
      }

      final token = jsonMap?['token'];
      final id = jsonMap?['id'];
      if (token != null && id != null) {
        final title = jsonMap?['author_name'] as String? ??
            jsonMap?['id'] as String? ??
            'tiktok_video';
        final directUrl =
            'https://tikmate.app/download/$token/$id.mp4?hd=1';
        return ResolvedMedia(
          url: Uri.parse(directUrl),
          fileName: '${_sanitizeFileName(title.toString())}.mp4',
          downloadHeaders: {
            'Referer': 'https://www.tiktok.com/',
            'User-Agent': kUniversalDesktopUserAgent,
          },
        );
      }
    } catch (e) {
      debugPrint('UniversalScraper: TikMate API denemesi başarısız: $e');
    }

    // 3. Doğrudan HTML Kaynağı ve Regex Kalıpları
    try {
      final res = await _dio.get<String>(
        cleanSource,
        options: Options(
          headers: {
            'User-Agent': RemoteConfigService.instance.userAgent.isNotEmpty
                ? RemoteConfigService.instance.userAgent
                : kUniversalMobileUserAgent,
            'Accept':
                'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            'Referer': 'https://www.tiktok.com/',
            'Sec-Fetch-Mode': 'navigate',
          },
          validateStatus: (status) => status != null && status < 400,
        ),
      );
      final html = res.data ?? '';

      final patterns = <RegExp>[];
      final remotePattern = RemoteConfigService.instance.tiktokRegex;
      if (remotePattern.isNotEmpty) {
        for (final p in remotePattern.split('|')) {
          if (p.trim().isNotEmpty) {
            try {
              patterns.add(RegExp(p.trim()));
            } catch (_) {}
          }
        }
      }

      patterns.addAll([
        RegExp(r'"download_url":"(.*?)"'),
        RegExp(r'"playAddr":\s*"([^"]+)"'),
        RegExp(r'"downloadAddr":\s*"([^"]+)"'),
        RegExp(r'"play_addr":\s*\{\s*"url_list":\s*\["([^"]+)"'),
        RegExp(r'"url":\s*"(https://[^"]*tiktokcdn\.com[^"]+\.mp4[^"]*)"'),
        RegExp(r'<video[^>]+src="([^"]+)"'),
      ]);

      for (final pattern in patterns) {
        final match = pattern.firstMatch(html);
        if (match != null) {
          final rawUrl = (match.groupCount >= 1 ? match.group(1) : null) ?? match.group(0)!;
          final cleanUrl = evrenselTemizUrlShield(rawUrl);
          if (cleanUrl.isNotEmpty && cleanUrl.startsWith('http')) {
            return ResolvedMedia(
              url: Uri.parse(cleanUrl),
              fileName: 'tiktok_${DateTime.now().millisecondsSinceEpoch}.mp4',
              downloadHeaders: {
                'Referer': 'https://www.tiktok.com/',
                'User-Agent': RemoteConfigService.instance.userAgent.isNotEmpty
                    ? RemoteConfigService.instance.userAgent
                    : kUniversalMobileUserAgent,
                'Sec-Fetch-Mode': 'navigate',
              },
            );
          }
        }
      }
    } catch (e) {
      debugPrint('UniversalScraper: TikTok HTML doğrudan kazıma uyarısı: $e');
    }

    throw const MediaResolverException(
      'TikTok video adresi çözülemedi. Lütfen bağlantıyı kontrol edin.',
    );
  }

  /// C) PINTEREST: Kısa link yönlendirmesinden gelen HTML sayfa kaynağını
  /// indirip, <script> etiketlerindeki gizli .mp4 veya orijinal .jpg adreslerini ayıklar.
  Future<ResolvedMedia> extractPinterest(
    Uri source, {
    DownloadKind kind = DownloadKind.video,
  }) async {
    try {
      final res = await _dio.get<String>(source.toString());
      final html = res.data ?? '';

      // Eğer kullanıcı fotoğraf/resim formatı istediyse önce yüksek çözünürlüklü görselleri çek
      if (kind == DownloadKind.photo) {
        final imgPatterns = [
          RegExp(r'"url":\s*"(https://i\.pinimg\.com/originals/[^"]+)"'),
          RegExp(r'"url":\s*"(https://i\.pinimg\.com/[^"]+)"'),
          RegExp(r'<meta\s+property="og:image"\s+content="([^"]+)"'),
        ];
        for (final pattern in imgPatterns) {
          final match = pattern.firstMatch(html);
          if (match != null) {
            final rawUrl = match.group(1)!;
            final cleanUrl = evrenselTemizUrlShield(rawUrl);
            if (cleanUrl.isNotEmpty) {
              return ResolvedMedia(
                url: Uri.parse(cleanUrl),
                fileName:
                    'pinterest_${DateTime.now().millisecondsSinceEpoch}.jpg',
                mimeType: 'image/jpeg',
                downloadHeaders: {
                  'Referer': 'https://www.pinterest.com/',
                  'User-Agent': kUniversalDesktopUserAgent,
                },
              );
            }
          }
        }
      }

      // 1. Video URL Regex Kalıpları
      final videoPatterns = <RegExp>[];
      final remotePinterest = RemoteConfigService.instance.pinterestRegex;
      if (remotePinterest.isNotEmpty) {
        for (final p in remotePinterest.split('|')) {
          if (p.trim().isNotEmpty) {
            try {
              videoPatterns.add(RegExp(p.trim()));
            } catch (_) {}
          }
        }
      }
      videoPatterns.addAll([
        RegExp(r'"download_url":"(.*?)"'),
        RegExp(r'"url":\s*"(https?://[^"]+\.mp4[^"]*)"'),
        RegExp(r'<video[^>]+src="([^"]+)"'),
        RegExp(r'<meta\s+property="og:video"\s+content="([^"]+)"'),
        RegExp(r'"(https?://[^"]*(?:v1?\.pinimg\.com|pinimg\.com)/videos/mc/[^"]+)"'),
        RegExp(r'"url":\s*"(https?://[^"]+\.m3u8[^"]*)"'),
        RegExp(r'<source[^>]+src="([^"]+)"'),
      ]);

      for (final pattern in videoPatterns) {
        final match = pattern.firstMatch(html);
        if (match != null) {
          final rawUrl = (match.groupCount >= 1 ? match.group(1) : null) ?? match.group(0)!;
          var cleanUrl = evrenselTemizUrlShield(rawUrl);

          // HLS .m3u8 akışı tespit edilirse doğrudan 720p/1080p MP4 tekil dosya adresine dönüştür
          if (cleanUrl.contains('.m3u8') || cleanUrl.contains('/hls/')) {
            cleanUrl = cleanUrl
                .replaceAll('/hls/', '/720p/')
                .replaceAll('.m3u8', '.mp4');
          }

          if (cleanUrl.isNotEmpty && (cleanUrl.contains('.mp4') || cleanUrl.contains('/videos/mc/'))) {
            return ResolvedMedia(
              url: Uri.parse(cleanUrl),
              fileName:
                  'pinterest_${DateTime.now().millisecondsSinceEpoch}.mp4',
              downloadHeaders: {
                'Referer': 'https://www.pinterest.com/',
                'User-Agent': RemoteConfigService.instance.userAgent.isNotEmpty
                    ? RemoteConfigService.instance.userAgent
                    : kUniversalDesktopUserAgent,
              },
            );
          }
        }
      }

      // 2. Yüksek Çözünürlüklü Orijinal Görsel (Originals / 736x) Regex Kalıpları
      final imagePatterns = [
        RegExp(r'"url":\s*"(https://i\.pinimg\.com/originals/[^"]+)"'),
        RegExp(r'"url":\s*"(https://i\.pinimg\.com/[^"]+)"'),
        RegExp(r'<meta\s+property="og:image"\s+content="([^"]+)"'),
      ];

      for (final pattern in imagePatterns) {
        final match = pattern.firstMatch(html);
        if (match != null) {
          final rawUrl = (match.groupCount >= 1 ? match.group(1) : null) ?? match.group(0)!;
          var cleanUrl = evrenselTemizUrlShield(rawUrl);
          // 564x/736x/236x gibi küçük önizlemeleri en yüksek kaliteli originals klasörüne yükselt
          cleanUrl = cleanUrl
              .replaceAll('/236x/', '/originals/')
              .replaceAll('/474x/', '/originals/')
              .replaceAll('/564x/', '/originals/')
              .replaceAll('/736x/', '/originals/');

          if (cleanUrl.isNotEmpty) {
            return ResolvedMedia(
              url: Uri.parse(cleanUrl),
              fileName:
                  'pinterest_${DateTime.now().millisecondsSinceEpoch}.jpg',
              mimeType: 'image/jpeg',
              downloadHeaders: {
                'Referer': 'https://www.pinterest.com/',
                'User-Agent': kUniversalDesktopUserAgent,
              },
            );
          }
        }
      }

      throw const MediaResolverException(
        'Pinterest medyası HTML kaynağından ayıklanamadı.',
      );
    } catch (e) {
      if (e is MediaResolverException) rethrow;
      throw MediaResolverException('Pinterest kazıma hatası: $e');
    }
  }

  /// D) TWITTER (X): FxTwitter / VxTwitter API, tweet-embed ve yedek köprüleri
  /// kullanarak ham MP4 video veya ses adresini ayıklar.
  Future<ResolvedMedia> extractTwitter(Uri source) async {
    try {
      final tweetMatch = RegExp(r'status/(\d+)').firstMatch(source.toString());
      if (tweetMatch != null) {
        final tweetId = tweetMatch.group(1)!;

        // 1. FxTwitter API (https://api.fxtwitter.com/status/{id})
        try {
          final fxRes = await _dio.get<Map<String, dynamic>>(
            'https://api.fxtwitter.com/status/$tweetId',
            options: Options(
              headers: {
                'User-Agent': kUniversalDesktopUserAgent,
                'Accept': 'application/json',
              },
              validateStatus: (status) => status != null && status < 400,
            ),
          );
          final tweet = fxRes.data?['tweet'];
          if (tweet is Map) {
            final media = tweet['media'];
            if (media is Map) {
              final videos = media['videos'] as List<dynamic>?;
              if (videos != null && videos.isNotEmpty) {
                // En yüksek kaliteli videoyu seç
                String? bestUrl;
                int bestBitrate = -1;
                for (final v in videos) {
                  if (v is Map) {
                    final u = v['url']?.toString();
                    final bitrate = (v['bitrate'] as num?)?.toInt() ?? 0;
                    if (u != null && u.isNotEmpty && bitrate >= bestBitrate) {
                      bestBitrate = bitrate;
                      bestUrl = u;
                    }
                  }
                }
                bestUrl ??= (videos.first as Map?)?['url']?.toString();
                if (bestUrl != null && bestUrl.isNotEmpty) {
                  final cleanUrl = evrenselTemizUrlShield(bestUrl);
                  return ResolvedMedia(
                    url: Uri.parse(cleanUrl),
                    fileName: 'twitter_${tweetId}_${DateTime.now().millisecondsSinceEpoch}.mp4',
                    downloadHeaders: {
                      'Referer': 'https://twitter.com/',
                      'User-Agent': kUniversalDesktopUserAgent,
                    },
                  );
                }
              }
            }
          }
        } catch (_) {}

        // 2. VxTwitter API (https://api.vxtwitter.com/Twitter/status/{id})
        try {
          final vxRes = await _dio.get<Map<String, dynamic>>(
            'https://api.vxtwitter.com/Twitter/status/$tweetId',
            options: Options(
              headers: {
                'User-Agent': kUniversalDesktopUserAgent,
                'Sec-Fetch-Mode': 'navigate',
              },
              validateStatus: (status) => status != null && status < 400,
            ),
          );
          final data = vxRes.data;
          if (data != null) {
            final extended = data['media_extended'];
            String? videoUrl;
            if (extended is List) {
              for (final item in extended) {
                if (item is Map &&
                    (item['type'] == 'video' || item['type'] == 'gif') &&
                    item['url'] is String &&
                    (item['url'] as String).isNotEmpty) {
                  videoUrl = item['url'] as String;
                  break;
                }
              }
            }
            final mediaList = data['mediaURLs'];
            if (videoUrl == null && mediaList is List) {
              for (final item in mediaList) {
                if (item is String &&
                    (Uri.tryParse(item)?.path.toLowerCase().endsWith('.mp4') ?? false)) {
                  videoUrl = item;
                  break;
                }
              }
            }
            if (videoUrl != null) {
              final cleanUrl = evrenselTemizUrlShield(videoUrl);
              return ResolvedMedia(
                url: Uri.parse(cleanUrl),
                fileName: 'twitter_${tweetId}_${DateTime.now().millisecondsSinceEpoch}.mp4',
                downloadHeaders: {
                  'Referer': 'https://twitter.com/',
                  'User-Agent': kUniversalDesktopUserAgent,
                },
              );
            }
          }
        } catch (_) {}

        // 3. FxTwitter / Fixupx Discord Bot Meta Tag Köprüsü
        final bridgeUrls = [
          'https://fxtwitter.com/status/$tweetId',
          'https://fixupx.com/status/$tweetId',
          'https://vxtwitter.com/status/$tweetId',
        ];
        for (final bUrl in bridgeUrls) {
          try {
            final bRes = await _dio.get<String>(
              bUrl,
              options: Options(
                headers: {
                  'User-Agent':
                      'Mozilla/5.0 (compatible; Discordbot/2.0; +https://discordapp.com)',
                  'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
                },
                validateStatus: (status) => status != null && status < 400,
              ),
            );
            final bHtml = bRes.data ?? '';
            final videoMatch = RegExp(
                  r'''<meta[^>]+property=["']og:video(?::secure_url)?["'][^>]+content=["']([^"']+)["']''',
                ).firstMatch(bHtml) ??
                RegExp(
                  r'''<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:video(?::secure_url)?["']''',
                ).firstMatch(bHtml);
            if (videoMatch != null) {
              final cleanUrl = evrenselTemizUrlShield(videoMatch.group(1)!);
              if (cleanUrl.isNotEmpty && (cleanUrl.contains('.mp4') || cleanUrl.contains('twimg'))) {
                return ResolvedMedia(
                  url: Uri.parse(cleanUrl),
                  fileName: 'twitter_${tweetId}_${DateTime.now().millisecondsSinceEpoch}.mp4',
                  downloadHeaders: {
                    'Referer': 'https://twitter.com/',
                    'User-Agent': kUniversalDesktopUserAgent,
                  },
                );
              }
            }
          } catch (_) {}
        }
      }

      // 4. Doğrudan HTML ve Script Kaynağı Taraması
      final res = await _dio.get<String>(source.toString());
      final html = res.data ?? '';

      final twPatterns = <RegExp>[];
      final remoteTwitter = RemoteConfigService.instance.twitterRegex;
      if (remoteTwitter.isNotEmpty) {
        for (final p in remoteTwitter.split('|')) {
          if (p.trim().isNotEmpty) {
            try {
              twPatterns.add(RegExp(p.trim()));
            } catch (_) {}
          }
        }
      }
      twPatterns.addAll([
        RegExp(r'"download_url":"(.*?)"'),
        RegExp(r'(https://video\.twimg\.com/[^"\\]+\.mp4[^"\\]*)'),
        RegExp(r'"video_url":\s*"([^"]+)"'),
        RegExp(r'<meta\s+property="og:video:url"\s+content="([^"]+)"'),
        RegExp(r'<meta\s+property="og:video"\s+content="([^"]+)"'),
      ]);

      for (final pattern in twPatterns) {
        final match = pattern.firstMatch(html);
        if (match != null) {
          final rawUrl = (match.groupCount >= 1 ? match.group(1) : null) ?? match.group(0)!;
          final cleanUrl = evrenselTemizUrlShield(rawUrl);
          if (cleanUrl.isNotEmpty && cleanUrl.contains('.mp4')) {
            return ResolvedMedia(
              url: Uri.parse(cleanUrl),
              fileName: 'twitter_${DateTime.now().millisecondsSinceEpoch}.mp4',
              downloadHeaders: {
                'Referer': 'https://twitter.com/',
                'User-Agent': kUniversalDesktopUserAgent,
              },
            );
          }
        }
      }

      throw const MediaResolverException(
        'Twitter (X) video adresi bulunamadı.',
      );
    } catch (e) {
      if (e is MediaResolverException) rethrow;
      throw MediaResolverException('Twitter kazıma hatası: $e');
    }
  }

  /// E) INSTAGRAM: eeinstagram / vxinstagram yüksek hızlı CDN köprüleri
  /// ve CookieManager oturum çerezleri üzerinden videoları ve fotoğrafları çözer.
  Future<ResolvedMedia> extractInstagram(
    Uri source, {
    DownloadKind kind = DownloadKind.video,
  }) async {
    try {
      final sourceStr = source.toString();
      final shortcodeMatch = RegExp(
        r'(?:/(?:p|reel|reels|tv|share/reel|share/p)/)([a-zA-Z0-9_-]+)',
      ).firstMatch(sourceStr);
      final shortcode = shortcodeMatch?.group(1);

      if (shortcode != null && shortcode.isNotEmpty) {
        // 1. eeinstagram ve vxinstagram aktif CDN köprüleri üzerinden garantili çözümleme
        final bridgeEndpoints = [
          'https://eeinstagram.com/reel/$shortcode/',
          'https://vxinstagram.com/reel/$shortcode/',
          'https://eeinstagram.com/p/$shortcode/',
          'https://vxinstagram.com/p/$shortcode/',
        ];

        for (final bridgeUrl in bridgeEndpoints) {
          try {
            final bridgeRes = await _dio.get<String>(
              bridgeUrl,
              options: Options(
                headers: {
                  'User-Agent':
                      'Mozilla/5.0 (compatible; Discordbot/2.0; +https://discordapp.com)',
                  'Accept':
                      'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
                },
                validateStatus: (status) => status != null && status < 400,
              ),
            );

            final html = bridgeRes.data ?? '';
            final videoMatch = RegExp(
                  r'''<meta[^>]+property=["']og:video(?::secure_url)?["'][^>]+content=["']([^"']+)["']''',
                ).firstMatch(html) ??
                RegExp(
                  r'''<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:video(?::secure_url)?["']''',
                ).firstMatch(html);

            if (videoMatch != null && kind != DownloadKind.photo) {
              var videoUrl = videoMatch.group(1)!;
              if (videoUrl.startsWith('/')) {
                final bridgeUri = Uri.parse(bridgeUrl);
                videoUrl = '${bridgeUri.scheme}://${bridgeUri.host}$videoUrl';
              }

              final cleanUrl = evrenselTemizUrlShield(videoUrl);
              return ResolvedMedia(
                url: Uri.parse(cleanUrl),
                fileName:
                    'instagram_${shortcode}_${DateTime.now().millisecondsSinceEpoch}.mp4',
                downloadHeaders: {
                  'Referer': 'https://www.instagram.com/',
                  'User-Agent': kUniversalMobileUserAgent,
                },
              );
            }

            final imageMatch = RegExp(
                  r'''<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']''',
                ).firstMatch(html) ??
                RegExp(
                  r'''<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image["']''',
                ).firstMatch(html);

            if (imageMatch != null && kind == DownloadKind.photo) {
              var imageUrl = imageMatch.group(1)!;
              if (imageUrl.startsWith('/')) {
                final bridgeUri = Uri.parse(bridgeUrl);
                imageUrl = '${bridgeUri.scheme}://${bridgeUri.host}$imageUrl';
              }
              final cleanUrl = evrenselTemizUrlShield(imageUrl);
              return ResolvedMedia(
                url: Uri.parse(cleanUrl),
                fileName:
                    'instagram_${shortcode}_${DateTime.now().millisecondsSinceEpoch}.jpg',
                downloadHeaders: {
                  'Referer': 'https://www.instagram.com/',
                  'User-Agent': kUniversalMobileUserAgent,
                },
              );
            }
          } catch (_) {}
        }
      }

      // 2. Oturum Çerezi Enjeksiyonu ile Doğrudan Instagram HTML Sayfasını İndir
      final res = await _dio.get<String>(source.toString());
      final html = res.data ?? '';

      final igPatterns = <RegExp>[];
      final remoteIg = RemoteConfigService.instance.instagramRegex;
      if (remoteIg.isNotEmpty) {
        for (final p in remoteIg.split('|')) {
          if (p.trim().isNotEmpty) {
            try {
              igPatterns.add(RegExp(p.trim()));
            } catch (_) {}
          }
        }
      }
      igPatterns.addAll([
        RegExp(r'"download_url":"(.*?)"'),
        RegExp(r'<meta\s+property="og:video"\s+content="([^"]+)"'),
        RegExp(r'<meta\s+content="([^"]+)"\s+property="og:video"'),
        RegExp(r'"video_url":\s*"([^"]+)"'),
      ]);

      for (final pattern in kind == DownloadKind.photo ? <RegExp>[] : igPatterns) {
        final match = pattern.firstMatch(html);
        if (match != null) {
          final rawUrl = (match.groupCount >= 1 ? match.group(1) : null) ?? match.group(0)!;
          final cleanUrl = evrenselTemizUrlShield(rawUrl);
          return ResolvedMedia(
            url: Uri.parse(cleanUrl),
            fileName: 'instagram_${DateTime.now().millisecondsSinceEpoch}.mp4',
            downloadHeaders: {
              'Referer': 'https://www.instagram.com/',
              'User-Agent': RemoteConfigService.instance.userAgent.isNotEmpty
                  ? RemoteConfigService.instance.userAgent
                  : kUniversalMobileUserAgent,
            },
          );
        }
      }

      // 3. Instagram Fotoğraf (og:image) Desteği
      final ogImage = RegExp(r'<meta\s+property="og:image"\s+content="([^"]+)"')
          .firstMatch(html);
      if (ogImage != null && kind == DownloadKind.photo) {
        final cleanUrl = evrenselTemizUrlShield(ogImage.group(1)!);
        return ResolvedMedia(
          url: Uri.parse(cleanUrl),
          fileName: 'instagram_${DateTime.now().millisecondsSinceEpoch}.jpg',
          downloadHeaders: {
            'Referer': 'https://www.instagram.com/',
            'User-Agent': kUniversalMobileUserAgent,
          },
        );
      }

      throw const MediaResolverException(
        'Instagram medyasına erişilemedi. Bağlantının ve hesabınızın erişim iznini kontrol edin.',
      );
    } catch (e) {
      if (e is MediaResolverException) rethrow;
      throw MediaResolverException('Instagram çözme hatası: $e');
    }
  }

  /// F) FACEBOOK: CookieManager oturum çerezlerini (c_user, xs) isteğe
  /// ekleyerek HD veya SD video kaynaklarını ayıklar.
  Future<ResolvedMedia> extractFacebook(Uri source) async {
    try {
      final res = await _dio.get<String>(
        source.toString(),
        options: Options(
          headers: {
            'User-Agent': RemoteConfigService.instance.userAgent.isNotEmpty
                ? RemoteConfigService.instance.userAgent
                : kUniversalDesktopUserAgent,
            'Accept':
                'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            'Accept-Language': 'tr-TR,tr;q=0.9,en-US;q=0.8,en;q=0.7',
            'Sec-Fetch-Mode': 'navigate',
            'Sec-Fetch-Site': 'none',
            'Sec-Fetch-Dest': 'document',
            'Upgrade-Insecure-Requests': '1',
            'Referer': 'https://www.facebook.com/',
          },
        ),
      );
      final html = res.data ?? '';

      final fbPatterns = <RegExp>[];
      final remoteFb = RemoteConfigService.instance.facebookRegex;
      if (remoteFb.isNotEmpty) {
        for (final p in remoteFb.split('|')) {
          if (p.trim().isNotEmpty) {
            try {
              fbPatterns.add(RegExp(p.trim()));
            } catch (_) {}
          }
        }
      }
      fbPatterns.addAll([
        RegExp(r'"download_url":"(.*?)"'),
        RegExp(r'"browser_native_hd_url":\s*"([^"]+)"'),
        RegExp(r'"browser_native_sd_url":\s*"([^"]+)"'),
        RegExp(r'"playable_url_quality_hd":\s*"([^"]+)"'),
        RegExp(r'"hd_src":\s*"([^"]+)"'),
        RegExp(r'"playable_url":\s*"([^"]+)"'),
        RegExp(r'"sd_src":\s*"([^"]+)"'),
        RegExp(r'<meta\s+property="og:video(?::secure_url)?"\s+content="([^"]+)"'),
        RegExp(r'<meta\s+content="([^"]+)"\s+property="og:video(?::secure_url)?"'),
        RegExp(r'<meta\s+property="og:video:url"\s+content="([^"]+)"'),
      ]);

      final fbIdMatch = RegExp(
        r'(?:/(?:reel|reels|watch|videos|share/r|share/v)/|\?v=)(\d+)',
      ).firstMatch(source.toString());
      final fbId = fbIdMatch?.group(1) ?? '${DateTime.now().millisecondsSinceEpoch}';

      for (final pattern in fbPatterns) {
        final match = pattern.firstMatch(html);
        if (match != null) {
          final rawUrl = (match.groupCount >= 1 ? match.group(1) : null) ?? match.group(0)!;
          final cleanUrl = evrenselTemizUrlShield(rawUrl);
          return ResolvedMedia(
            url: Uri.parse(cleanUrl),
            fileName: 'facebook_$fbId.mp4',
            downloadHeaders: {
              'Referer': 'https://www.facebook.com/',
              'User-Agent': RemoteConfigService.instance.userAgent.isNotEmpty
                  ? RemoteConfigService.instance.userAgent
                  : kUniversalDesktopUserAgent,
            },
          );
        }
      }

      // Fotoğraf gönderisi desteği (og:image)
      final ogImage = RegExp(
        r'<meta\s+property="og:image"\s+content="([^"]+)"',
      ).firstMatch(html);
      if (ogImage != null) {
        final cleanUrl = evrenselTemizUrlShield(ogImage.group(1)!);
        return ResolvedMedia(
          url: Uri.parse(cleanUrl),
          fileName: 'facebook_$fbId.jpg',
          downloadHeaders: {
            'Referer': 'https://www.facebook.com/',
            'User-Agent': kUniversalDesktopUserAgent,
          },
        );
      }

      throw const MediaResolverException(
        'Facebook videosunun doğrudan adresi HTML kaynağında bulunamadı.',
      );
    } catch (e) {
      if (e is MediaResolverException) rethrow;
      throw MediaResolverException('Facebook kazıma hatası: $e');
    }
  }

  /// G) VIMEO: Vimeo config ve sayfa kaynağındaki progressive MP4 akışını çözer.
  /// Tür güvenliği: Gelen response.data Map cast edilmez, ham String olarak karşılanır
  /// ve Regex cımbızıyla en yüksek kaliteli progressive MP4 linki doğrudan ayıklanır.
  Future<ResolvedMedia> extractVimeo(Uri source) async {
    try {
      final vimeoMatch = RegExp(r'vimeo\.com/(?:video/)?(\d+)')
          .firstMatch(source.toString());
      final videoId = vimeoMatch?.group(1);

      // 1. Aday URL: Config JSON/HTML uç noktası
      // 2. Aday URL: Doğrudan video sayfası HTML kaynağı
      final targetUrls = <String>[
        if (videoId != null) 'https://player.vimeo.com/video/$videoId/config',
        if (videoId != null) 'https://player.vimeo.com/video/$videoId',
        source.toString(),
      ];

      for (final targetUrl in targetUrls) {
        try {
          final res = await _dio.get<dynamic>(
            targetUrl,
            options: Options(
              responseType: ResponseType.plain,
              headers: {
                'Referer': 'https://vimeo.com/',
                'User-Agent': kUniversalDesktopUserAgent,
              },
              validateStatus: (status) => status != null && status < 500,
            ),
          );

          // 1. Kesin Tür Kalkanı: response.data verisini doğrudan Map'e cast etme!
          final String hamMetin = res.data?.toString() ?? '';
          if (hamMetin.trim().isEmpty) continue;

          // 2. Regex Cımbızı: jsonDecode'a ihtiyaç duymadan progressive MP4 linklerini topla
          final progressiveLinks = <String>[];

          // Kullanıcının birincil Regex yapısı:
          final RegExp vimeoRegex =
              RegExp(r'"progressive":\[.*?file_code.*?"url":"(.*?)"');
          for (final match in vimeoRegex.allMatches(hamMetin)) {
            final raw = match.group(1);
            if (raw != null && raw.isNotEmpty) {
              progressiveLinks.add(raw);
            }
          }

          // Alternatif evrensel Vimeo mp4 yakalayıcı:
          final RegExp altRegex = RegExp(
            r'"url":"(https://player\.vimeo\.com/progressive_redirect/.*?)"',
          );
          for (final match in altRegex.allMatches(hamMetin)) {
            final raw = match.group(1);
            if (raw != null && raw.isNotEmpty) {
              progressiveLinks.add(raw);
            }
          }

          // Ek genel Vimeo CDN / Akamai / progressive MP4 yakalayıcılar
          final genericVimeoPatterns = [
            RegExp(r'"url":\s*"(https://[^"]*(?:vimeocdn|akamaized|fastly)[^"]*\.mp4[^"]*)"'),
            RegExp(r'"url":\s*"(https?://[^"]+\.mp4[^"]*)"'),
            RegExp(r'''['"]url['"]\s*:\s*['"](https?://[^'"]+\.mp4[^'"]*)['"]'''),
            RegExp(r'''url:\s*(https?://[^\s,}\]]+\.mp4[^\s,}\]]*)'''),
            RegExp(r'"download_url":"(https?://[^"]+\.mp4[^"]*)"'),
          ];

          for (final pattern in genericVimeoPatterns) {
            for (final match in pattern.allMatches(hamMetin)) {
              final raw = match.group(1);
              if (raw != null && raw.isNotEmpty) {
                progressiveLinks.add(raw);
              }
            }
          }

          // 3. Kaliteye göre sırala ve en yüksek kalitedeki ham .mp4 adresini bul
          if (progressiveLinks.isNotEmpty) {
            final validUrls = progressiveLinks
                .map(evrenselTemizUrlShield)
                .where((u) => u.startsWith('http') && u.contains('.mp4'))
                .toList();

            if (validUrls.isNotEmpty) {
              final nonExpiringUrls = validUrls.where((u) {
                if (!u.contains('exp=')) return true;
                final match = RegExp(r'exp=(\d+)').firstMatch(u);
                if (match == null) return true;
                final expSeconds = int.tryParse(match.group(1)!);
                if (expSeconds == null) return true;
                final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
                return expSeconds > (nowSeconds + 60);
              }).toList();

              if (nonExpiringUrls.isNotEmpty) {
                int qualityScore(String url) {
                  final lower = url.toLowerCase();
                  if (lower.contains('1080p') || lower.contains('1080')) return 1080;
                  if (lower.contains('720p') || lower.contains('720')) return 720;
                  if (lower.contains('540p') || lower.contains('540')) return 540;
                  if (lower.contains('480p') || lower.contains('480')) return 480;
                  if (lower.contains('360p') || lower.contains('360')) return 360;
                  if (lower.contains('240p') || lower.contains('240')) return 240;
                  return 100;
                }

                nonExpiringUrls.sort((a, b) => qualityScore(b).compareTo(qualityScore(a)));
                final bestUrl = nonExpiringUrls.first;

                final fileSuffix = videoId ?? DateTime.now().millisecondsSinceEpoch.toString();
                return ResolvedMedia(
                  url: Uri.parse(bestUrl),
                  fileName: 'vimeo_${fileSuffix}_${DateTime.now().millisecondsSinceEpoch}.mp4',
                  downloadHeaders: {
                    'Referer': 'https://vimeo.com/',
                    'User-Agent': kUniversalDesktopUserAgent,
                  },
                );
              }
            }
          }

          // 4. HLS (.m3u8) veya Master JSON Akışı Adayı: Progressive MP4 yoksa akış yayınını MP4 olarak akıt
          // Not: DRM korumalı (cbcs, cenc) akışlar hariç tutulur
          final hlsText = hamMetin.replaceAll(r'\/', '/');
          final hlsPatterns = [
            RegExp(r'"url":\s*"(https://[^"]*(?:skyfire|vimeocdn|akfire|fastly)[^"]*\.m3u8[^"]*)"'),
            RegExp(r'"default_cdn":\s*"[^"]*",.*?"url":\s*"(https://[^"]+\.m3u8[^"]*)"'),
            RegExp(r'"avc_url":\s*"(https://[^"]+\.m3u8[^"]*)"'),
          ];
          for (final pattern in hlsPatterns) {
            for (final match in pattern.allMatches(hlsText)) {
              final rawHls = match.group(1);
              if (rawHls != null && rawHls.isNotEmpty) {
                var cleanHlsUrl = evrenselTemizUrlShield(rawHls)
                    .replaceAll(r'\/', '/')
                    .replaceAll(r'\u0026', '&')
                    .replaceAll(r'\u003D', '=')
                    .replaceAll(r'\u003d', '=');
                if (cleanHlsUrl.contains('/drm/')) continue; // Şifreli DRM akışlarını geç
                final fileSuffix = videoId ?? DateTime.now().millisecondsSinceEpoch.toString();

                const headers = {
                  'User-Agent': kUniversalDesktopUserAgent,
                  'Referer': 'https://player.vimeo.com/',
                  'Origin': 'https://player.vimeo.com',
                };
                final playlists = await _selectHlsPlaylists(
                  Uri.parse(cleanHlsUrl),
                  headers,
                );

                return ResolvedMedia(
                  url: playlists.video,
                  fileName: 'vimeo_${fileSuffix}_${DateTime.now().millisecondsSinceEpoch}.mp4',
                  downloadHeaders: headers,
                  audioUrl: playlists.audio,
                  byteStreamProvider: () => _streamHlsSegments(
                    playlists.video.toString(),
                    customHeaders: headers,
                    mediaPlaylist: true,
                  ),
                  audioByteStreamProvider: playlists.audio == null
                      ? null
                      : () => _streamHlsSegments(
                          playlists.audio.toString(),
                          customHeaders: headers,
                          mediaPlaylist: true,
                        ),
                );
              }
            }
          }
        } catch (targetErr) {
          debugPrint('UniversalScraper: Vimeo target $targetUrl taranırken hata: $targetErr');
        }
      }

      throw const MediaResolverException('Vimeo video akışı bulunamadı.');
    } catch (e) {
      if (e is MediaResolverException) rethrow;
      throw MediaResolverException('Vimeo kazıma hatası: $e');
    }
  }

  /// H) DAILYMOTION: Metadata JSON veya sayfa kaynağındaki mp4 akışını çözer.
  Future<ResolvedMedia> extractDailymotion(Uri source) async {
    try {
      final dmMatch = RegExp(
        r'(?:dailymotion\.com/video/|dai\.ly/)([a-zA-Z0-9]+)',
      ).firstMatch(source.toString());
      if (dmMatch != null) {
        final videoId = dmMatch.group(1)!;
        final metaRes = await _dio.get<Map<String, dynamic>>(
          'https://www.dailymotion.com/player/metadata/video/$videoId',
          options: Options(
            headers: {
              'User-Agent': 'okhttp/4.9.2',
              'Referer': 'https://www.dailymotion.com/',
            },
            extra: {'no_cookie': true},
          ),
        );
        final qualities = metaRes.data?['qualities'];
        if (qualities is Map) {
          final autoStreams = qualities['auto'] as List<dynamic>?;
          if (autoStreams != null && autoStreams.isNotEmpty) {
            final streamUrl = autoStreams.first['url']?.toString();
            if (streamUrl != null && streamUrl.isNotEmpty) {
              final cleanUrl = evrenselTemizUrlShield(streamUrl);
              final streamUri = Uri.parse(cleanUrl);
              const headers = {
                'User-Agent': 'okhttp/4.9.2',
                'Referer': 'https://www.dailymotion.com/',
                'Origin': 'https://www.dailymotion.com',
              };
              if (!streamUri.path.toLowerCase().endsWith('.m3u8')) {
                return ResolvedMedia(
                  url: streamUri,
                  fileName: 'dailymotion_$videoId.mp4',
                  downloadHeaders: headers,
                );
              }
              final playlists = await _selectHlsPlaylists(
                streamUri,
                headers,
              );
              return ResolvedMedia(
                url: playlists.video,
                fileName: 'dailymotion_$videoId.mp4',
                downloadHeaders: headers,
                audioUrl: playlists.audio,
                byteStreamProvider: () => _streamHlsSegments(
                  playlists.video.toString(),
                  customHeaders: headers,
                  mediaPlaylist: true,
                ),
                audioByteStreamProvider: playlists.audio == null
                    ? null
                    : () => _streamHlsSegments(
                        playlists.audio.toString(),
                        customHeaders: headers,
                        mediaPlaylist: true,
                      ),
              );
            }
          }
        }
      }

      final res = await _dio.get<String>(source.toString());
      final html = res.data ?? '';
      final match =
          RegExp(r'<meta\s+property="og:video"\s+content="([^"]+)"')
              .firstMatch(html) ??
          RegExp(r'"download_url":"(.*?)"').firstMatch(html);
      if (match != null) {
        final cleanUrl = evrenselTemizUrlShield(match.group(1)!);
        return ResolvedMedia(
          url: Uri.parse(cleanUrl),
          fileName: 'dailymotion_${DateTime.now().millisecondsSinceEpoch}.mp4',
          downloadHeaders: {
            'Referer': 'https://www.dailymotion.com/',
            'User-Agent': kUniversalDesktopUserAgent,
          },
        );
      }

      throw const MediaResolverException('Dailymotion videosu çözülemedi.');
    } catch (e) {
      if (e is MediaResolverException) rethrow;
      throw MediaResolverException('Dailymotion kazıma hatası: $e');
    }
  }

  Future<({Uri video, Uri? audio})> _selectHlsPlaylists(
    Uri master,
    Map<String, String> headers,
  ) async {
    final response = await _dio.get<String>(
      master.toString(),
      options: Options(
        headers: headers,
        extra: {'no_cookie': true},
        validateStatus: (status) => status != null && status >= 200 && status < 300,
      ),
    );
    final playlist = response.data ?? '';
    if (response.statusCode == null || response.statusCode! < 200 ||
        response.statusCode! >= 300 || !playlist.trimLeft().startsWith('#EXTM3U')) {
      throw const MediaResolverException('Video oynatma listesi okunamadı.');
    }
    final lines = playlist.split('\n');
    final variants = <({Uri uri, String info, int pixels, int bandwidth})>[];
    String? info;
    for (final line in lines) {
      final text = line.trim();
      if (text.startsWith('#EXT-X-STREAM-INF:')) {
        info = text;
      } else if (info != null && text.isNotEmpty && !text.startsWith('#')) {
        final resolution = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(info);
        final bandwidth = RegExp(r'(?:^|,)BANDWIDTH=(\d+)')
            .firstMatch(info.substring('#EXT-X-STREAM-INF:'.length));
        variants.add((
          uri: master.resolve(text),
          info: info,
          pixels: resolution == null
              ? 0
              : int.parse(resolution.group(1)!) * int.parse(resolution.group(2)!),
          bandwidth: int.tryParse(bandwidth?.group(1) ?? '') ?? 0,
        ));
        info = null;
      }
    }
    if (variants.isEmpty) return (video: master, audio: null);
    variants.sort((a, b) {
      final resolutionOrder = b.pixels.compareTo(a.pixels);
      return resolutionOrder != 0
          ? resolutionOrder
          : b.bandwidth.compareTo(a.bandwidth);
    });
    final selected = variants.first;
    final group = RegExp(r'(?:^|,)AUDIO="([^"]+)"')
        .firstMatch(selected.info.substring('#EXT-X-STREAM-INF:'.length))
        ?.group(1);
    if (group == null) return (video: selected.uri, audio: null);

    final audioTracks = lines.map((line) => line.trim()).where((line) {
      if (!line.startsWith('#EXT-X-MEDIA:')) return false;
      final attributes = line.substring('#EXT-X-MEDIA:'.length);
      return RegExp(r'(?:^|,)TYPE=AUDIO(?:,|$)').hasMatch(attributes) &&
          RegExp(r'(?:^|,)GROUP-ID="([^"]+)"')
                  .firstMatch(attributes)
                  ?.group(1) ==
              group;
    }).toList();
    if (audioTracks.isEmpty) {
      throw const MediaResolverException('Video ses akışı bulunamadı.');
    }
    final track = audioTracks.firstWhere(
      (line) => RegExp(r'(?:^|,)DEFAULT=YES(?:,|$)')
          .hasMatch(line.substring('#EXT-X-MEDIA:'.length)),
      orElse: () => audioTracks.first,
    );
    final audioPath = RegExp(r'(?:^|,)URI="([^"]+)"')
        .firstMatch(track.substring('#EXT-X-MEDIA:'.length))
        ?.group(1);
    return (
      video: selected.uri,
      audio: audioPath == null ? null : master.resolve(audioPath),
    );
  }

  /// HLS (.m3u8) yayınını parça parça çekip birleşik mp4 bayt akışı olarak sunar.
  Stream<List<int>> _streamHlsSegments(
    String masterM3u8Url, {
    Map<String, String>? customHeaders,
    bool mediaPlaylist = false,
  }) async* {
    final masterUri = Uri.parse(masterM3u8Url);
    final headers = customHeaders ?? {
      'User-Agent': kUniversalDesktopUserAgent,
      'Referer': 'https://www.dailymotion.com/',
      'Origin': 'https://www.dailymotion.com',
    };

    final masterRes = await _dio.get<String>(
      masterM3u8Url,
      options: Options(
        headers: headers,
        extra: {'no_cookie': true},
        validateStatus: (status) => status != null && status >= 200 && status < 300,
      ),
    );
    if (masterRes.statusCode == null || masterRes.statusCode! < 200 ||
        masterRes.statusCode! >= 300 ||
        !(masterRes.data ?? '').trimLeft().startsWith('#EXTM3U')) {
      throw const MediaResolverException('Video oynatma listesi okunamadı.');
    }
    final masterLines = (masterRes.data ?? '').split('\n');

    // 1. En yüksek kaliteli alt playlist'i seç
    // Video veya ses yayını olan playlist'leri tespit et (alt yazı playlist'lerini hariç tut)
    String? chosenPlaylistUrl;
    final candidatePlaylists = <Map<String, dynamic>>[];
    String? currentStreamInf;

    for (final line in masterLines) {
      final t = line.trim();
      if (t.startsWith('#EXT-X-STREAM-INF:')) {
        currentStreamInf = t;
      } else if (t.isNotEmpty && !t.startsWith('#')) {
        final resolved = t.startsWith('http') ? t : masterUri.resolve(t).toString();
        candidatePlaylists.add({
          'url': resolved,
          'inf': currentStreamInf ?? '',
        });
        currentStreamInf = null;
      }
    }

    if (candidatePlaylists.isNotEmpty) {
      // Çözünürlük ve bitrate'e göre en yüksek kaliteli olanı seç
      candidatePlaylists.sort((a, b) {
        final infA = (a['inf'] as String).toLowerCase();
        final infB = (b['inf'] as String).toLowerCase();
        int score(String inf) {
          if (inf.contains('1080')) return 1080;
          if (inf.contains('720')) return 720;
          if (inf.contains('540')) return 540;
          if (inf.contains('480')) return 480;
          if (inf.contains('360')) return 360;
          if (inf.contains('240')) return 240;
          return 100;
        }
        return score(infB).compareTo(score(infA));
      });
      chosenPlaylistUrl = candidatePlaylists.first['url'] as String;
    } else {
      // Klasik satır satır tarama fallback
      for (final line in masterLines) {
        final t = line.trim();
        if (t.startsWith('http')) {
          chosenPlaylistUrl = t;
          if (t.contains('1080') || t.contains('720')) break;
        } else if (t.isNotEmpty && !t.startsWith('#')) {
          chosenPlaylistUrl = masterUri.resolve(t).toString();
          if (t.contains('1080') || t.contains('720')) break;
        }
      }
    }

    if (mediaPlaylist) {
      chosenPlaylistUrl = masterM3u8Url;
    } else if (chosenPlaylistUrl == null) {
      throw const MediaResolverException('Video oynatma listesi bulunamadı.');
    }

    final subUri = Uri.parse(chosenPlaylistUrl);
    var subLines = masterLines;
    if (!mediaPlaylist) {
      final response = await _dio.get<String>(
        chosenPlaylistUrl,
        options: Options(
          headers: headers,
          extra: {'no_cookie': true},
          validateStatus: (status) => status != null && status >= 200 && status < 300,
        ),
      );
      final playlist = response.data ?? '';
      if (response.statusCode == null || response.statusCode! < 200 ||
          response.statusCode! >= 300 || !playlist.trimLeft().startsWith('#EXTM3U')) {
        throw const MediaResolverException('Video oynatma listesi okunamadı.');
      }
      subLines = playlist.split('\n');
    }

    String? initUriStr;
    final segmentUris = <String>[];

    for (final line in subLines) {
      final t = line.trim();
      if ((t.startsWith('#EXT-X-KEY:') && !t.contains('METHOD=NONE')) ||
          t.startsWith('#EXT-X-BYTERANGE:') ||
          (t.startsWith('#EXT-X-MAP:') && t.contains('BYTERANGE='))) {
        throw const MediaResolverException(
          'Bu video akış biçimi desteklenmiyor.',
        );
      }
      if (t.startsWith('#EXT-X-MAP:URI="')) {
        final end = t.indexOf('"', 16);
        if (end > 16) {
          initUriStr = t.substring(16, end);
        }
      } else if (t.isNotEmpty && !t.startsWith('#')) {
        segmentUris.add(t);
      }
    }

    // 2. Fragmented MP4 (fMP4) Init Segment'ini akışa gönder
    if (initUriStr != null) {
      final initFull = subUri.resolve(initUriStr).toString();
      final initRes = await _dio.get<List<int>>(
        initFull,
        options: Options(
          responseType: ResponseType.bytes,
          headers: headers,
          extra: {'no_cookie': true},
          validateStatus: (status) => status != null && status >= 200 && status < 300,
        ),
      );
      if (initRes.statusCode == null || initRes.statusCode! < 200 ||
          initRes.statusCode! >= 300 || initRes.data == null ||
          initRes.data!.isEmpty ||
          (initRes.headers.value('content-type') ?? '').toLowerCase().contains('text/html')) {
        throw const MediaResolverException('Video başlangıç bölümü indirilemedi.');
      }
      yield initRes.data!;
    }

    // 3. Sırasıyla tüm video segmentlerini çek ve kesintisiz akıt
    for (final seg in segmentUris) {
      final segFull = subUri.resolve(seg).toString();
      final segRes = await _dio.get<List<int>>(
        segFull,
        options: Options(
          responseType: ResponseType.bytes,
          headers: headers,
          extra: {'no_cookie': true},
          validateStatus: (status) => status != null && status >= 200 && status < 300,
        ),
      );
      if (segRes.statusCode == null || segRes.statusCode! < 200 ||
          segRes.statusCode! >= 300 || segRes.data == null ||
          segRes.data!.isEmpty ||
          (segRes.headers.value('content-type') ?? '').toLowerCase().contains('text/html')) {
        throw const MediaResolverException('Video bölümü indirilemedi.');
      }
      yield segRes.data!;
    }
  }

  /// I) JENERİK VE DOĞRUDAN BAĞLANTI ÇÖZÜMLEMESİ
  Future<ResolvedMedia> extractGeneric(Uri source, DownloadKind kind) async {
    final cleanUrl = evrenselTemizUrlShield(source.toString());
    final effectiveSource = Uri.tryParse(cleanUrl) ?? source;
    final ext = kind == DownloadKind.audio ? '.mp3' : '.mp4';
    return ResolvedMedia(
      url: effectiveSource,
      fileName: 'vidsave_${DateTime.now().millisecondsSinceEpoch}$ext',
      downloadHeaders: {
        'User-Agent': kUniversalMobileUserAgent,
        'Accept': '*/*',
        'Accept-Language': 'tr-TR,tr;q=0.9,en-US;q=0.8,en;q=0.7',
        'Connection': 'keep-alive',
      },
    );
  }

  /// J) YEDEK ÇÖZÜMLEYİCİ (Regex Fallback Emniyet Supabı):
  /// Ana çözümleyici motorlardan herhangi biri başarısız olduğunda veya istisna fırlattığında
  /// otomatik devreye girer. Gelen ham veriyi String olarak tarayıp içindeki .mp4 veya .mp3
  /// uzantılı bağlantıları doğrudan cımbızlayarak kurtarır.
  Future<ResolvedMedia> extractWithRegexFallback(
    Uri source,
    DownloadKind kind, {
    String? rawData,
  }) async {
    String html = rawData ?? '';
    if (html.isEmpty) {
      try {
        final res = await _dio.get<String>(
          source.toString(),
          options: Options(
            validateStatus: (status) => status != null && status < 500,
          ),
        );
        html = res.data ?? '';
      } catch (e) {
        debugPrint('UniversalScraper Regex Fallback get error: $e');
      }
    }

    if (html.isNotEmpty) {
      final isAudio = kind == DownloadKind.audio;
      final targetExt = isAudio ? 'mp3' : 'mp4';

      final patterns = isAudio
          ? [
              RegExp(r'''(?:https?://|//)[^\s"'<>\\]+?\.(?:mp3|m4a|aac|wav|ogg)(?:[^\s"'<>\\]*)?''', caseSensitive: false),
              RegExp(r'''https?:\\/\\/[^\s"'<>\\]+?\.(?:mp3|m4a|aac|wav|ogg)(?:[^\s"'<>\\]*)?''', caseSensitive: false),
              RegExp(r'"download_url":"(.*?)"'),
              RegExp(r'"audio_url":"(.*?)"'),
              RegExp(r'<audio[^>]+src="([^"]+)"', caseSensitive: false),
            ]
          : [
              RegExp(r'''(?:https?://|//)[^\s"'<>\\]+?\.(?:mp4|m4a|webm)(?:[^\s"'<>\\]*)?''', caseSensitive: false),
              RegExp(r'''https?:\\/\\/[^\s"'<>\\]+?\.(?:mp4|m4a|webm)(?:[^\s"'<>\\]*)?''', caseSensitive: false),
              RegExp(r'"download_url":"(.*?)"'),
              RegExp(r'"playAddr":\s*"([^"]+)"'),
              RegExp(r'"playable_url_quality_hd":\s*"([^"]+)"'),
              RegExp(r'"playable_url":\s*"([^"]+)"'),
              RegExp(r'"video_url":\s*"([^"]+)"'),
              RegExp(r'<video[^>]+src="([^"]+)"', caseSensitive: false),
              RegExp(r'<source[^>]+src="([^"]+)"', caseSensitive: false),
              RegExp(r'<meta[^>]+(?:og:video|twitter:player:stream)[^>]+content="([^"]+)"', caseSensitive: false),
            ];

      for (final pattern in patterns) {
        final matches = pattern.allMatches(html);
        for (final match in matches) {
          final rawMatch = (match.groupCount >= 1 ? match.group(1) : null) ?? match.group(0);
          if (rawMatch != null && rawMatch.trim().isNotEmpty) {
            final clean = evrenselTemizUrlShield(rawMatch);
            final cleanLower = clean.toLowerCase();
            final hasMatchingExt = isAudio
                ? (cleanLower.contains('.mp3') || cleanLower.contains('.m4a'))
                : (cleanLower.contains('.mp4') || cleanLower.contains('.webm') || cleanLower.contains('video'));
            if (clean.startsWith('http') && hasMatchingExt) {
              debugPrint('UniversalScraper: Regex Fallback emniyet supabı başarıyla link yakaladı -> $clean');
              return ResolvedMedia(
                url: Uri.parse(clean),
                fileName: 'fallback_${DateTime.now().millisecondsSinceEpoch}.$targetExt',
                downloadHeaders: {
                  'User-Agent': kUniversalDesktopUserAgent,
                  'Referer': '${source.scheme}://${source.host}/',
                  'Origin': '${source.scheme}://${source.host}',
                },
              );
            }
          }
        }
      }
    }

    throw const MediaResolverException(
      'Medya adresi otomatik yedek taramada da bulunamadı. Lütfen bağlantıyı kontrol edin.',
    );
  }

  /// K) PYTHON BACKEND YEDEK GÜVENCESİ (Fallback URL):
  /// Cihaz içi tüm regex ve kazıma algoritmaları başarısız olursa, Remote Config'den
  /// gelen `backup_api_url` adresine istek göndererek medyayı garantili çözer.
  Future<ResolvedMedia> extractWithBackendFallback(
    Uri source,
    DownloadKind kind, {
    required String backupApiUrl,
    int? height,
    double? startTime,
    double? endTime,
    String? audioEffect,
  }) async {
    final baseUri = Uri.parse(evrenselTemizUrlShield(backupApiUrl));
    final body = <String, dynamic>{
      'url': source.toString(),
      'kind': kind == DownloadKind.audio ? 'audio' : 'video',
      if (height != null && height > 0) 'height': height,
      if (startTime != null && startTime > 0) 'start_time': startTime,
      if (endTime != null && endTime > 0) 'end_time': endTime,
      if (audioEffect != null && audioEffect.isNotEmpty) 'audio_effect': audioEffect,
    };

    final res = await _dio.post<Map<String, dynamic>>(
      baseUri.resolve('/api/resolve').toString(),
      data: body,
      options: Options(
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'User-Agent': kUniversalDesktopUserAgent,
        },
      ),
    );

    final data = res.data;
    if (data == null) {
      throw const MediaResolverException('Yedek backend boş yanıt döndürdü.');
    }

    final status = (data['status'] as String? ?? '').toLowerCase();
    if (status == 'ready' || status == 'ok') {
      final downloadUrl = data['url']?.toString();
      if (downloadUrl != null && downloadUrl.isNotEmpty) {
        final parsedUrl = Uri.tryParse(downloadUrl);
        final effectiveUrl = (parsedUrl != null && parsedUrl.hasScheme)
            ? parsedUrl
            : baseUri.resolve(downloadUrl);
        final title = data['title']?.toString() ?? 'media';
        final ext = kind == DownloadKind.audio ? '.mp3' : '.mp4';
        return ResolvedMedia(
          url: effectiveUrl,
          fileName: '${_sanitizeFileName(title)}$ext',
          downloadHeaders: {
            'User-Agent': kUniversalDesktopUserAgent,
          },
        );
      }
    }

    throw MediaResolverException(
      data['error']?.toString() ?? 'Yedek backend medyayı çözemedi.',
    );
  }

  /// 3 AŞAMALI GÜVENLİK KALKANI: MEDYA DOĞRULAMA FONKSİYONU
  ///
  /// İndirme başlamadan önce linke hafif bir dio.head() isteği atarak Content-Type
  /// ve Content-Length başlıklarını okur.
  /// • Eğer tür text/html, application/json veya text/plain ise,
  /// Remote Config servisine gizli hata sinyali raporlar ve `false` döndürür.
  Future<bool> _verifyResolvedMediaSecurity(ResolvedMedia media, Uri originalSource) async {
    // ByteStreamProvider (Örn. YoutubeExplode doğrudan pipe akışı) varsa HTTP HEAD gerekmez
    if (media.byteStreamProvider != null) {
      return true;
    }

    try {
      final response = await _dio.head<dynamic>(
        media.url.toString(),
        options: Options(
          headers: media.downloadHeaders,
          followRedirects: true,
          validateStatus: (status) => status != null && status < 500,
        ),
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200 || response.statusCode == 206) {
        final contentType =
            (response.headers.value('content-type') ?? '').toLowerCase().trim();
        final lengthStr = response.headers.value('content-length');
        final length = lengthStr != null ? int.tryParse(lengthStr) : null;

        final isBanned = contentType.contains('text/html') ||
            contentType.contains('application/json') ||
            contentType.contains('text/plain');

        final isMedia = contentType.startsWith('video/') ||
            contentType.startsWith('audio/') ||
            contentType.startsWith('image/') ||
            contentType.contains('application/octet-stream') ||
            contentType.contains('octet-stream') ||
            contentType.contains('mp4') ||
            contentType.contains('mpeg') ||
            contentType.contains('stream') ||
            contentType.contains('download') ||
            contentType.contains('application/x-mpegurl') ||
            contentType.contains('application/vnd.apple.mpegurl');

        if (contentType.isNotEmpty && (isBanned || !isMedia)) {
          unawaited(
            RemoteConfigService.instance.reportBotBlockSignal(
              failedUrl: media.url,
              reason: 'Scraper HEAD returned banned or non-media contentType: $contentType',
              contentType: contentType,
              contentLength: length,
            ),
          );
          return false;
        }

      }

      return true;
    } catch (e) {
      // HEAD isteği başarısız olduysa (örn. 405 Method Not Allowed) akışı kesme,
      // asıl Dio.download katmanındaki güvenlik sigortası korumayı tamamlar.
      debugPrint('UniversalScraper _verifyResolvedMediaSecurity uyarısı: $e');
      return true;
    }
  }

  // ---------------------------------------------------------------------------
  // EVRENSEL DİREKSİYON (Universal Dispatcher)
  // ---------------------------------------------------------------------------

  /// Verilen ham bağlantıyı evrensel kalkanla temizleyip doğru platform kazıyıcısına yönlendirir.
  Future<ResolvedMedia> resolve(
    Uri source,
    DownloadKind kind, {
    int? height,
    double? startTime,
    double? endTime,
    String? audioEffect,
  }) async {
    final cleanSourceStr = evrenselTemizUrlShield(source.toString());
    final effectiveSource = Uri.tryParse(cleanSourceStr) ?? source;
    final host = effectiveSource.host.toLowerCase();

    if (isDirectMediaUrl(effectiveSource)) {
      final rawName = effectiveSource.pathSegments.isEmpty
          ? 'vidsave_media.mp4'
          : effectiveSource.pathSegments.last;
      var fileName = rawName;
      if (kind == DownloadKind.audio) {
        final base = fileName.replaceAll(RegExp(r'\.[^.]+$'), '').trim();
        final safeBase = base.isNotEmpty ? base : 'vidsave_audio';
        fileName = '$safeBase.mp3';
      }
      return ResolvedMedia(
        url: effectiveSource,
        fileName: fileName,
        mimeType: kind == DownloadKind.audio ? 'audio/mpeg' : null,
        downloadHeaders: {
          'User-Agent': kUniversalMobileUserAgent,
          'Accept': '*/*',
          'Accept-Language': 'tr-TR,tr;q=0.9,en-US;q=0.8,en;q=0.7',
          'Connection': 'keep-alive',
        },
      );
    }

    ResolvedMedia? result;
    Object? primaryError;

    // 1. Birincil Platform Çözümleyici Katı Try-Catch Sarmalı
    try {
      if (host.contains('youtube.com') || host.contains('youtu.be')) {
        result = await extractYouTube(
          effectiveSource,
          kind,
          height: height,
          startTime: startTime,
          endTime: endTime,
          audioEffect: audioEffect,
        );
      } else if (host.contains('tiktok.com') || host.contains('douyin.com')) {
        result = await extractTikTok(effectiveSource);
      } else if (host.contains('instagram.com') || host.contains('instagr.am')) {
        result = await extractInstagram(effectiveSource, kind: kind);
      } else if (host.contains('facebook.com') ||
          host.contains('fb.watch') ||
          host.contains('fb.com')) {
        result = await extractFacebook(effectiveSource);
      } else if (host.contains('pinterest.com') || host.contains('pin.it')) {
        result = await extractPinterest(effectiveSource, kind: kind);
      } else if (host.contains('twitter.com') ||
          host.contains('x.com') ||
          host.contains('t.co')) {
        result = await extractTwitter(effectiveSource);
      } else if (host.contains('vimeo.com')) {
        result = await extractVimeo(effectiveSource);
      } else if (host.contains('dailymotion.com') || host.contains('dai.ly')) {
        result = await extractDailymotion(effectiveSource);
      } else {
        // Genel / doğrudan web sayfası bağlantısı (Chrome, Brave, Samsung Internet vb. harici tarayıcılardan kopyalanan linkler):
        // Sayfa URL'sini doğrudan indirmeye çalışmak yerine HTML içeriğindeki video/ses taglarını ve og:video kaynaklarını tara
        try {
          result = await extractWithRegexFallback(effectiveSource, kind);
          final isSecure = await _verifyResolvedMediaSecurity(result, effectiveSource);
          if (!isSecure) {
            result = null;
          }
        } catch (_) {
          result = null;
        }
        result ??= await extractGeneric(effectiveSource, kind);
      }

      // Güvenlik Kalkanı 1. ve 2. Aşama Denetimi:
      // Eğer birincil motor bir HTTP linki döndürdüyse (ve bilinen platform kazıyıcılarından geldiyse),
      // sahte HTML/JSON yanıtı mı kontrol et
      final isGeneric = !host.contains('youtube.com') &&
          !host.contains('youtu.be') &&
          !host.contains('tiktok.com') &&
          !host.contains('douyin.com') &&
          !host.contains('instagram.com') &&
          !host.contains('facebook.com') &&
          !host.contains('fb.watch') &&
          !host.contains('fb.com') &&
          !host.contains('pinterest.com') &&
          !host.contains('pin.it') &&
          !host.contains('twitter.com') &&
          !host.contains('x.com') &&
          !host.contains('vimeo.com') &&
          !host.contains('dailymotion.com');

      if (!isGeneric && result.byteStreamProvider == null && result.url.hasScheme) {
        final isSecure = await _verifyResolvedMediaSecurity(result, effectiveSource);
        if (!isSecure) {
          debugPrint('UniversalScraper: Birincil motor sahte HTML / bot kalkanına takıldı! Otomatik tamir ve yedek hatta yönlendiriliyor...');
          result = null;
        }
      }
    } catch (e, stack) {
      debugPrint('UniversalScraper: Ana çözümleyici hata verdi ($e), Yedek Regex Çözümleyiciye geçiliyor...\n$stack');
      primaryError = e;
    }

    // 2. Yedek Çözümleyici (Regex Fallback Emniyet Supabı)
    // Eğer ana çözümleyici motoru hata verirse, otomatik devreye girer
    if (result == null) {
      try {
        final regexResult = await extractWithRegexFallback(effectiveSource, kind);
        final isSecure = await _verifyResolvedMediaSecurity(regexResult, effectiveSource);
        if (isSecure) {
          result = regexResult;
        } else {
          debugPrint('UniversalScraper: Regex fallback sonucu da geçersiz içerik!');
        }
      } catch (fallbackError) {
        debugPrint('UniversalScraper: Yedek regex çözümleyici de başarısız oldu: $fallbackError');
      }
    }

    // 3. PYTHON BACKEND YEDEK GÜVENCESİ (FALLBACK URL - OTOMATİK TAMİR SİNYALİ)
    // Eğer buluttan gelen tüm yerel regex kalıpları başarısız olursa veya sahte HTML tespit edilirse,
    // Remote Config üzerinden yönetilen backup_api_url parametresine isteği yönlendirerek garantili çöz
    if (result == null) {
      final backupUrl = RemoteConfigService.instance.backupApiUrl.trim();
      if (backupUrl.isNotEmpty) {
        try {
          debugPrint('UniversalScraper: Python Backend Yedek Güvencesine (backup_api_url) yönlendiriliyor: $backupUrl');
          result = await extractWithBackendFallback(
            effectiveSource,
            kind,
            backupApiUrl: backupUrl,
            height: height,
            startTime: startTime,
            endTime: endTime,
            audioEffect: audioEffect,
          );
        } catch (backendError) {
          debugPrint('UniversalScraper: Python Backend Yedek API de başarısız oldu: $backendError');
        }
      }
    }

    // 4. Tüm motorlar başarısız olduysa kontrollü ve güvenli hata fırlat
    if (result == null) {
      throw DownloadExceptionHandler.mapToResolverException(primaryError, effectiveSource);
    }

    // Nihai temizlik kalkanını çıktı URL'sine de uygula
    final cleanMediaUrl =
        Uri.tryParse(evrenselTemizUrlShield(result.url.toString())) ??
        result.url;
    final cleanAudioUrl = result.audioUrl != null
        ? (Uri.tryParse(evrenselTemizUrlShield(result.audioUrl.toString())) ??
              result.audioUrl)
        : null;

    var resolvedUrl = cleanMediaUrl;
    var resolvedAudioUrl = cleanAudioUrl;
    var resolvedFileName = result.fileName;
    var resolvedByteStreamProvider = result.byteStreamProvider;
    var resolvedAudioByteStreamProvider = result.audioByteStreamProvider;

    if (kind == DownloadKind.audio) {
      final base = resolvedFileName.replaceAll(RegExp(r'\.[^.]+$'), '').trim();
      final safeBase = base.isNotEmpty ? base : 'vidsave_audio';
      resolvedFileName = '$safeBase.mp3';

      // Eğer doğrudan saf ses bağlantısı (audioUrl) varsa, onu doğrudan indirme URL'si olarak ata
      if (cleanAudioUrl != null && cleanAudioUrl.hasScheme) {
        resolvedUrl = cleanAudioUrl;
        resolvedAudioUrl = null;
        if (result.audioByteStreamProvider != null) {
          resolvedByteStreamProvider = result.audioByteStreamProvider;
          resolvedAudioByteStreamProvider = null;
        }
      }
    }

    return ResolvedMedia(
      url: resolvedUrl,
      fileName: resolvedFileName,
      mimeType: kind == DownloadKind.audio ? 'audio/mpeg' : result.mimeType,
      fileSizeInBytes: kind == DownloadKind.audio && cleanAudioUrl != null
          ? result.audioFileSizeInBytes
          : result.fileSizeInBytes,
      downloadHeaders: result.downloadHeaders,
      audioUrl: resolvedAudioUrl,
      audioFileSizeInBytes: result.audioFileSizeInBytes,
      startTime: result.startTime,
      endTime: result.endTime,
      audioEffect: result.audioEffect,
      byteStreamProvider: resolvedByteStreamProvider,
      audioByteStreamProvider: resolvedAudioByteStreamProvider,
    );
  }

  /// Medya indirilmeden önce başlık ve seçilebilir çözünürlükleri döndürür.
  Future<MediaPreview> preview(Uri source, DownloadKind kind) async {
    final cleanSourceStr = evrenselTemizUrlShield(source.toString());
    final effectiveSource = Uri.tryParse(cleanSourceStr) ?? source;
    final host = effectiveSource.host.toLowerCase();

    if (host.contains('youtube.com') || host.contains('youtu.be')) {
      final videoId = _extractYouTubeVideoId(effectiveSource);
      if (videoId == null) {
        throw const MediaResolverException('Geçersiz YouTube bağlantısı.');
      }
      final video = await _yt.videos.get(videoId);
      final manifest = await _yt.videos.streamsClient.getManifest(videoId);

      final qualities = <VideoQuality>[];
      if (kind == DownloadKind.video) {
        final seenHeights = <int>{};
        for (final stream in manifest.video) {
          final qualityLabel = stream.qualityLabel;
          final match = RegExp(r'(\d+)p').firstMatch(qualityLabel);
          final numericHeight = match != null
              ? int.tryParse(match.group(1)!) ?? stream.videoResolution.height
              : stream.videoResolution.height;

          if (numericHeight > 0 && seenHeights.add(numericHeight)) {
            qualities.add(
              VideoQuality(
                height: numericHeight,
                label:
                    '${numericHeight}p HD (${stream.container.name.toUpperCase()})',
                sizeInBytes: stream.size.totalBytes,
              ),
            );
          }
        }
        qualities.sort((a, b) => b.height.compareTo(a.height));
      } else {
        qualities.addAll(const [
          VideoQuality(
            height: 0,
            label: 'MP3 Ses Dosyası (320 kbps - En Yüksek Kalite)',
          ),
          VideoQuality(height: 192, label: 'MP3 Standart Kalite (192 kbps)'),
          VideoQuality(height: 128, label: 'MP3 Hızlı İndir (128 kbps)'),
        ]);
      }

      return MediaPreview(
        title: video.title,
        duration: video.duration,
        uploader: video.author,
        qualities: qualities,
      );
    }

    // Diğer platformlar için jenerik önizleme
    final defaultQualities = kind == DownloadKind.audio
        ? const [
            VideoQuality(
              height: 0,
              label: 'MP3 Ses Dosyası (320 kbps - En Yüksek Kalite)',
            ),
            VideoQuality(height: 192, label: 'MP3 Standart Kalite (192 kbps)'),
            VideoQuality(height: 128, label: 'MP3 Hızlı İndir (128 kbps)'),
          ]
        : const [
            VideoQuality(height: 0, label: 'Orijinal HD Medya (Önerilen)'),
            VideoQuality(height: 1080, label: '1080p Full HD'),
            VideoQuality(height: 720, label: '720p HD'),
          ];

    return MediaPreview(
      title: _extractGenericTitle(effectiveSource.toString()),
      qualities: defaultQualities,
    );
  }

  /// YouTube üzerinden müzik ve video arama (İstemci Taraflı)
  Future<List<SearchResultItem>> search(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    try {
      final searchList = await _yt.search.search(trimmed);
      final results = <SearchResultItem>[];

      for (final video in searchList.take(20)) {
        final duration = video.duration != null
            ? '${video.duration!.inMinutes}:${(video.duration!.inSeconds % 60).toString().padLeft(2, '0')}'
            : '';
        results.add(
          SearchResultItem(
            id: video.id.value,
            baslik: video.title,
            kanal: video.author,
            sure: duration,
            url: video.url,
          ),
        );
      }
      return results;
    } catch (_) {
      return const [];
    }
  }

  // ---------------------------------------------------------------------------
  // YARDIMCI METOTLAR
  // ---------------------------------------------------------------------------

  String? _extractYouTubeVideoId(Uri uri) {
    if (uri.host.contains('youtu.be')) {
      final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      return segments.isNotEmpty ? segments.first : null;
    }
    if (uri.queryParameters.containsKey('v')) {
      return uri.queryParameters['v'];
    }
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.contains('shorts') || segments.contains('embed')) {
      final idx = segments.contains('shorts')
          ? segments.indexOf('shorts')
          : segments.indexOf('embed');
      if (idx + 1 < segments.length) {
        return segments[idx + 1];
      }
    }
    return segments.isNotEmpty ? segments.last : null;
  }

  String _sanitizeFileName(String value) {
    final sanitized = value
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]+'), '_')
        .trim();
    return sanitized.isEmpty ? 'vidsave_media' : sanitized;
  }

  String _extractGenericTitle(String url) {
    try {
      final u = Uri.parse(evrenselTemizUrlShield(url));
      final last = u.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
      return last != null && last.isNotEmpty ? last : 'Medya İndirme';
    } catch (_) {
      return 'Medya İndirme';
    }
  }
}
