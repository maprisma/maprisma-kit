/// Linux installation metadata used to identify the running app and its manager.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../files/paths.dart' show xdgStateHome;
import 'models.dart';
import 'version.dart';

Map<String, dynamic>? _readObject(String path, int maxBytes) {
  try {
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) return null;
    final file = File(path).openSync();
    try {
      final bytes = file.readSync(maxBytes + 1);
      if (bytes.length > maxBytes) return null;
      final data = jsonDecode(utf8.decode(bytes));
      return data is Map<String, dynamic> ? data : null;
    } finally {
      file.closeSync();
    }
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

/// Reads Flutter's build metadata beside the Linux executable, including inside
/// an AppImage. A development run or an older bundle may have no manifest.
String readInstalledAppVersion({required String fallback, String? executable}) {
  if (!Platform.isLinux) return fallback;
  final dir = p.dirname(executable ?? Platform.resolvedExecutable);
  final data = _readObject(p.join(dir, 'data', 'flutter_assets', 'version.json'), 4096);
  final version = data?['version'];
  if (version is! String || SemVer.tryParse(version) == null) return fallback;
  return version.trim();
}

/// A local receipt must identify this executable. Never dispatch a system
/// package to Settings unless it is the supported maprisma-bin installation.
bool settingsManagesApp(UpdateApp app, String exe, InstallMode mode, Map<String, String> env) {
  if (mode != InstallMode.userTarball && mode != InstallMode.system) return false;
  final id = app.catalogId;
  final path = p.join(xdgStateHome(env), 'maprisma-settings', 'installed', '$id.json');
  final receipt = _readObject(path, 1024 * 1024);
  if (receipt == null || receipt['id'] != id || receipt['schema'] != 1) return false;
  if (mode == InstallMode.system) {
    final package = receipt['package'];
    if (id != 'maprisma' ||
        exe != '/usr/lib/maprisma/maprisma' ||
        package is! Map ||
        package['name'] != 'maprisma-bin') {
      return false;
    }
  }
  final paths = receipt['paths'];
  return paths is List && paths.any((entry) => entry is Map && entry['path'] == exe);
}
