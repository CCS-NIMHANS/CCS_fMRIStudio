import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

/// Separates entries in `assets/licenses/RUST_LICENSES.txt`; the same layout as
/// Flutter's own NOTICES file: package names, a blank line, then the text.
final String licenseEntrySeparator = '\n${'-' * 80}\n';

List<LicenseEntry> parseLicenseEntries(String raw) {
  final entries = <LicenseEntry>[];
  for (final block in raw.replaceAll('\r\n', '\n').split(licenseEntrySeparator)) {
    final trimmed = block.trim();
    final split = trimmed.indexOf('\n\n');
    if (split <= 0) continue;
    entries.add(
      LicenseEntryWithLineBreaks(
        trimmed.substring(0, split).split('\n').map((s) => s.trim()).toList(),
        trimmed.substring(split + 2),
      ),
    );
  }
  return entries;
}

bool _registered = false;

/// Adds the licences Flutter does not collect itself (Rust crates, the bundled
/// brain template and atlas, and the notes on downloaded components).
void registerThirdPartyLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() async* {
    const dir = 'assets/templates/tpl-MNI152NLin2009cAsym';
    const single = {
      'CCS fMRI Studio: third-party overview': 'THIRD_PARTY_NOTICES.md',
      'MNI152NLin2009cAsym template': '$dir/LICENSE',
      'Schaefer 2018 atlas (CBIG)': '$dir/LICENSE.Schaefer2018',
    };
    for (final e in single.entries) {
      yield LicenseEntryWithLineBreaks([e.key], await rootBundle.loadString(e.value));
    }
    yield* Stream.fromIterable(
      parseLicenseEntries(
        await rootBundle.loadString('assets/licenses/RUST_LICENSES.txt'),
      ),
    );
  });
}
