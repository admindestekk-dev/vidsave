import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vid_downloader_app/download_notification_service.dart';
import 'package:vid_downloader_app/services/multi_threaded_downloader.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android ranged download merges and completes notification', (
    tester,
  ) async {
    final contents = Uint8List.fromList(
      List<int>.generate(2 * 1024 * 1024 + 128, (i) => i % 251),
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requests = server.listen((request) async {
      request.response.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..contentLength = contents.length;

      if (request.method == 'HEAD') {
        await request.response.close();
        return;
      }

      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range == null) {
        request.response
          ..statusCode = HttpStatus.ok
          ..add(contents);
      } else {
        final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range);
        if (match == null) {
          request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          await request.response.close();
          return;
        }

        final start = int.parse(match.group(1)!);
        final end = int.parse(match.group(2)!);
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.set('content-range', 'bytes $start-$end/${contents.length}')
          ..headers.contentLength = end - start + 1
          ..add(contents.sublist(start, end + 1));
      }
      await request.response.close();
    });

    final directory = await getTemporaryDirectory();
    final target = File(
      '${directory.path}${Platform.pathSeparator}emulator_download_test.mp4',
    );

    try {
      final progress = <int>[];
      final result = await MultiThreadedDownloader(dioClient: Dio())
          .downloadWithAccelerator(
            url: 'http://127.0.0.1:${server.port}/test.mp4',
            savePath: target.path,
            onProgress: (received, _) => progress.add(received),
          );

      expect(await result.readAsBytes(), contents);
      expect(progress.last, contents.length);

      final notifications = DownloadNotificationService.instance;
      await notifications.showProgress(
        id: 98765,
        title: 'Emulator download test',
        percent: 100,
      );
      await notifications.showCompleted(
        id: 98765,
        title: 'Emulator download test',
        fileName: result.uri.pathSegments.last,
      );
    } finally {
      await requests.cancel();
      await server.close(force: true);
      if (await target.exists()) await target.delete();
    }
  });
}
