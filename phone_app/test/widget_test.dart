import 'package:chalo_display/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('DuetSpace home screen renders header, quality and touch options', (tester) async {
    await tester.pumpWidget(const ChaloDisplayApp());
    expect(find.text('DuetSpace'), findsOneWidget);
    expect(find.text('Laptops on Same WiFi'), findsOneWidget);
    expect(find.text('Smooth 60 FPS'), findsOneWidget);
    expect(find.text('Default Touch / Mouse Control'), findsOneWidget);
  });
}
