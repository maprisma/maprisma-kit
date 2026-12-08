/// Atomic Linux AppImage self-replacement with TOCTOU-resistant staging,
/// streaming SHA-256 verification, open-fd re-verification, and pre/post inode checks.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../files/private_files.dart' show fileIdentity, fileOwnerUid;
import 'models.dart' show SignatureVerifier;
import 'network.dart' show constantTimeEqualsHex;

const _oRdwr = 2;
const _oCreat = 0x40;
const _oExcl = 0x80;
const _oCloexec = 0x80000;
const _eIntr = 4;
const _armAbis = {Abi.linuxArm, Abi.linuxArm64};
const _genericAbis = {Abi.linuxX64, Abi.linuxIA32, Abi.linuxRiscv64, Abi.linuxRiscv32};
final _oDirectory = _armAbis.contains(Abi.current()) ? 0x4000 : 0x10000;
final _oNofollow = _armAbis.contains(Abi.current()) ? 0x8000 : 0x20000;

/// Failure thrown when AppImage precondition checks, verification, or atomic swap fail.
final class UpdateSwapException implements Exception {
  UpdateSwapException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'UpdateSwapException($code): $message';
}

final class _SwapLibc {
  _SwapLibc._() {
    if (!Platform.isLinux) {
      throw UnsupportedError('AppImage atomic swap requires Linux.');
    }
    if (!_armAbis.contains(Abi.current()) && !_genericAbis.contains(Abi.current())) {
      throw UnsupportedError('AppImage atomic swap: unsupported Linux ABI ${Abi.current()}.');
    }
    _lib = DynamicLibrary.open('libc.so.6');
    malloc = _lib.lookupFunction<Pointer<Void> Function(IntPtr), Pointer<Void> Function(int)>('malloc');
    free = _lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('free');
    open = _lib.lookupFunction<
      Int32 Function(Pointer<Uint8>, Int32, VarArgs<(Uint32,)>),
      int Function(Pointer<Uint8>, int, int)
    >('open');
    openAt = _lib.lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>, Int32, VarArgs<(Uint32,)>),
      int Function(int, Pointer<Uint8>, int, int)
    >('openat');
    unlinkAt = _lib.lookupFunction<Int32 Function(Int32, Pointer<Uint8>, Int32), int Function(int, Pointer<Uint8>, int)>(
      'unlinkat',
    );
    renameAt = _lib.lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>, Int32, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint8>)
    >('renameat');
    read = _lib.lookupFunction<IntPtr Function(Int32, Pointer<Uint8>, IntPtr), int Function(int, Pointer<Uint8>, int)>(
      'read',
    );
    write = _lib
        .lookupFunction<IntPtr Function(Int32, Pointer<Uint8>, IntPtr), int Function(int, Pointer<Uint8>, int)>('write');
    close = _lib.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
    fsync = _lib.lookupFunction<Int32 Function(Int32), int Function(int)>('fsync');
    fchmod = _lib.lookupFunction<Int32 Function(Int32, Uint32), int Function(int, int)>('fchmod');
    lseek = _lib.lookupFunction<Int64 Function(Int32, Int64, Int32), int Function(int, int, int)>('lseek');
    geteuid = _lib.lookupFunction<Uint32 Function(), int Function()>('geteuid');
    errnoLocation = _lib.lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>('__errno_location');
    strerror = _lib.lookupFunction<Pointer<Uint8> Function(Int32), Pointer<Uint8> Function(int)>('strerror');
  }

  static final _SwapLibc instance = _SwapLibc._();

  late final DynamicLibrary _lib;
  late final Pointer<Void> Function(int) malloc;
  late final void Function(Pointer<Void>) free;
  late final int Function(Pointer<Uint8>, int, int) open;
  late final int Function(int, Pointer<Uint8>, int, int) openAt;
  late final int Function(int, Pointer<Uint8>, int) unlinkAt;
  late final int Function(int, Pointer<Uint8>, int, Pointer<Uint8>) renameAt;
  late final int Function(int, Pointer<Uint8>, int) read;
  late final int Function(int, Pointer<Uint8>, int) write;
  late final int Function(int) close;
  late final int Function(int) fsync;
  late final int Function(int, int) fchmod;
  late final int Function(int, int, int) lseek;
  late final int Function() geteuid;
  late final Pointer<Int32> Function() errnoLocation;
  late final Pointer<Uint8> Function(int) strerror;
}

Pointer<Uint8> _alloc(int bytes) {
  final ptr = _SwapLibc.instance.malloc(bytes).cast<Uint8>();
  if (ptr.address == 0) throw StateError('Out of memory allocating swap buffer');
  return ptr;
}

Pointer<Uint8> _cstr(String text) {
  final bytes = utf8.encode(text);
  if (bytes.contains(0)) throw ArgumentError('Path contains NUL byte');
  final ptr = _alloc(bytes.length + 1);
  ptr.asTypedList(bytes.length + 1)
    ..setAll(0, bytes)
    ..[bytes.length] = 0;
  return ptr;
}

String _errText() {
  final libc = _SwapLibc.instance;
  final code = libc.errnoLocation().value;
  final ptr = libc.strerror(code);
  var len = 0;
  while (ptr[len] != 0) {
    len++;
  }
  return '${utf8.decode(ptr.asTypedList(len), allowMalformed: true)} (errno $code)';
}

final _rng = Random.secure();

String _randomTag() {
  const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
  return List.generate(8, (_) => alphabet[_rng.nextInt(alphabet.length)]).join();
}

final class _DigestCollector implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Atomically replaces [appImagePath] with bytes streamed from [streamBody], enforcing:
/// 1. `$APPIMAGE` is absolute, canonical, a regular file owned by `euid`, single-linked, not a symlink.
/// 2. Parent directory is owned by `euid`, not group/world-writable, not sticky, and not `/tmp`.
/// 3. Staging file `.<name>.update-XXXXXX` is created in the **same directory** (`O_CREAT|O_EXCL|O_NOFOLLOW`, `0600`).
/// 4. SHA-256 is computed while streaming and verified in constant time against [expectedSha256].
/// 5. `fsync(tmpFd)` -> `fchmod(tmpFd, 0755)` -> SHA-256 is **re-verified from the open fd** (zero TOCTOU).
/// 6. Optional [verifySignature] hook (no-op in v1, ready for v1.1 ed25519).
/// 7. Target `dev`/`ino` is re-verified via `statx(dirFd, name, AT_SYMLINK_NOFOLLOW)` right before `renameat`.
/// 8. `renameat(dirFd, tmp, dirFd, name)` -> `fsync(dirFd)`.
///
/// On any failure before `renameat`, the staged file is unlinked and [appImagePath] is untouched.
Future<void> atomicSwapAppImage({
  required String appImagePath,
  required String expectedSha256,
  required Future<void> Function(void Function(List<int> chunk) writeChunk) streamBody,
  void Function()? onVerifying,
  void Function()? onInstalling,
  SignatureVerifier? verifySignature,
  String? signature,
  int? euid,
  void Function()? debugBeforeSwapHook,
}) async {
  if (appImagePath.isEmpty || !appImagePath.startsWith('/') || appImagePath.contains('\x00')) {
    throw UpdateSwapException('invalid_target', 'AppImage path must be absolute');
  }
  final expectedNorm = expectedSha256.trim().toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedNorm)) {
    throw UpdateSwapException('missing_checksum', 'Missing or invalid expected SHA-256');
  }

  String canonicalTarget;
  try {
    canonicalTarget = File(appImagePath).resolveSymbolicLinksSync();
  } on Object {
    throw UpdateSwapException('invalid_target', 'Cannot resolve AppImage path');
  }
  if (canonicalTarget != appImagePath) {
    throw UpdateSwapException('symlink_target', 'Refusing to replace non-canonical or symlink AppImage');
  }

  final dirPath = p.dirname(appImagePath);
  final baseName = p.basename(appImagePath);
  if (baseName.isEmpty || baseName == '.' || baseName == '..' || baseName.contains('/')) {
    throw UpdateSwapException('invalid_target', 'Invalid AppImage filename');
  }
  String canonicalDir;
  try {
    canonicalDir = Directory(dirPath).resolveSymbolicLinksSync();
  } on Object {
    throw UpdateSwapException('invalid_dir', 'Cannot resolve AppImage parent directory');
  }
  if (dirPath == '/tmp' || canonicalDir == '/tmp') {
    throw UpdateSwapException('unsafe_dir', 'Refusing to update an AppImage in /tmp');
  }

  final libc = _SwapLibc.instance;
  final uid = euid ?? libc.geteuid();

  // Open parent directory without following symlinks and verify ownership/permissions on the fd.
  final cDir = _cstr(dirPath);
  int dirFd;
  try {
    dirFd = libc.open(cDir, _oDirectory | _oNofollow | _oCloexec, 0);
  } finally {
    libc.free(cDir.cast());
  }
  if (dirFd < 0) {
    throw UpdateSwapException('invalid_dir', 'Cannot open AppImage directory: ${_errText()}');
  }

  var tmpFd = -1;
  String? tmpName;
  var swapped = false;

  try {
    final dirInfo = fileIdentity('', fd: dirFd);
    if (dirInfo == null ||
        dirInfo.mode & 0xf000 != 0x4000 ||
        dirInfo.uid != uid ||
        dirInfo.mode & 0x12 != 0 ||
        dirInfo.mode & 0x200 != 0) {
      throw UpdateSwapException('unsafe_dir', 'Parent directory fails ownership or permission checks');
    }

    // Snapshot target file identity relative to dirFd (never following symlinks).
    final preTarget = fileIdentity(baseName, fd: dirFd, noFollow: true);
    if (preTarget == null ||
        preTarget.mode & 0xf000 != 0x8000 ||
        preTarget.uid != uid ||
        preTarget.links != 1) {
      throw UpdateSwapException('unsafe_target', 'AppImage target is not an owned single-linked regular file');
    }

    // Create exclusive 0600 staging file in the SAME directory (prevents EXDEV).
    for (var attempt = 0; attempt < 8; attempt++) {
      final candidate = '.$baseName.update-$pid-${_randomTag()}';
      final cCandidate = _cstr(candidate);
      try {
        tmpFd = libc.openAt(dirFd, cCandidate, _oRdwr | _oCreat | _oExcl | _oNofollow | _oCloexec, 0x180);
      } finally {
        libc.free(cCandidate.cast());
      }
      if (tmpFd >= 0) {
        tmpName = candidate;
        break;
      }
    }
    if (tmpFd < 0 || tmpName == null) {
      throw UpdateSwapException('stage_create_failed', 'Cannot create staging file: ${_errText()}');
    }

    // Stream body directly into tmpFd while computing SHA-256.
    final streamCollector = _DigestCollector();
    final streamHasher = sha256.startChunkedConversion(streamCollector);

    void writeChunk(List<int> chunk) {
      if (chunk.isEmpty) return;
      streamHasher.add(chunk);
      final buf = _alloc(chunk.length);
      try {
        buf.asTypedList(chunk.length).setAll(0, chunk);
        var offset = 0;
        while (offset < chunk.length) {
          final written = libc.write(tmpFd, buf + offset, chunk.length - offset);
          if (written < 0) {
            if (libc.errnoLocation().value == _eIntr) continue;
            throw UpdateSwapException('write_failed', 'Failed writing staged AppImage: ${_errText()}');
          }
          if (written == 0) {
            throw UpdateSwapException('write_failed', 'Failed writing staged AppImage: zero-byte write');
          }
          offset += written;
        }
      } finally {
        libc.free(buf.cast());
      }
    }

    await streamBody(writeChunk);
    streamHasher.close();

    onVerifying?.call();
    final streamedHex = streamCollector.value?.toString() ?? '';
    if (!constantTimeEqualsHex(streamedHex, expectedNorm)) {
      throw UpdateSwapException('checksum_mismatch', 'Downloaded AppImage failed SHA-256 verification');
    }

    // Preserve the user's original permission bits while ensuring owner-executable (0o100).
    final targetMode = (preTarget.mode & 0x1ff) | 0x40;
    // Offload fsync + fchmod + open-fd SHA-256 readback to a worker isolate so large AppImages
    // never block the UI isolate (no re-open, zero TOCTOU; fd stays open until finally).
    final rehashHex = await _fsyncChmodAndHashOffIsolate(tmpFd, targetMode);
    if (!constantTimeEqualsHex(rehashHex, expectedNorm)) {
      throw UpdateSwapException('checksum_mismatch', 'Staged AppImage failed post-fsync SHA-256 re-verification');
    }

    // Optional v1.1 signature verification hook (receives ASCII digest manifest bytes).
    if (verifySignature != null) {
      final payload = Uint8List.fromList(utf8.encode('$expectedNorm  $baseName\n'));
      final sigOk = await verifySignature(payload, signature);
      if (!sigOk) {
        throw UpdateSwapException('signature_invalid', 'AppImage signature verification failed');
      }
    }

    onInstalling?.call();
    assert(() {
      debugBeforeSwapHook?.call();
      return true;
    }());

    // Re-check target identity right before renameat; abort if someone swapped it concurrently.
    final postTarget = fileIdentity(baseName, fd: dirFd, noFollow: true);
    if (postTarget == null ||
        postTarget.mode & 0xf000 != 0x8000 ||
        postTarget.uid != uid ||
        postTarget.links != 1 ||
        postTarget.device != preTarget.device ||
        postTarget.inode != preTarget.inode) {
      throw UpdateSwapException('target_changed', 'Target AppImage changed during update; aborting swap');
    }

    // Atomic rename over the running AppImage (avoids ETXTBSY; running mount keeps old inode).
    final cFrom = _cstr(tmpName);
    final cTo = _cstr(baseName);
    try {
      if (libc.renameAt(dirFd, cFrom, dirFd, cTo) != 0) {
        throw UpdateSwapException('rename_failed', 'Failed to install new AppImage: ${_errText()}');
      }
    } finally {
      libc.free(cFrom.cast());
      libc.free(cTo.cast());
    }
    swapped = true;

    // Persist directory entry update off the UI isolate.
    await _fsyncDirOffIsolate(dirFd);
  } finally {
    if (tmpFd >= 0) libc.close(tmpFd);
    if (!swapped && tmpName != null) {
      final cTmp = _cstr(tmpName);
      try {
        libc.unlinkAt(dirFd, cTmp, 0);
      } finally {
        libc.free(cTmp.cast());
      }
    }
    libc.close(dirFd);
  }
}

Future<String> _fsyncChmodAndHashOffIsolate(int fd, int targetMode) =>
    Isolate.run(() => _fsyncChmodAndHashFd(fd, targetMode));

Future<void> _fsyncDirOffIsolate(int fd) => Isolate.run(() => _fsyncDirFd(fd));

void _fsyncDirFd(int fd) {
  _SwapLibc.instance.fsync(fd);
}

String _fsyncChmodAndHashFd(int fd, int targetMode) {
  final libc = _SwapLibc.instance;
  if (libc.fsync(fd) != 0) {
    throw UpdateSwapException('fsync_failed', 'Failed to sync staged AppImage: ${_errText()}');
  }
  if (libc.fchmod(fd, targetMode) != 0) {
    throw UpdateSwapException('chmod_failed', 'Failed to mark staged AppImage executable: ${_errText()}');
  }
  return _hashOpenFd(fd);
}

String _hashOpenFd(int fd) {
  final libc = _SwapLibc.instance;
  if (libc.lseek(fd, 0, 0) < 0) {
    throw UpdateSwapException('verify_failed', 'Cannot rewind staged AppImage: ${_errText()}');
  }
  const chunkSize = 64 * 1024;
  final buf = _alloc(chunkSize);
  final fullView = buf.asTypedList(chunkSize);
  final collector = _DigestCollector();
  final hasher = sha256.startChunkedConversion(collector);
  try {
    while (true) {
      final n = libc.read(fd, buf, chunkSize);
      if (n < 0) {
        if (libc.errnoLocation().value == _eIntr) continue;
        throw UpdateSwapException('verify_failed', 'Failed reading staged AppImage: ${_errText()}');
      }
      if (n == 0) break;
      // HashSink.add copies synchronously into its internal 64-byte block buffer,
      // so passing a zero-copy view avoids per-chunk Uint8List.fromList allocations.
      hasher.add(n == chunkSize ? fullView : Uint8List.sublistView(fullView, 0, n));
    }
  } finally {
    libc.free(buf.cast());
  }
  hasher.close();
  return collector.value?.toString() ?? '';
}

final _genericStaleStagingPattern = RegExp(r'^\..+\.update-\d+-[a-z0-9]{8}$');

/// Removes stale `.<basename>.update-<pid>-<8 alnum>` staging files in [dirPath] older than [maxAge].
///
/// When [appImageBaseName] is provided, restricts matching strictly to
/// `.<appImageBaseName>.update-<pid>-<8 alnum>` so unrelated dotfiles are never touched.
/// Only unlinks owned single-linked regular files (never follows symlinks).
int cleanupStaleAppImageStaging(
  String dirPath, {
  String? appImageBaseName,
  Duration maxAge = const Duration(days: 1),
  DateTime Function()? clock,
  int? euid,
}) {
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return 0;
  final now = (clock ?? DateTime.now)().toUtc();
  final uid = euid ?? fileOwnerUid;
  final pattern = (appImageBaseName != null && appImageBaseName.isNotEmpty)
      ? RegExp('^\\.${RegExp.escape(appImageBaseName)}\\.update-\\d+-[a-z0-9]{8}\$')
      : _genericStaleStagingPattern;
  var removed = 0;

  try {
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!pattern.hasMatch(name)) continue;
      final info = fileIdentity(entity.path, noFollow: true);
      if (info == null || info.mode & 0xf000 != 0x8000 || info.uid != uid || info.links != 1) {
        continue;
      }
      final modified = entity.statSync().modified.toUtc();
      if (now.difference(modified) >= maxAge) {
        try {
          entity.deleteSync();
          removed++;
        } on FileSystemException {
          // already removed
        }
      }
    }
  } on FileSystemException {
    // non-fatal cleanup failure
  }
  return removed;
}
