import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:vid_downloader_app/services/app_update_service.dart';
import 'package:vid_downloader_app/services/update_dialog.dart';

void main() {
  testWidgets(
    'flexible update closes only the update dialog after downloading',
    (tester) async {
      final updateResult = AppUpdateCheckResult(
        hasUpdate: true,
        isMandatory: false,
        currentVersion: '1.0.0',
        currentBuildNumber: 1,
        latestVersion: '1.1.0',
        storeUrl: 'https://play.google.com/store/apps/details?id=test',
        playStoreUpdateInfo: AppUpdateInfo(
          updateAvailability: UpdateAvailability.updateAvailable,
          immediateUpdateAllowed: false,
          immediateAllowedPreconditions: const [],
          flexibleUpdateAllowed: true,
          flexibleAllowedPreconditions: const [],
          availableVersionCode: 2,
          installStatus: InstallStatus.unknown,
          packageName: 'test',
          clientVersionStalenessDays: null,
          updatePriority: 0,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  UpdateDialog.show(
                    context,
                    updateResult: updateResult,
                    flexibleUpdateStarter: ({onDownloaded}) async {
                      onDownloaded?.call();
                    },
                  );
                },
                child: const Text('Open update'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open update'));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Google Play'de Güncelle"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('Open update'), findsOneWidget);
      expect(find.text('Yeni Sürüm Yayında! 🚀'), findsNothing);
      expect(
        find.text('Güncelleme indirildi! Yüklemeyi tamamlamak için dokunun.'),
        findsOneWidget,
      );
    },
  );
}
