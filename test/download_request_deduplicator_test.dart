import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/services/download_request_deduplicator.dart';

void main() {
  test(
    'blocks active and recent requests for the same URL and format',
    () async {
      var now = DateTime.utc(2026, 12, 14, 12);
      final deduplicator = DownloadRequestDeduplicator(
        clock: () => now,
        useNativeRegistry: false,
      );

      final first = await deduplicator.tryStart(
        'https://WWW.example.com/video?id=1#preview',
        'video',
      );
      expect(first, isNotNull);
      expect(
        await deduplicator.tryStart(
          'https://www.example.com/video?id=1',
          'video',
        ),
        isNull,
      );

      await first!.release();
      expect(
        await deduplicator.tryStart(
          'https://www.example.com/video?id=1',
          'video',
        ),
        isNull,
      );

      now = now.add(DownloadRequestDeduplicator.cooldown);
      final afterCooldown = await deduplicator.tryStart(
        'https://www.example.com/video?id=1',
        'video',
      );
      expect(afterCooldown, isNotNull);
      await afterCooldown!.release();
    },
  );

  test(
    'keeps distinct formats independent and serializes concurrent starts',
    () async {
      final deduplicator = DownloadRequestDeduplicator(
        useNativeRegistry: false,
      );
      final requests = await Future.wait([
        deduplicator.tryStart('https://example.com/video', 'video'),
        deduplicator.tryStart('https://example.com/video', 'video'),
      ]);

      expect(requests.whereType<DownloadRequestLease>(), hasLength(1));
      final activeVideo = requests.whereType<DownloadRequestLease>().single;
      final audio = await deduplicator.tryStart(
        'https://example.com/video',
        'mp3',
      );
      expect(audio, isNotNull);

      await activeVideo.release();
      await audio!.release();
    },
  );
}
