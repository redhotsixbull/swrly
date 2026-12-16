// Runs `example/main.dart` — the file pub.dev shows on the package's Example
// tab. An example that only has to compile can quietly stop working; this
// one has to load, write, and show the write.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swrly/swrly.dart';

import '../example/main.dart' as example;

void main() {
  testWidgets('example/main.dart loads the list, adds to it, and refetches',
      (tester) async {
    await tester.pumpWidget(const example.ExampleApp());
    expect(find.text('Loading…'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('• Read the swrly README'), findsOneWidget);
    expect(find.text('• Try swrly_hooks'), findsNothing);

    await tester.tap(find.text('+ Add a todo'));
    await tester.pump();
    expect(find.text('Saving…'), findsOneWidget);

    // The write lands, the query is invalidated, the refetch returns.
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.text('+ Add a todo'), findsOneWidget);
    expect(find.text('• Try swrly_hooks'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // The example uses the global client; unmount and drop its cache so no
    // garbage-collection timer outlives the test.
    await tester.pumpWidget(const SizedBox.shrink());
    QueryClient.instance.clear();
  });
}
