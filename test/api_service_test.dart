import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/api_service.dart';
import 'package:vid_downloader_app/backend_settings.dart';
import 'package:vid_downloader_app/home_screen.dart';
import 'package:vid_downloader_app/media_downloader.dart';
import 'package:vid_downloader_app/services/unified_download_engine.dart';

class _SettingsStore implements BackendSettingsStore {
  const _SettingsStore(this.settings);
  final BackendSettings settings;

  @override
  Future<BackendSettings> load() async => settings;

  @override
  Future<void> save(BackendSettings settings) async {}
}

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ApiService Tests', () {
    test('uses the configured default backend origin', () {
      expect(ApiService().baseUrl, BackendSettings.defaultBaseUrl);
    });

    test('direct m3u8 downloads are sent to backend analysis and do not fall back locally', () async {
      final previous = ApiService.instance;
      final requests = <RequestOptions>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 422,
                data: {
                  'status': 'error',
                  'error': {'message': 'HLS backend failure'},
                },
              ),
            );
          },
        ),
      );
      ApiService.setInstance(
        ApiService(
          settingsStore: const _SettingsStore(
            BackendSettings(
              baseUrl: 'https://configured.example',
              apiKey: 'test-key',
            ),
          ),
          dioClient: dio,
        ),
      );
      addTearDown(() => ApiService.setInstance(previous));

      await expectLater(
        UnifiedDownloadEngine.instance.download(
          rawUrl: 'https://cdn.example/video/playlist.m3u8?token=example',
          type: 'video',
          showSystemNotifications: false,
          showDownloadInterstitial: false,
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.message,
            'message',
            'HLS backend failure',
          ),
        ),
      );
      expect(requests, hasLength(1));
      expect(requests.single.path, endsWith('/api/analyze'));
      expect(
        requests.single.data['url'],
        'https://cdn.example/video/playlist.m3u8?token=example',
      );
    });

    test('device-only HLS downloads bypass backend analysis', () async {
      final previous = ApiService.instance;
      final requests = <RequestOptions>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            handler.next(options);
          },
        ),
      );
      ApiService.setInstance(
        ApiService(
          settingsStore: const _SettingsStore(
            BackendSettings(
              baseUrl: 'https://configured.example',
              apiKey: 'test-key',
            ),
          ),
          dioClient: dio,
        ),
      );
      addTearDown(() => ApiService.setInstance(previous));

      await expectLater(
        UnifiedDownloadEngine.instance.download(
          rawUrl: 'https://cdn.example/video/playlist.m3u8?token=local-only',
          type: 'video',
          deviceOnly: true,
          showSystemNotifications: false,
          showDownloadInterstitial: false,
        ),
        throwsA(isA<UnsupportedError>()),
      );
      expect(requests, isEmpty);
    });

    test('Instagram download and preview surface backend errors without local fallback', () async {
      final previous = ApiService.instance;
      final requests = <RequestOptions>[];
      final dio = Dio();
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        requests.add(options);
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 403,
          data: {
            'status': 'error',
            'error': {'message': 'Sunucu erişemedi'},
          },
        ));
      }));
      ApiService.setInstance(ApiService(
        settingsStore: const _SettingsStore(BackendSettings(
          baseUrl: 'https://configured.example',
          apiKey: 'test-key',
        )),
        dioClient: dio,
      ));
      addTearDown(() => ApiService.setInstance(previous));

      await expectLater(
        UnifiedDownloadEngine.instance.preview(
          'https://instagram.com/reel/abc/', DownloadKind.video,
        ),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Sunucu erişemedi')),
      );
      await expectLater(
        UnifiedDownloadEngine.instance.download(
          rawUrl: 'https://instagram.com/reel/video.mp4',
          type: 'video',
          showSystemNotifications: false,
        ),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Sunucu erişemedi')),
      );
      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request.uri.toString(), 'https://configured.example/api/analyze');
        expect(request.headers['X-Api-Key'], 'test-key');
        expect(request.data['url'], startsWith('https://instagram.com/reel/'));
      }
    });

    test('analyze sends Instagram photo requests as photos', () async {
      final dio = Dio();
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        expect(options.data, {'url': 'https://instagram.com/p/abc/', 'type': 'photo'});
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 200,
          data: {
            'status': 'success',
            'download_url': '/download?job=photo',
            'filename': 'photo.jpg',
            'ext': 'jpg',
          },
        ));
      }));
      final api = ApiService(
        baseUrl: 'https://vidsave.example',
        dioClient: dio,
        settingsStore: const _SettingsStore(BackendSettings(
          baseUrl: 'https://vidsave.example',
          apiKey: 'test-key',
        )),
      );
      final result = await api.analyze(
        url: 'https://instagram.com/p/abc/',
        type: 'photo',
      );
      expect(result.isImage, isTrue);
    });

    test('analyze sonucu uzantı, dosya adı ve URL üzerinden görseli tanır', () {
      AnalyzeResult result(String ext, String filename, String url) => AnalyzeResult(
        downloadUrl: url,
        title: 'Test',
        filename: filename,
        type: 'video',
        ext: ext,
      );
      expect(result('JPG', 'video.mp4', 'https://example.com/download').isImage, isTrue);
      expect(result('mp4', 'cover.JPEG', 'https://example.com/download').isImage, isTrue);
      expect(result('mp4', 'video.mp4', 'https://example.com/cover.webp?token=1').isImage, isTrue);
      expect(result('mp4', 'video.mp4', 'https://example.com/video.mp4?thumbnail=cover.jpg').isImage, isFalse);
    });

    test('analyze sonucu video isteğinde ses uzantısı ile ayırt edilir', () {
      AnalyzeResult result({
        required String type,
        required String ext,
        required String filename,
      }) => AnalyzeResult(
        downloadUrl: 'https://example.com/download',
        title: 'Test',
        filename: filename,
        type: type,
        ext: ext,
      );

      expect(
        result(type: 'video', ext: 'mp3', filename: 'video.mp3').isAudio,
        isTrue,
      );
      expect(
        result(type: 'video', ext: 'mp4', filename: 'video.mp4').isAudio,
        isFalse,
      );
    });

    const settingsStore = _SettingsStore(
      BackendSettings(baseUrl: 'http://127.0.0.1', apiKey: 'test-key'),
    );

    test(
      'headersForUrl only sends the API key to the configured backend',
      () async {
        final apiService = ApiService(
          baseUrl: 'http://127.0.0.1:8787',
          settingsStore: settingsStore,
        );

        expect(
          await apiService.headersForUrl(
            Uri.parse('http://127.0.0.1/download?job=video'),
          ),
          {'X-Api-Key': 'test-key'},
        );
        expect(
          await apiService.headersForUrl(
            Uri.parse('https://cdn.example/video.mp4'),
          ),
          isEmpty,
        );
      },
    );

    test('analyze resolves video stream successfully with clean headers and download_url', () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.path.endsWith('/api/analyze'), isTrue);
            expect(options.method, 'POST');
            expect(options.headers['X-Api-Key'], 'test-key');
            expect(options.data['url'], 'https://vimeo.com/123456');
            expect(options.data['type'], 'video');
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'status': 'success',
                  'download_url':
                      'https://player.vimeo.com/progressive_redirect/123.mp4',
                  'title': 'Test Vimeo Video',
                  'filename': 'Test Vimeo Video.mp4',
                  'duration': 120,
                  'type': 'video',
                  'ext': 'mp4',
                },
              ),
            );
          },
        ),
      );

      final apiService = ApiService(
        baseUrl: 'http://127.0.0.1:8787',
        dioClient: dio,
        settingsStore: settingsStore,
      );
      final result = await apiService.analyze(
        url: 'https://vimeo.com/123456',
        type: 'video',
      );

      expect(
        result.downloadUrl,
        'https://player.vimeo.com/progressive_redirect/123.mp4',
      );
      expect(result.title, 'Test Vimeo Video');
      expect(result.filename, 'Test Vimeo Video.mp4');
      expect(result.duration, 120);
      expect(result.type, 'video');
      expect(result.ext, 'mp4');
    });

    test('analyze resolves mp3 audio stream successfully', () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.data['type'], 'mp3');
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'status': 'success',
                  'download_url': 'https://example.com/audio_stream.m4a',
                  'title': 'Test Audio Track',
                  'filename': 'Test Audio Track.mp3',
                  'duration': 210,
                  'type': 'mp3',
                  'ext': 'mp3',
                },
              ),
            );
          },
        ),
      );

      final apiService = ApiService(
        baseUrl: 'http://127.0.0.1:8787',
        dioClient: dio,
        settingsStore: settingsStore,
      );
      final result = await apiService.analyze(
        url: 'https://youtube.com/watch?v=mock',
        type: 'mp3',
      );

      expect(result.downloadUrl, 'https://example.com/audio_stream.m4a');
      expect(result.title, 'Test Audio Track');
      expect(result.type, 'mp3');
    });

    test('analyze polls a pending job until its Storage URL is ready', () async {
      final dio = Dio();
      var requests = 0;
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        requests++;
        if (requests == 1) {
          expect(options.path, endsWith('/api/analyze'));
          handler.resolve(Response(
            requestOptions: options,
            statusCode: 202,
            data: {'status': 'running', 'job': 'job-1'},
          ));
        } else {
          expect(options.path, endsWith('/api/resolve'));
          expect(options.data, {'job': 'job-1'});
          expect(options.headers['X-Api-Key'], 'test-key');
          handler.resolve(Response(
            requestOptions: options,
            statusCode: 200,
            data: {
              'status': 'ready',
              'url': 'https://storage.googleapis.com/bucket/file.mp4?X-Goog-Signature=abc',
              'filename': 'file.mp4',
              'ext': 'mp4',
            },
          ));
        }
      }));
      final api = ApiService(
        baseUrl: 'http://127.0.0.1:8787',
        dioClient: dio,
        settingsStore: settingsStore,
      );
      final result = await api.analyze(url: 'https://example.com/video');
      expect(result.downloadUrl, contains('storage.googleapis.com'));
      expect(requests, 2);
    });

    test(
      'analyze throws ApiException when server returns error status',
      () async {
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 422,
                  data: {
                    'status': 'error',
                    'error': {
                      'code': 'stream_not_found',
                      'message': 'Medya akışı bulunamadı.',
                    },
                  },
                ),
              );
            },
          ),
        );

        final apiService = ApiService(
          baseUrl: 'http://127.0.0.1:8787',
          dioClient: dio,
          settingsStore: settingsStore,
        );
        expect(
          () => apiService.analyze(url: 'https://invalid.com/video'),
          throwsA(
            isA<ApiException>().having(
              (e) => e.message,
              'message',
              contains('Medya akışı bulunamadı.'),
            ),
          ),
        );
      },
    );

    test('default ApiService options use 30 seconds connect and receive timeouts', () {
      final service = ApiService();
      expect(service.dio.options.connectTimeout, const Duration(seconds: 30));
      expect(service.dio.options.receiveTimeout, const Duration(seconds: 30));
    });

    test('download sends the key only to the configured backend', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final directory = await Directory.systemTemp.createTemp('vidsave-api-test-');
        final receivedKeys = <String?>[];
        server.listen((request) async {
          receivedKeys.add(request.headers.value('X-Api-Key'));
          request.response.write('ok');
          await request.response.close();
        });
        final baseUrl = 'http://127.0.0.1:${server.port}';
        final service = ApiService(
          baseUrl: baseUrl,
          settingsStore: _SettingsStore(
            BackendSettings(baseUrl: baseUrl, apiKey: 'test-key'),
          ),
        );
        final backendFile = File('${directory.path}${Platform.pathSeparator}backend');
        final externalFile = File('${directory.path}${Platform.pathSeparator}external');
        try {
          await service.downloadFile(
            downloadUrl: '$baseUrl/download',
            savePath: backendFile.path,
          );
          expect(receivedKeys, ['test-key']);
          receivedKeys.clear();
          await service.downloadFile(
            downloadUrl: 'http://localhost:${server.port}/media',
            savePath: externalFile.path,
          );
          expect(receivedKeys, isNotEmpty);
          expect(receivedKeys.every((key) => key == null), isTrue);
        } finally {
          await server.close(force: true);
          if (backendFile.existsSync()) await backendFile.delete();
          if (externalFile.existsSync()) await externalFile.delete();
          await directory.delete();
        }
      }, _RealHttpOverrides());
    });

    test('backend download rejects rate-limited responses', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final directory = await Directory.systemTemp.createTemp('vidsave-api-test-');
        server.listen((request) async {
          request.response.statusCode = 429;
          await request.response.close();
        });
        final baseUrl = 'http://127.0.0.1:${server.port}';
        final service = ApiService(
          baseUrl: baseUrl,
          settingsStore: _SettingsStore(
            BackendSettings(baseUrl: baseUrl, apiKey: 'test-key'),
          ),
        );
        final file = File('${directory.path}${Platform.pathSeparator}download');
        try {
          await expectLater(
            service.downloadFile(downloadUrl: '$baseUrl/download', savePath: file.path),
            throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 429)),
          );
          expect(file.existsSync(), isFalse);
        } finally {
          await server.close(force: true);
          if (file.existsSync()) await file.delete();
          await directory.delete();
        }
      }, _RealHttpOverrides());
    });

    test('buildAggressiveBrowserHeaders sets Accept-Encoding to identity and Connection to keep-alive', () {
      final headers = ApiService.buildAggressiveBrowserHeaders(
        uri: Uri.parse('https://example.com/media.mp4'),
      );
      expect(headers['Accept-Encoding'], 'identity');
      expect(headers['Connection'], 'keep-alive');
    });
  });

  group('QuickDownloadWindow Widget Tests', () {
    testWidgets('Video İndir sends the Instagram link to the configured backend', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final previous = ApiService.instance;
      final requests = <RequestOptions>[];
      final dio = Dio();
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        requests.add(options);
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 403,
          data: {'status': 'error', 'error': {'message': 'Sunucu erişemedi'}},
        ));
      }));
      ApiService.setInstance(ApiService(
        settingsStore: const _SettingsStore(BackendSettings(
          baseUrl: 'https://configured.example',
          apiKey: 'test-key',
        )),
        dioClient: dio,
      ));
      addTearDown(() => ApiService.setInstance(previous));

      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: QuickDownloadWindow()),
      ));
      await tester.enterText(
        find.byType(TextField), 'https://instagram.com/reel/abc/',
      );
      await tester.tap(find.byKey(const Key('download_search_button')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(requests, isNotEmpty);
      expect(requests.first.uri.toString(), 'https://configured.example/api/analyze');
      expect(requests.first.headers['X-Api-Key'], 'test-key');
      expect(requests.first.data['url'], 'https://instagram.com/reel/abc/');
    });

    testWidgets('Renders input field, Video İndir, and MP3 İndir buttons', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: QuickDownloadWindow(initialUrl: 'https://vimeo.com/123456'),
          ),
        ),
      );

      expect(find.text('Hızlı İndirme Paneli'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Video İndir'), findsOneWidget);
      expect(find.text('MP3 İndir'), findsOneWidget);
    });

    testWidgets('Tapping download with empty URL displays error message', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: QuickDownloadWindow())),
      );

      final videoButton = find.text('Video İndir');
      await tester.tap(videoButton);
      await tester.pumpAndSettle();

      expect(
        find.text('Lütfen geçerli bir video veya ses bağlantısı yapıştırın.'),
        findsOneWidget,
      );
    });

    testWidgets('HomeScreen renders and initializes preview data state variables', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: HomeScreen()),
      );
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(QuickDownloadWindow), findsOneWidget);
    });
  });
}
