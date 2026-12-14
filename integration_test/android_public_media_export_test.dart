import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vidsave/public_downloads');

  testWidgets('exports video and audio without replacing the app copy', (
    tester,
  ) async {
    final directory = await getTemporaryDirectory();
    final prefix = 'vidsave_export_test_${DateTime.now().microsecondsSinceEpoch}';
    final bytes = Uint8List.fromList(List.generate(1024, (i) => i % 251));
    final files = <File>[];

    try {
      for (final (extension, folder, collection) in [
        ('mp4', 'Movies', 'video'),
        ('mp3', 'Music', 'audio'),
      ]) {
        final name = '$prefix.$extension';
        final source = File('${directory.path}/$name');
        final firstCopy = File('/storage/emulated/0/$folder/VidSave/$name');
        final secondCopy = File(
          '/storage/emulated/0/$folder/VidSave/${prefix}_1.$extension',
        );
        files.addAll([source, firstCopy, secondCopy]);
        await source.writeAsBytes(bytes);

        for (final copy in [firstCopy, secondCopy]) {
          final savedUri = await channel.invokeMethod<String>(
            'saveToDownloads',
            {'sourcePath': source.path, 'fileName': name},
          );
          expect(Uri.parse(savedUri!).pathSegments, contains(collection));
          expect(await copy.readAsBytes(), bytes);
          expect(await source.readAsBytes(), bytes);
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
