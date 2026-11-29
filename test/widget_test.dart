import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lab_task1/main.dart';

void main() {
  testWidgets('Home page shows title and capture button', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const GeoCamApp());
    await tester.pumpAndSettle();

    expect(find.text('GeoCam'), findsOneWidget);
    expect(find.text('Capture & Tag'), findsOneWidget);
  });
}
