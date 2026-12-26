import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The weights google_fonts offers for each family, as `Name` and file suffix.
const _families = {
  'archivo': ('Archivo', [100, 200, 300, 400, 500, 600, 700, 800, 900]),
  'bigShoulders': ('BigShoulders', [100, 200, 300, 400, 500, 600, 700, 800, 900]),
  'dmMono': ('DMMono', [300, 400, 500]),
  'jetBrainsMono': ('JetBrainsMono', [100, 200, 300, 400, 500, 600, 700, 800]),
};
const _suffix = {
  100: 'Thin',
  200: 'ExtraLight',
  300: 'Light',
  400: 'Regular',
  500: 'Medium',
  600: 'SemiBold',
  700: 'Bold',
  800: 'ExtraBold',
  900: 'Black',
};

/// Every font file the source asks google_fonts for.
Set<String> _filesInUse() {
  final files = <String>{};
  final sources = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'));
  for (final source in sources) {
    final code = source.readAsStringSync();
    for (final call in RegExp(r'GoogleFonts\.(\w+)\(').allMatches(code)) {
      final (name, weights) = _families[call[1]] ??
          (throw TestFailure('${call[1]} in ${source.path} is a new font: '
              'bundle it, with its licence, and add it here'));
      var depth = 1;
      var end = call.end;
      while (depth > 0) {
        depth += switch (code[end++]) { '(' => 1, ')' => -1, _ => 0 };
      }
      final arguments = code.substring(call.end, end);
      final asked = [
        for (final w in RegExp(r'FontWeight\.w(\d+)').allMatches(arguments))
          int.parse(w[1]!),
      ];
      for (final weight in asked.isEmpty ? [400] : asked) {
        // google_fonts takes the nearest weight the family has.
        final nearest = weights.reduce((a, b) =>
            (b - weight).abs() < (a - weight).abs() ? b : a);
        files.add('$name-${_suffix[nearest]}.ttf');
      }
    }
  }
  return files;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every font weight in use is bundled, and nothing more', () async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final bundled = {
      for (final asset in manifest.listAssets())
        if (asset.startsWith('assets/google_fonts/') && asset.endsWith('.ttf'))
          asset.split('/').last,
    };

    expect(bundled, _filesInUse());
  });

  test('each comes with its licence', () async {
    for (final (name, _) in _families.values) {
      final text =
          await rootBundle.loadString('assets/google_fonts/$name-OFL.txt');
      expect(text, contains('SIL Open Font License'));
    }
  });
}
