// Guards that swrly stays design-system neutral: nothing under `lib/` may
// import Material or Cupertino — neither the in-framework libraries
// (`package:flutter/material.dart`, deprecated in Flutter 3.50) nor their
// standalone successors (`package:material_ui`, `package:cupertino_ui`).
//
// A server-state cache has no reason to pick a design system for its users,
// and since the split `material_ui`'s widgets are different classes from the
// framework's: depending on either would be wrong for the apps on the other
// side of the migration and would raise every consumer's minimum Flutter
// version. `lib/` has never imported one; this keeps it that way (SPEC §12).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('lib/ imports no design-system library', () {
    final banned = RegExp(
      r'''^\s*(?:import|export)\s+['"]package:(?:flutter/(?:material|cupertino)\.dart|material_ui/|cupertino_ui/)''',
      multiLine: true,
    );

    final sources = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();
    expect(sources, isNotEmpty, reason: 'run from the package root');

    final offenders = <String>[
      for (final file in sources)
        for (final match in banned.allMatches(file.readAsStringSync()))
          '${file.path}: ${match.group(0)!.trim()}',
    ];

    expect(
      offenders,
      isEmpty,
      reason: 'lib/ must stay on package:flutter/widgets.dart and below.\n'
          'Offending imports:\n${offenders.join('\n')}',
    );
  });

  test('pubspec.yaml does not make a design system a runtime dependency', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final runtime = RegExp(r'^dependencies:\n((?:[ \t]+.*\n|\n)*)', multiLine: true)
        .firstMatch(pubspec)
        ?.group(1);
    expect(runtime, isNotNull, reason: 'pubspec.yaml has a dependencies block');
    expect(
      runtime,
      isNot(anyOf(contains('material_ui'), contains('cupertino_ui'))),
      reason: 'material_ui / cupertino_ui belong in dev_dependencies only — '
          'as a runtime dependency they would raise every consumer\'s minimum '
          'Flutter version.',
    );
  });
}
