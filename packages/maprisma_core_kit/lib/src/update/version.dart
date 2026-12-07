/// Strict semver parser and comparison for release version gating.
library;

final _semverPattern = RegExp(
  r'^[vV]?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+([0-9A-Za-z.-]+))?$',
);

/// Strict semantic version (`v?MAJOR.MINOR.PATCH(-pre)?(+build)?`).
final class SemVer implements Comparable<SemVer> {
  const SemVer(
    this.major,
    this.minor,
    this.patch, {
    this.preRelease,
    this.buildMetadata,
  });

  final int major;
  final int minor;
  final int patch;
  final String? preRelease;
  final String? buildMetadata;

  bool get isPreRelease => preRelease != null && preRelease!.isNotEmpty;

  /// Canonical `MAJOR.MINOR.PATCH` string (without leading `v`, pre-release, or build).
  String get coreString => '$major.$minor.$patch';

  /// Canonical semver string preserving pre-release when present.
  String get normalized => isPreRelease ? '$major.$minor.$patch-$preRelease' : coreString;

  /// Parses [raw] strictly, returning `null` for non-semver strings or leading-zero numbers.
  static SemVer? tryParse(String raw) {
    final trimmed = raw.trim();
    final match = _semverPattern.firstMatch(trimmed);
    if (match == null) return null;
    final majStr = match.group(1)!;
    final minStr = match.group(2)!;
    final patStr = match.group(3)!;
    if ((majStr.length > 1 && majStr.startsWith('0')) ||
        (minStr.length > 1 && minStr.startsWith('0')) ||
        (patStr.length > 1 && patStr.startsWith('0'))) {
      return null;
    }
    final major = int.tryParse(majStr);
    final minor = int.tryParse(minStr);
    final patch = int.tryParse(patStr);
    if (major == null || minor == null || patch == null) return null;

    final pre = match.group(4);
    if (pre != null) {
      final ids = pre.split('.');
      if (ids.any((id) => id.isEmpty)) return null;
    }
    final build = match.group(5);
    if (build != null) {
      final ids = build.split('.');
      if (ids.any((id) => id.isEmpty)) return null;
    }

    return SemVer(major, minor, patch, preRelease: pre, buildMetadata: build);
  }

  @override
  int compareTo(SemVer other) {
    final maj = major.compareTo(other.major);
    if (maj != 0) return maj;
    final min = minor.compareTo(other.minor);
    if (min != 0) return min;
    final pat = patch.compareTo(other.patch);
    if (pat != 0) return pat;

    if (!isPreRelease && !other.isPreRelease) return 0;
    if (!isPreRelease && other.isPreRelease) return 1;
    if (isPreRelease && !other.isPreRelease) return -1;

    final aParts = preRelease!.split('.');
    final bParts = other.preRelease!.split('.');
    final len = aParts.length < bParts.length ? aParts.length : bParts.length;
    for (var i = 0; i < len; i++) {
      final a = aParts[i];
      final b = bParts[i];
      if (a == b) continue;
      final aNum = int.tryParse(a);
      final bNum = int.tryParse(b);
      if (aNum != null && bNum != null) return aNum.compareTo(bNum);
      if (aNum != null) return -1;
      if (bNum != null) return 1;
      return a.compareTo(b);
    }
    return aParts.length.compareTo(bParts.length);
  }

  @override
  bool operator ==(Object other) =>
      other is SemVer &&
      other.major == major &&
      other.minor == minor &&
      other.patch == patch &&
      other.preRelease == preRelease;

  @override
  int get hashCode => Object.hash(major, minor, patch, preRelease);

  @override
  String toString() => normalized;
}

/// Whether [version] marks a local development build (`-dev` or `+dirty`).
bool isDevVersionString(String version) {
  final lower = version.trim().toLowerCase();
  if (lower.endsWith('-dev') || lower.contains('-dev.') || lower.contains('-dev+')) return true;
  if (lower.endsWith('+dirty') || lower.contains('+dirty.') || lower.contains('.dirty')) return true;
  return false;
}

/// Returns `true` iff [candidate] is a valid **stable** semver strictly newer than [current].
///
/// Pre-releases are never offered, and downgrades are never offered.
bool isNewerStableVersion(String candidate, String current) {
  final next = SemVer.tryParse(candidate);
  if (next == null || next.isPreRelease) return false;
  final cur = SemVer.tryParse(current);
  if (cur == null) return false;
  return next.compareTo(cur) > 0;
}
