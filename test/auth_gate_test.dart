import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/main.dart';
import 'package:vid_downloader_app/welcome_screen.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('first launch opens the home page without a welcome screen', (
    tester,
  ) async {
    await tester.pumpWidget(const MyApp());
    await tester.pump();

    expect(find.byType(VidSaveHomePage), findsOneWidget);
    expect(find.byType(WelcomeScreen), findsNothing);
  });
}
