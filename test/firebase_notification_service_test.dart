import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/firebase_notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('notification service can be created before Firebase is initialized', () {
    expect(() => FirebaseNotificationService.instance, returnsNormally);
  });
}
