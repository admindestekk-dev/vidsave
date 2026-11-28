import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/services/multi_threaded_downloader.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('merges ranged download parts into the original file', () async {
    final contents = Uint8List.fromList(
      List<int>.generate(2 * 1024 * 1024 + 128, (i) => i % 251),
    );
    final tempDirectory = await Directory.systemTemp.createTemp(
      'vidsave_download_test_',
    );

    try {
      final target = File(
        '${tempDirectory.path}${Platform.pathSeparator}video.mp4',
      );
      final dio = Dio()..httpClientAdapter = _RangeDownloadAdapter(contents);
      final downloader = MultiThreadedDownloader(dioClient: dio);

      final result = await downloader.downloadWithAccelerator(
        url: 'https://test.invalid/video.mp4',
        savePath: target.path,
      );

      expect(await result.readAsBytes(), contents);
      expect(tempDirectory.listSync(), hasLength(1));
    } finally {
      await tempDirectory.delete(recursive: true);
    }
  });
}

class _RangeDownloadAdapter implements HttpClientAdapter {
  const _RangeDownloadAdapter(this.contents);

  final Uint8List contents;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final headers = {
      'accept-ranges': ['bytes'],
      'content-length': [contents.length.toString()],
    };
    if (options.method == 'HEAD') {
      return ResponseBody.fromBytes(const [], HttpStatus.ok, headers: headers);
    }

    final range = options.headers.entries
        .where((entry) => entry.key.toLowerCase() == 'range')
        .map((entry) => entry.value as String)
        .firstOrNull;
    final match = range == null
        ? null
        : RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range);
    if (match == null) {
      return ResponseBody.fromBytes(contents, HttpStatus.ok, headers: headers);
    }

    final start = int.parse(match.group(1)!);
    final end = int.parse(match.group(2)!);
    return ResponseBody.fromBytes(
      Uint8List.sublistView(contents, start, end + 1),
      HttpStatus.partialContent,
      headers: {
        'content-range': ['bytes $start-$end/${contents.length}'],
        'content-length': [(end - start + 1).toString()],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
