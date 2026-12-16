import 'package:flutter/widgets.dart';
import 'package:swrly/swrly.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:example/main.dart';

void main() {
  testWidgets('ExampleApp builds, and survives every request failing',
      (tester) async {
    // flutter_test answers all HTTP with 400, so this also drives the home
    // screen through retry into its error state — at the default 800x600
    // surface, where that error view once overflowed.
    await tester.pumpWidget(const ExampleApp());
    expect(find.text('swrly + dio'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    QueryClient.instance.clear();
  });
}
