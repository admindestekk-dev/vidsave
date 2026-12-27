import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vid_downloader_app/backend_media_resolver.dart';
import 'package:vid_downloader_app/backend_settings.dart';
import 'package:vid_downloader_app/client_media_resolver.dart';
import 'package:vid_downloader_app/media_downloader.dart';
import 'package:vid_downloader_app/universal_scraper.dart';

void main() {
  group('BackendSettings', () {
    test(
      'uses the default unless a build define overrides it',
      () {
        expect(BackendSettings.defaultBaseUrl, 'https://vidsave-800ba.web.app');
      },
    );

    test('normalizes a valid backend URL', () {
      final settings = BackendSettings.fromInput(
        baseUrl: 'http://10.0.2.2:8787/',
        apiKey: ' secret ',
      );

      expect(settings.baseUrl, 'http://10.0.2.2:8787');
      expect(settings.baseUri.toString(), 'http://10.0.2.2:8787');
      expect(settings.apiKey, 'secret');
    });

    test('rejects non-HTTP URLs and paths', () {
      expect(
        () =>
            BackendSettings.fromInput(baseUrl: 'ftp://example.com', apiKey: ''),
        throwsFormatException,
      );
      expect(
        () => BackendSettings.fromInput(
          baseUrl: 'https://example.com/backend',
          apiKey: '',
        ),
        throwsFormatException,
      );
    });
  });

  group('BackendMediaResolver', () {
    const settings = BackendSettings(
      baseUrl: 'https://vidsave.example',
      apiKey: 'secret',
    );

    test(
      'posts kind and API key then resolves the relative download URL',
      () async {
        final client = MockClient((request) async {
          expect(request.url.toString(), 'https://vidsave.example/api/resolve');
          expect(request.headers['X-Api-Key'], 'secret');
          expect(jsonDecode(request.body), {
            'url': 'https://media.example/watch?v=123',
            'kind': 'audio',
          });
          return http.Response(
            jsonEncode({
              'status': 'ready',
              'job': 'job-1',
              'url': '/download?job=job-1',
              'filename': 'track.mp3',
              'mime': 'audio/mpeg',
              'fileSizeInBytes': 2048,
            }),
            200,
          );
        });
        final resolver = BackendMediaResolver(
          settingsStore: _MemoryBackendSettingsStore(settings),
          client: client,
        );

        final media = await resolver.resolve(
          Uri.parse('https://media.example/watch?v=123'),
          DownloadKind.audio,
        );

        expect(
          media.url.toString(),
          'https://vidsave.example/download?job=job-1',
        );
        expect(media.fileName, 'track.mp3');
        expect(media.mimeType, 'audio/mpeg');
        expect(media.fileSizeInBytes, 2048);
        expect(media.downloadHeaders, {'X-Api-Key': 'secret'});
        client.close();
      },
    );

    test('polls pending job using its job identifier', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        expect(request.headers['X-Api-Key'], 'secret');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (requests == 1) {
          expect(body.containsKey('job'), isFalse);
          return http.Response(
            jsonEncode({'status': 'running', 'job': 'job-2'}),
            200,
          );
        }
        expect(body['job'], 'job-2');
        return http.Response(
          jsonEncode({
            'status': 'ready',
            'job': 'job-2',
            'url': '/download?job=job-2',
            'filename': 'clip.mp4',
          }),
          200,
        );
      });
      final resolver = BackendMediaResolver(
        settingsStore: _MemoryBackendSettingsStore(settings),
        client: client,
        delay: (_) async {},
      );

      final media = await resolver.resolve(
        Uri.parse('https://media.example/watch'),
        DownloadKind.video,
      );

      expect(requests, 2);
      expect(media.fileName, 'clip.mp4');
      client.close();
    });

    test('preview requests info and parses available qualities', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/api/resolve');
        expect(jsonDecode(request.body), {
          'url': 'https://media.example/watch?v=456',
          'kind': 'video',
          'info': true,
        });
        return http.Response(
          jsonEncode({
            'status': 'info',
            'title': 'Test Video',
            'duration': 185,
            'uploader': 'Test Channel',
            'qualities': [
              {'height': 1080, 'label': '1080p', 'sizeInBytes': 50000000},
              {'height': 720, 'label': '720p', 'sizeInBytes': 25000000},
            ],
          }),
          200,
        );
      });
      final resolver = BackendMediaResolver(
        settingsStore: _MemoryBackendSettingsStore(settings),
        client: client,
      );

      final preview = await resolver.preview(
        Uri.parse('https://media.example/watch?v=456'),
        DownloadKind.video,
      );

      expect(preview.title, 'Test Video');
      expect(preview.duration?.inSeconds, 185);
      expect(preview.uploader, 'Test Channel');
      expect(preview.qualities.length, 2);
      expect(preview.qualities[0].height, 1080);
      expect(preview.qualities[0].label, '1080p');
      expect(preview.qualities[1].height, 720);
      client.close();
    });

    test('preview polls when status is running or pending', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (requests == 1) {
          expect(body.containsKey('job'), isFalse);
          return http.Response(
            jsonEncode({'status': 'running', 'job': 'probe-job-1'}),
            200,
          );
        }
        expect(body['job'], 'probe-job-1');
        return http.Response(
          jsonEncode({
            'status': 'info',
            'job': 'probe-job-1',
            'title': 'YouTube MP3 Track',
            'duration': 210,
            'uploader': 'Music Channel',
            'qualities': [],
          }),
          200,
        );
      });
      final resolver = BackendMediaResolver(
        settingsStore: _MemoryBackendSettingsStore(settings),
        client: client,
        delay: (_) async {},
      );

      final preview = await resolver.preview(
        Uri.parse('https://www.youtube.com/watch?v=dQw4w9WgXcQ'),
        DownloadKind.audio,
      );

      expect(requests, 2);
      expect(preview.title, 'YouTube MP3 Track');
      expect(preview.duration?.inSeconds, 210);
      client.close();
    });

    test('resolve passes chosen height parameter to backend', () async {
      final client = MockClient((request) async {
        expect(request.headers['X-Api-Key'], 'secret');
        expect(jsonDecode(request.body), {
          'url': 'https://media.example/watch?v=789',
          'kind': 'video',
          'height': 720,
          'maxHeight': 720,
        });
        return http.Response(
          jsonEncode({
            'status': 'ready',
            'job': 'job-3',
            'url': '/download?job=job-3',
            'filename': 'video_720p.mp4',
          }),
          200,
        );
      });
      final resolver = BackendMediaResolver(
        settingsStore: _MemoryBackendSettingsStore(settings),
        client: client,
      );

      final media = await resolver.resolve(
        Uri.parse('https://media.example/watch?v=789'),
        DownloadKind.video,
        height: 720,
      );

      expect(media.fileName, 'video_720p.mp4');
      client.close();
    });

    test('sends selected audio bitrate on every polling request', () async {
      for (final bitrate in [128, 192, 320]) {
        var requests = 0;
        final client = MockClient((request) async {
          requests++;
          expect(request.headers['X-Api-Key'], 'secret');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['height'], bitrate);
          expect(body['audioBitrate'], '${bitrate}K');
          expect(body.containsKey('maxHeight'), isFalse);
          if (requests == 1) {
            return http.Response(
              jsonEncode({'status': 'running', 'job': 'audio-job'}),
              200,
            );
          }
          expect(body['job'], 'audio-job');
          return http.Response(
            jsonEncode({
              'status': 'ready',
              'job': 'audio-job',
              'url': '/download?job=audio-job',
              'filename': 'track.mp3',
            }),
            200,
          );
        });
        final resolver = BackendMediaResolver(
          settingsStore: _MemoryBackendSettingsStore(settings),
          client: client,
          delay: (_) async {},
        );
        await resolver.resolve(
          Uri.parse('https://media.example/watch'),
          DownloadKind.audio,
          height: bitrate,
        );
        expect(requests, 2);
        client.close();
      }
    });

    test('surfaces backend string errors', () async {
      final client = MockClient((_) async {
        return http.Response(
          jsonEncode({'status': 'error', 'error': 'Kaynak engellendi.'}),
          422,
        );
      });
      final resolver = BackendMediaResolver(
        settingsStore: _MemoryBackendSettingsStore(settings),
        client: client,
      );

      await expectLater(
        resolver.resolve(
          Uri.parse('https://media.example/watch'),
          DownloadKind.video,
        ),
        throwsA(
          isA<MediaResolverException>().having(
            (error) => error.message,
            'message',
            'Kaynak engellendi.',
          ),
        ),
      );
      client.close();
    });

    test('does not accept a download URL on a different host', () async {
      final client = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'status': 'ready',
            'url': 'https://attacker.example/download?job=1',
          }),
          200,
        );
      });
      final resolver = BackendMediaResolver(
        settingsStore: _MemoryBackendSettingsStore(settings),
        client: client,
      );

      await expectLater(
        resolver.resolve(
          Uri.parse('https://media.example/watch'),
          DownloadKind.video,
        ),
        throwsA(isA<MediaResolverException>()),
      );
      client.close();
    });

    test('accepts a signed Storage URL without sending the backend key', () async {
      final client = MockClient((_) async => http.Response(jsonEncode({
        'status': 'ready',
        'mode': 'storage',
        'url': 'https://storage.googleapis.com/bucket/file.mp4?X-Goog-Signature=abc',
        'filename': 'file.mp4',
      }), 200));
      final resolver = BackendMediaResolver(
        settingsStore: _MemoryBackendSettingsStore(settings),
        client: client,
      );
      final media = await resolver.resolve(
        Uri.parse('https://media.example/watch'),
        DownloadKind.video,
      );
      expect(media.url.host, 'storage.googleapis.com');
      expect(media.downloadHeaders, isEmpty);
      client.close();
    });

    test('rejects a spoofed signed Storage host', () async {
      final client = MockClient((_) async => http.Response(jsonEncode({
        'status': 'ready',
        'mode': 'storage',
        'url': 'https://storage.googleapis.com.attacker.example/file?X-Goog-Signature=abc',
      }), 200));
      final resolver = BackendMediaResolver(
        settingsStore: _MemoryBackendSettingsStore(settings),
        client: client,
      );
      await expectLater(
        resolver.resolve(Uri.parse('https://media.example/watch'), DownloadKind.video),
        throwsA(isA<MediaResolverException>()),
      );
      client.close();
    });

    test('testConnection includes the saved API key', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/api/health');
        expect(request.headers['X-Api-Key'], 'secret');
        return http.Response(
          jsonEncode({'status': 'ok', 'authRequired': true}),
          200,
        );
      });
      final resolver = BackendMediaResolver(
        settingsStore: _MemoryBackendSettingsStore(settings),
        client: client,
      );

      await resolver.testConnection();
      client.close();
    });
  });

  group('Instagram backend routing', () {
    const settings = BackendSettings(
      baseUrl: 'https://vidsave.example',
      apiKey: 'secret',
    );

    test('client sends Instagram URLs and options to backend and polls', () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['job'] == null) {
          return http.Response(jsonEncode({'status': 'pending', 'job': 'ig'}), 200);
        }
        return http.Response(jsonEncode({
          'status': 'ready',
          'url': '/download?job=ig',
          'filename': 'reel.mp4',
        }), 200);
      });
      final dio = Dio();
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        fail('Unexpected local request: ${options.uri}');
      }));
      final scraper = UniversalScraper(
        dioClient: dio,
        backendResolver: BackendMediaResolver(
          settingsStore: _MemoryBackendSettingsStore(settings),
          client: client,
          delay: (_) async {},
        ),
      );
      final resolver = ClientMediaResolver(scraper: scraper);
      for (final url in [
        'https://www.instagram.com/reel/abc/?igsh=123',
        'https://instagr.am/p/abc/',
        'https://instagram.com/reel/video.mp4',
      ]) {
        final media = await resolver.resolve(
          Uri.parse(url),
          DownloadKind.video,
          height: 720,
          startTime: 2,
          endTime: 4,
          audioEffect: 'normal',
        );
        expect(media.url.toString(), 'https://vidsave.example/download?job=ig');
        expect(media.downloadHeaders, {'X-Api-Key': 'secret'});
      }
      expect(requests, hasLength(6));
      for (final request in requests) {
        expect(request.url.toString(), 'https://vidsave.example/api/resolve');
        expect(request.headers['X-Api-Key'], 'secret');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['height'], 720);
        expect(body['start_time'], 2);
        expect(body['end_time'], 4);
        expect(body['audio_effect'], 'normal');
      }
      expect(jsonDecode(requests.first.body)['url'],
          'https://www.instagram.com/reel/abc/?igsh=123');
      resolver.dispose();
      client.close();
    });

    test('Instagram photo uses authenticated analyze endpoint', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/api/analyze');
        expect(request.headers['X-Api-Key'], 'secret');
        expect(jsonDecode(request.body), {
          'url': 'https://instagram.com/p/abc/',
          'type': 'photo',
        });
        return http.Response(jsonEncode({
          'status': 'success',
          'download_url': '/download?job=photo',
          'filename': 'photo.jpg',
        }), 200);
      });
      final scraper = UniversalScraper(
        backendResolver: BackendMediaResolver(
          settingsStore: _MemoryBackendSettingsStore(settings),
          client: client,
        ),
      );
      final result = await scraper.extractInstagram(
        Uri.parse('https://instagram.com/p/abc/'),
        kind: DownloadKind.photo,
      );
      expect(result.url.toString(), 'https://vidsave.example/download?job=photo');
      expect(result.downloadHeaders['X-Api-Key'], 'secret');
      scraper.dispose();
      client.close();
    });

    test('backend errors propagate without local Instagram requests', () async {
      final client = MockClient((request) async => http.Response(jsonEncode({
        'status': 'error',
        'error': {'code': 'INSTAGRAM_LOGIN_REQUIRED', 'message': 'Sunucu erişemedi'},
      }), 403, headers: {'content-type': 'application/json; charset=utf-8'}));
      final dio = Dio();
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        fail('Unexpected local request: ${options.uri}');
      }));
      final scraper = UniversalScraper(
        dioClient: dio,
        backendResolver: BackendMediaResolver(
          settingsStore: _MemoryBackendSettingsStore(settings),
          client: client,
        ),
      );
      for (final operation in [
        () => scraper.resolve(Uri.parse('https://instagram.com/p/abc/'), DownloadKind.video),
        () => scraper.preview(Uri.parse('https://instagram.com/p/abc/'), DownloadKind.video),
      ]) {
        await expectLater(operation(), throwsA(isA<MediaResolverException>().having(
          (e) => e.message, 'message', 'Sunucu erişemedi',
        )));
      }
      scraper.dispose();
      client.close();
    });
  });
}

class _MemoryBackendSettingsStore implements BackendSettingsStore {
  const _MemoryBackendSettingsStore(this.settings);

  final BackendSettings settings;

  @override
  Future<BackendSettings> load() async => settings;

  @override
  Future<void> save(BackendSettings value) async {}
}
