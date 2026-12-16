// Guards that swrly_hooks stays design-system neutral: nothing under `lib/`
// (nor the single-file `example/`, which is analysed with the package's own
// dependencies) may import Material or Cupertino — neither the in-framework
// libraries (`package:flutter/material.dart`, deprecated in Flutter 3.50) nor
// their standalone successors (`package:material_ui`, `package:cupertino_ui`).
//
// A hooks binding for a cache has no reason to pick a design system for its
// users, and since the split `material_ui`'s widgets are different classes
// from the framework's: depending on either would be wrong for the apps on
// the other side of the migration and would raise every consumer's minimum
// Flutter version.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('lib/ and example/ import no design-system library', () {
    final sources = [
      for (final dir in ['lib', 'example'])
        ...Directory(dir)
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart')),
    ];
    expect(sources, isNotEmpty, reason: 'run from the package root');

    final offenders = [
      for (final file in sources)
        ...designSystemImports(file.path, file.readAsStringSync()),
    ];
    expect(
      offenders,
      isEmpty,
      reason: 'lib/ and example/ must stay on the widgets layer and below.\n'
          'Offending imports:\n${offenders.join('\n')}',
    );
  });

  test('pubspec.yaml does not make a design system a runtime dependency', () {
    final deps = runtimeDependencies(File('pubspec.yaml').readAsStringSync());
    expect(deps, contains('flutter'),
        reason: 'precondition: the dependencies block was found');
    expect(
      deps.intersection({'material_ui', 'cupertino_ui'}),
      isEmpty,
      reason: 'material_ui / cupertino_ui belong in dev_dependencies only — as '
          "a runtime dependency they would raise every consumer's minimum "
          'Flutter version and pull a design system into headless apps.',
    );
  });

  group('the guard itself', () {
    // These pin the cases a looser check let through, so a later "simplify"
    // can't quietly reopen them.
    test('catches every way of reaching a design system', () {
      for (final line in [
        "import 'package:flutter/material.dart';",
        "export 'package:flutter/cupertino.dart' show CupertinoIcons;",
        "import 'package:flutter/src/material/colors.dart';",
        "import 'package:material_ui/material_ui.dart' as m;",
        "import 'stub.dart' if (dart.library.ui) 'package:cupertino_ui/cupertino_ui.dart';",
        "import 'stub.dart'\n    if (dart.library.ui) 'package:flutter/material.dart';",
        "import\n    'package:material_ui/material_ui.dart';",
      ]) {
        expect(designSystemImports('x', line), hasLength(1), reason: line);
      }
      expect(designSystemImports('x', "// import 'package:flutter/material.dart';"),
          isEmpty);
    });

    test('reads the dependencies block the way pub does', () {
      const pubspec = 'name: x\r\n'
          'dependencies:\r\n'
          '  flutter:\r\n'
          '    sdk: flutter\r\n'
          '# a comment at column 0 does not end the block\r\n'
          '  # nor does an indented one mentioning material_ui\r\n'
          '  material_ui: ^1.4.0 # trailing comment\r\n'
          'dev_dependencies:\r\n'
          '  cupertino_ui: ^1.0.0\r\n'
          'dependency_overrides:\r\n'
          '  last_one: any';
      expect(runtimeDependencies(pubspec), {'flutter', 'sdk', 'material_ui'});
      expect(runtimeDependencies('dependencies:\n  material_ui: any'),
          {'material_ui'},
          reason: 'a last line with no newline still counts');
    });
  });
}

/// A string literal naming a design-system library, anywhere in a directive —
/// a plain import, an export, or the target of a conditional import
/// (`import 'a.dart' if (dart.library.ui) 'package:flutter/material.dart';`).
/// `flutter/src/material/…` too: a deep import reaches the same library.
final _designSystemUri = RegExp(
  r"""['"]package:(?:flutter/(?:material|cupertino)\.dart|flutter/src/(?:material|cupertino)/|material_ui/|cupertino_ui/)""",
);

/// Import/export directives in [source] that name a design-system library.
/// Works on whole directives, up to their `;`, so one split across lines —
/// a long `show` list, a conditional import's `if (…)` on the next line — is
/// read as one. Comment lines are dropped first so prose about these libraries
/// is not flagged.
List<String> designSystemImports(String path, String source) {
  final code = source
      .split(RegExp(r'\r?\n'))
      .where((line) => !line.trimLeft().startsWith('//'))
      .join('\n');
  return [
    for (final directive
        in RegExp(r'^\s*(?:import|export)\b[^;]*;', multiLine: true)
            .allMatches(code))
      if (_designSystemUri.hasMatch(directive.group(0)!))
        '$path: ${directive.group(0)!.trim().replaceAll(RegExp(r'\s+'), ' ')}',
  ];
}

/// The keys declared in pubspec's top-level `dependencies:` block. Reads line
/// by line rather than with one regex: the block ends at the next top-level
/// key, comment lines (at any indent) don't end it, a last line without a
/// newline still counts, and a key named in a comment is not a dependency.
Set<String> runtimeDependencies(String pubspec) {
  final keys = <String>{};
  var inBlock = false;
  for (final raw in pubspec.split(RegExp(r'\r?\n'))) {
    final line = raw.replaceFirst(RegExp(r'\s+#.*$|^#.*$'), '');
    if (line.trim().isEmpty) continue;
    if (!line.startsWith(RegExp(r'[ \t]'))) {
      inBlock = line.trimRight() == 'dependencies:';
      continue;
    }
    final key = RegExp(r'^[ \t]+([A-Za-z_][\w]*)\s*:').firstMatch(line);
    if (inBlock && key != null) keys.add(key.group(1)!);
  }
  return keys;
}
