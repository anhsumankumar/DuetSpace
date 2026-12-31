import 'package:chalo_display/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('ChaloDisplay home screen renders header and quality options', (tester) async {
    await tester.pumpWidget(const ChaloDisplayApp());
    expect(find.text('ChaloDisplay'), findsOneWidget);
    expect(find.text('Laptops on Same WiFi'), findsOneWidget);
    expect(find.text('Smooth 60 FPS'), findsOneWidget);
  });
}
