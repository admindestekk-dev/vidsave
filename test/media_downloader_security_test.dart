import 'dart:io';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/media_downloader.dart';
import 'package:vid_downloader_app/remote_config_service.dart';

void main() {
  group('MediaDownloader 3 Aşamalı Güvenlik Kalkanı Testleri', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'downloader_security_test_',
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
      RemoteConfigService.instance.clearOverrides();
    });

    test('streamed HTML error pages are not saved as videos', () async {
      final downloader = MediaDownloader(
        directoryProvider: () async => tempDir,
      );
      final media = ResolvedMedia(
        url: Uri.parse('https://example.com/stream'),
        fileName: 'video.mp4',
        byteStreamProvider: () => Stream.value(
          utf8.encode(
            '  <HTML><HEAD><TITLE>Access Denied</TITLE></HEAD></HTML>',
          ),
        ),
      );

      await expectLater(
        downloader.download(media, publishToMediaStore: false),
        throwsA(isA<MediaVerificationException>()),
      );
      expect(tempDir.listSync(), isEmpty);
    });

    test(
      'a failed audio stream removes the already downloaded video stream',
      () async {
        final downloader = MediaDownloader(
          directoryProvider: () async => tempDir,
        );
        final media = ResolvedMedia(
          url: Uri.parse('https://example.com/video'),
          fileName: 'video.mp4',
          byteStreamProvider: () =>
              Stream.value([0, 0, 0, 24, ...ascii.encode('ftypisom')]),
          audioByteStreamProvider: () =>
              Stream.error(Exception('audio unavailable')),
        );
        await expectLater(
          downloader.download(media, publishToMediaStore: false),
          throwsA(isA<MediaDownloadException>()),
        );
        expect(tempDir.listSync(), isEmpty);
      },
    );

    test('1. Aşama: HEAD isteğinde text/html veya application/json döndüğünde indirmeyi abort eder ve MediaVerificationException fırlatır', () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (opts, handler) {
            if (opts.method == 'HEAD') {
              handler.resolve(
                Response(
                  requestOptions: opts,
                  statusCode: 200,
                  headers: Headers.fromMap({
                    'content-type': ['text/html; charset=utf-8'],
                    'content-length': ['15000'],
                  }),
                ),
              );
            } else {
              handler.reject(
                DioException(
                  requestOptions: opts,
                  error: 'İndirme başlamamalıydı!',
                ),
              );
            }
          },
        ),
      );

      final downloader = MediaDownloader(
        dioClient: dio,
        directoryProvider: () async => tempDir,
      );

      final media = ResolvedMedia(
        url: Uri.parse('https://example.com/fake_html_stream.mp4'),
        fileName: 'fake_test.mp4',
      );

      expect(
        () => downloader.download(media),
        throwsA(
          isA<MediaVerificationException>().having(
            (e) => e.isBotBlock,
            'isBotBlock',
            isTrue,
          ),
        ),
      );

      // Cihaz hafızasına sahte dosya yazılmamalı
      final files = tempDir.listSync();
      expect(files.isEmpty, isTrue);
    });

    test(
      'a short MP4 is accepted instead of being rejected by size alone',
      () async {
        final dio = Dio();
        final targetFile = File(
          '${tempDir.path}${Platform.pathSeparator}small_test.mp4',
        );
        final bytes = <int>[
          0,
          0,
          0,
          24,
          ...ascii.encode('ftypisom'),
          ...List.filled(128, 0),
        ];
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (opts, handler) {
              if (opts.method == 'HEAD') {
                handler.resolve(
                  Response(
                    requestOptions: opts,
                    statusCode: 200,
                    headers: Headers.fromMap({
                      'content-type': ['video/mp4'],
                      'content-length': ['${bytes.length}'],
                    }),
                  ),
                );
              } else {
                targetFile.writeAsBytesSync(bytes);
                handler.resolve(
                  Response(
                    requestOptions: opts,
                    statusCode: 200,
                    data: ResponseBody.fromBytes(bytes, 200),
                  ),
                );
              }
            },
          ),
        );

        final downloader = MediaDownloader(
          dioClient: dio,
          directoryProvider: () async => tempDir,
        );

        final media = ResolvedMedia(
          url: Uri.parse('https://example.com/small_video.mp4'),
          fileName: 'small_test.mp4',
        );

        final file = await downloader.download(
          media,
          publishToMediaStore: false,
        );
        expect(await file.readAsBytes(), bytes);
      },
    );

    test('small HTML disguised as video is deleted after download', () async {
      final dio = Dio();
      final targetFile = File(
        '${tempDir.path}${Platform.pathSeparator}fake.mp4',
      );
      final bytes = utf8.encode('<html><body>Access denied</body></html>');
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (opts, handler) {
            if (opts.method == 'HEAD') {
              handler.resolve(
                Response(
                  requestOptions: opts,
                  statusCode: 200,
                  headers: Headers.fromMap({
                    'content-type': ['video/mp4'],
                  }),
                ),
              );
            } else {
              targetFile.writeAsBytesSync(bytes);
              handler.resolve(
                Response(
                  requestOptions: opts,
                  statusCode: 200,
                  data: ResponseBody.fromBytes(bytes, 200),
                ),
              );
            }
          },
        ),
      );
      final downloader = MediaDownloader(
        dioClient: dio,
        directoryProvider: () async => tempDir,
      );
      await expectLater(
        downloader.download(
          ResolvedMedia(
            url: Uri.parse('https://example.com/fake.mp4'),
            fileName: 'fake.mp4',
          ),
          publishToMediaStore: false,
        ),
        throwsA(isA<MediaVerificationException>()),
      );
      expect(tempDir.listSync(), isEmpty);
    });

    test('1. ve 2. Aşama Geçerli: Gerçek video dosyası (> 1 MB, video/mp4) başarıyla indirilir', () async {
      final dio = Dio();
      final targetFile = File(
        '${tempDir.path}${Platform.pathSeparator}valid_test.mp4',
      );

      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (opts, handler) {
            if (opts.method == 'HEAD') {
              handler.resolve(
                Response(
                  requestOptions: opts,
                  statusCode: 200,
                  headers: Headers.fromMap({
                    'content-type': ['video/mp4'],
                    'content-length': ['2097152'], // 2 MB (> 1 MB)
                  }),
                ),
              );
            } else {
              targetFile.writeAsBytesSync(List.filled(2 * 1024 * 1024, 65));
              handler.resolve(
                Response(
                  requestOptions: opts,
                  statusCode: 200,
                  data: ResponseBody.fromBytes(
                    List.filled(2 * 1024 * 1024, 65),
                    200,
                    headers: {
                      Headers.contentTypeHeader: ['video/mp4'],
                    },
                  ),
                ),
              );
            }
          },
        ),
      );

      final downloader = MediaDownloader(
        dioClient: dio,
        directoryProvider: () async => tempDir,
      );

      final media = ResolvedMedia(
        url: Uri.parse('https://example.com/real_hd_video.mp4'),
        fileName: 'valid_test.mp4',
      );

      final downloadedFile = await downloader.download(media);
      expect(await downloadedFile.exists(), isTrue);
      expect(
        await downloadedFile.length(),
        greaterThanOrEqualTo(kMinValidMediaBytes),
      );
    });
  });
}
