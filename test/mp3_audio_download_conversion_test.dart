import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/media_downloader.dart';
import 'package:vid_downloader_app/services/unified_download_engine.dart';
import 'package:vid_downloader_app/universal_scraper.dart';

class _FakeVideoResolver implements MediaResolver {
  _FakeVideoResolver(
    this.resolvedFile, {
    this.fileName = 'tiktok_sample_video.mp4',
  });
  final File resolvedFile;
  final String fileName;

  @override
  Future<MediaPreview> preview(Uri source, DownloadKind kind) async {
    return const MediaPreview(title: 'Test Video Preview');
  }

  @override
  Future<ResolvedMedia> resolve(
    Uri source,
    DownloadKind kind, {
    int? height,
    double? startTime,
    double? endTime,
    String? audioEffect,
  }) async {
    return ResolvedMedia(
      url: Uri.parse('https://example.com/tiktok_video.mp4'),
      fileName: fileName,
    );
  }

  @override
  Future<List<SearchResultItem>> search(String query) async => const [];
}

class _FakeVideoDownloader extends MediaDownloader {
  _FakeVideoDownloader(this.fakeDownloadedFile);
  final File fakeDownloadedFile;
  int downloadCount = 0;

  @override
  Future<File> download(
    ResolvedMedia media, {
    DownloadProgressCallback? onProgress,
    Duration timeout = const Duration(minutes: 30),
    bool publishToMediaStore = true,
  }) async {
    downloadCount++;
    return fakeDownloadedFile;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('mp3_test_');

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async {
        return tempDir.path;
      },
    );
  });

  tearDown(() async {
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('MP3 Audio Format & Conversion Validation', () {
    test('isGenuineMp3File correctly detects ID3v2 and MPEG frame sync, rejects MP4 ftyp', () async {
      // 1. MP3 with ID3v2 tag: "ID3"
      final id3File = File('${tempDir.path}/test_id3.mp3');
      await id3File.writeAsBytes([
        0x49,
        0x44,
        0x33,
        0x03,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
      ]);
      expect(await MediaDownloader.isGenuineMp3File(id3File), isTrue);

      // 2. MP3 with raw MPEG sync frame: 0xFF, 0xFB (MPEG-1 Layer 3)
      final mpegFile = File('${tempDir.path}/test_mpeg.mp3');
      await mpegFile.writeAsBytes([
        0xFF,
        0xFB,
        0x90,
        0x64,
        0x00,
        0x00,
        0x00,
        0x00,
      ]);
      expect(await MediaDownloader.isGenuineMp3File(mpegFile), isTrue);

      // 3. MP4 / M4A file with ftyp header: [0x00, 0x00, 0x00, 0x1C, 'f', 't', 'y', 'p', 'M', '4', 'A', ' ']
      final mp4File = File('${tempDir.path}/test_fake_mp3.mp3');
      await mp4File.writeAsBytes([
        0x00,
        0x00,
        0x00,
        0x1C,
        0x66,
        0x74,
        0x79,
        0x70,
        0x4D,
        0x34,
        0x41,
        0x20,
      ]);
      expect(await MediaDownloader.isGenuineMp3File(mp4File), isFalse);
    });

    test('UniversalScraper.resolve ensures fileName ends with .mp3 and mimeType is audio/mpeg for audio requests', () async {
      final scraper = UniversalScraper();
      final testUri = Uri.parse('https://example.com/some_song.mp4');

      final resolved = await scraper.resolve(testUri, DownloadKind.audio);
      expect(resolved.fileName.toLowerCase().endsWith('.mp3'), isTrue);
      expect(resolved.mimeType, 'audio/mpeg');
    });

    test('UnifiedDownloadEngine ensures MP3 download results in .mp3 file even if downloader returns .mp4', () async {
      // The test FFmpeg implementation copies the source, so provide MP3 data
      // under a non-MP3 extension to exercise the conversion path.
      final mp4File = File('${tempDir.path}/downloaded_video.mp4');
      await mp4File.writeAsBytes([
        0x49,
        0x44,
        0x33,
        0x03,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
      ]);

      final fakeResolver = _FakeVideoResolver(mp4File);
      final fakeDownloader = _FakeVideoDownloader(mp4File);

      final finalFile = await UnifiedDownloadEngine.instance.download(
        rawUrl: 'https://www.tiktok.com/@user/video/123456789',
        type: 'mp3',
        fallbackResolver: fakeResolver,
        fallbackDownloader: fakeDownloader,
      );

      // Final file MUST end with .mp3
      expect(finalFile.path.toLowerCase().endsWith('.mp3'), isTrue);
      expect(await finalFile.exists(), isTrue);
    });

    test(
      'MP3 request fails instead of returning audio in another format',
      () async {
        final nonMp3File = File('${tempDir.path}/downloaded_audio.m4a');
        await nonMp3File.writeAsString('not mp3 data');

        final fakeResolver = _FakeVideoResolver(
          nonMp3File,
          fileName: 'sample.m4a',
        );
        final fakeDownloader = _FakeVideoDownloader(nonMp3File);

        await expectLater(
          UnifiedDownloadEngine.instance.download(
            rawUrl: 'https://example.com/audio',
            type: 'mp3',
            fallbackResolver: fakeResolver,
            fallbackDownloader: fakeDownloader,
            showSystemNotifications: false,
            showDownloadInterstitial: false,
          ),
          throwsA(isA<MediaResolverException>()),
        );
      },
    );

    test('video download does not publish an audio stream as MP3', () async {
      final mp3File = File('${tempDir.path}/downloaded_audio.mp3');
      await mp3File.writeAsBytes([0x49, 0x44, 0x33]);

      final fakeResolver = _FakeVideoResolver(
        mp3File,
        fileName: 'tiktok_sample_audio.mp3',
      );
      final fakeDownloader = _FakeVideoDownloader(mp3File);

      await expectLater(
        UnifiedDownloadEngine.instance.download(
          rawUrl: 'https://www.tiktok.com/@user/video/123456789',
          type: 'video',
          fallbackResolver: fakeResolver,
          fallbackDownloader: fakeDownloader,
          showSystemNotifications: false,
          showDownloadInterstitial: false,
        ),
        throwsA(isA<MediaResolverException>()),
      );
      expect(fakeDownloader.downloadCount, 0);
    });
  });
}
