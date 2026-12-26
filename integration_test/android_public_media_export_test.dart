import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vidsave/public_downloads');
  const statusChannel = MethodChannel('vidsave/status_saver');

  testWidgets('exports video and audio without replacing the app copy', (
    tester,
  ) async {
    final directory = await getTemporaryDirectory();
    final prefix =
        'vidsave_export_test_${DateTime.now().microsecondsSinceEpoch}';
    final bytes = Uint8List.fromList(List.generate(1024, (i) => i % 251));
    final files = <File>[];

    try {
      for (final (extension, folder, collection) in [
        ('mp4', 'Movies/VidSave', 'video'),
        ('MP4', 'Movies/VidSave', 'video'),
        ('mkv', 'Download/VidSave/Video', 'downloads'),
        ('webm', 'Download/VidSave/Video', 'downloads'),
        ('mov', 'Download/VidSave/Video', 'downloads'),
        ('mp3', 'Music/VidSave', 'audio'),
        ('m4a', 'Music/VidSave', 'audio'),
        ('aac', 'Music/VidSave', 'audio'),
        ('ogg', 'Music/VidSave', 'audio'),
        ('wav', 'Download/VidSave/Mp3', 'downloads'),
      ]) {
        final itemPrefix =
            '${prefix}_${extension == 'MP4' ? 'uppercase' : extension}';
        final name = '$itemPrefix.$extension';
        final source = File('${directory.path}/$name');
        final firstCopy = File('/storage/emulated/0/$folder/$name');
        final secondCopy = File(
          '/storage/emulated/0/$folder/${itemPrefix}_1.$extension',
        );
        files.addAll([source, firstCopy, secondCopy]);
        await source.writeAsBytes(bytes);

        for (final copy in [firstCopy, secondCopy]) {
          final savedUri = await channel.invokeMethod<String>(
            'saveToDownloads',
            {
              'sourcePath': source.path,
              'fileName': name,
              'isAudio': true,
              'type': 'audio',
            },
          );
          expect(Uri.parse(savedUri!).pathSegments, contains(collection));
          expect(await copy.readAsBytes(), bytes);
          expect(await source.readAsBytes(), bytes);

          if (extension == 'mp4' && copy == firstCopy) {
            final statusName = '${prefix}_status.mp4';
            final statusCopy = File(
              '/storage/emulated/0/Movies/VidSave/$statusName',
            );
            files.add(statusCopy);
            final statusUri = await statusChannel.invokeMethod<String>(
              'saveToGallery',
              {
                'sourceUri': savedUri,
                'fileName': statusName,
                'mimeType': 'image/jpeg',
              },
            );
            expect(Uri.parse(statusUri!).pathSegments, contains('video'));
            expect(await statusCopy.readAsBytes(), bytes);
          }
        }
      }

      await expectLater(
        channel.invokeMethod<String>('saveToDownloads', {
          'sourcePath': '${directory.path}/$prefix-missing.mp4',
          'fileName': '$prefix-missing.mp4',
        }),
        throwsA(isA<PlatformException>()),
      );
    } finally {
      for (final file in files.reversed) {
        if (await file.exists()) await file.delete();
      }
    }
  }, skip: !Platform.isAndroid);
}
