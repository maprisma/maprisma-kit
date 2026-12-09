/// Linux `NETLINK_SOCK_DIAG` port ownership checks and process-group signalling via `dart:ffi`
/// (`libc.so.6`, no `package:ffi` dependency). Fails closed on non-Linux or non-glibc systems.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

/// UIDs up to this value count as system services (e.g. `ollama` system user).
/// Note: root-owned port forwarders (such as `docker-proxy`) also run with UID 0.
const systemUidMax = 999;

const _netlinkDeadline = Duration(seconds: 2);
const _netlinkMaxSockets = 200000;

final class _NetlinkLibc {
  _NetlinkLibc._(this._lib) {
    calloc = _lib.lookupFunction<Pointer<Uint8> Function(IntPtr, IntPtr), Pointer<Uint8> Function(int, int)>('calloc');
    free = _lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('free');
    getuid = _lib.lookupFunction<Uint32 Function(), int Function()>('getuid');
    socket = _lib.lookupFunction<Int Function(Int, Int, Int), int Function(int, int, int)>('socket');
    close = _lib.lookupFunction<Int Function(Int), int Function(int)>('close');
    sendto = _lib.lookupFunction<
      IntPtr Function(Int, Pointer<Uint8>, Size, Int, Pointer<Uint8>, Uint32),
      int Function(int, Pointer<Uint8>, int, int, Pointer<Uint8>, int)
    >('sendto');
    recv = _lib.lookupFunction<
      IntPtr Function(Int, Pointer<Uint8>, Size, Int),
      int Function(int, Pointer<Uint8>, int, int)
    >('recv');
    setsockopt = _lib.lookupFunction<
      Int Function(Int, Int, Int, Pointer<Uint8>, Uint32),
      int Function(int, int, int, Pointer<Uint8>, int)
    >('setsockopt');
    kill = _lib.lookupFunction<Int Function(Int, Int), int Function(int, int)>('kill');
  }

  static final _NetlinkLibc? instance = _tryOpen();

  static _NetlinkLibc? _tryOpen() {
    if (!Platform.isLinux) return null;
    try {
      return _NetlinkLibc._(DynamicLibrary.open('libc.so.6'));
    } on Object {
      return null;
    }
  }

  final DynamicLibrary _lib;
  late final Pointer<Uint8> Function(int count, int size) calloc;
  late final void Function(Pointer<Void> ptr) free;
  late final int Function() getuid;
  late final int Function(int domain, int type, int protocol) socket;
  late final int Function(int fd) close;
  late final int Function(int fd, Pointer<Uint8> buf, int len, int flags, Pointer<Uint8> addr, int addrlen) sendto;
  late final int Function(int fd, Pointer<Uint8> buf, int len, int flags) recv;
  late final int Function(int fd, int level, int optname, Pointer<Uint8> optval, int optlen) setsockopt;
  late final int Function(int pid, int sig) kill;
}

/// Sends [signal] (default `SIGKILL` = 9) to the process group of [pid] (`kill(-pid, signal)`).
/// Returns 0 on success, or -1 on error / non-Linux / missing libc.
int killProcessGroup(int pid, [int signal = 9]) {
  if (pid <= 0) return -1;
  final c = _NetlinkLibc.instance;
  if (c == null) return -1;
  return c.kill(-pid, signal);
}

/// Current process real UID on Linux (`getuid(2)`), or `null` when unavailable.
int? currentUid() => _NetlinkLibc.instance?.getuid();

/// `(family, ownerUid)` of every listening TCP socket on [port], IPv4 and IPv6, from the Linux
/// kernel (`NETLINK_SOCK_DIAG`, as `ss`).
///
/// Only a dump the kernel ended cleanly (`NLMSG_DONE` with error 0 and no `NLM_F_DUMP_INTR`)
/// counts; anything else returns `null` (fail closed).
List<(int, int)>? netlinkListeners(int port) {
  if (port <= 0 || port >= 65536) return null;
  final c = _NetlinkLibc.instance;
  if (c == null) return null;
  final fd = c.socket(16 /* AF_NETLINK */, 2 /* SOCK_DGRAM */ | 0x80000 /* CLOEXEC */, 4 /* SOCK_DIAG */);
  if (fd < 0) return null;
  final buffer = c.calloc(65536, 1);
  final addr = c.calloc(12, 1);
  final tv = c.calloc(16, 1);
  if (buffer == nullptr || addr == nullptr || tv == nullptr) {
    if (buffer != nullptr) c.free(buffer.cast());
    if (addr != nullptr) c.free(addr.cast());
    if (tv != nullptr) c.free(tv.cast());
    c.close(fd);
    return null;
  }
  try {
    ByteData.sublistView(addr.asTypedList(12)).setUint16(0, 16, Endian.host); // nl_family
    final deadline = DateTime.now().add(_netlinkDeadline);
    final found = <(int, int)>[];
    var seq = 0;
    for (final family in const [2 /* AF_INET */, 10 /* AF_INET6 */]) {
      seq++;
      // nlmsghdr (16) + inet_diag_req_v2 (56): family, IPPROTO_TCP, no ext, TCP_LISTEN.
      final req = ByteData(16 + 56);
      req.setUint32(0, 72, Endian.host);
      req.setUint16(4, 20 /* SOCK_DIAG_BY_FAMILY */, Endian.host);
      req.setUint16(6, 0x1 | 0x300 /* NLM_F_REQUEST | NLM_F_DUMP */, Endian.host);
      req.setUint32(8, seq, Endian.host);
      req.setUint8(16, family);
      req.setUint8(17, 6 /* IPPROTO_TCP */);
      req.setUint32(20, 1 << 10 /* TCP_LISTEN */, Endian.host);
      buffer.asTypedList(72).setAll(0, req.buffer.asUint8List());
      if (c.sendto(fd, buffer, 72, 0, addr, 12) != 72) return null;
      var done = false;
      var count = 0;
      while (!done) {
        final left = deadline.difference(DateTime.now());
        if (left <= Duration.zero) return null;
        final t = ByteData.sublistView(tv.asTypedList(16));
        t.setInt64(0, left.inSeconds, Endian.host);
        t.setInt64(8, left.inMicroseconds % 1000000, Endian.host);
        if (c.setsockopt(fd, 1 /* SOL_SOCKET */, 20 /* SO_RCVTIMEO */, tv, 16) != 0) return null;
        final n = c.recv(fd, buffer, 65536, 0);
        if (n <= 0) return null;
        final data = ByteData.sublistView(Uint8List.fromList(buffer.asTypedList(n)));
        var offset = 0;
        while (offset + 16 <= n) {
          final length = data.getUint32(offset, Endian.host);
          final kind = data.getUint16(offset + 4, Endian.host);
          final flags = data.getUint16(offset + 6, Endian.host);
          final gotSeq = data.getUint32(offset + 8, Endian.host);
          if (length < 16 || offset + length > n || gotSeq != seq) return null;
          if (flags & 0x10 != 0) return null; // NLM_F_DUMP_INTR: may have missed sockets
          if (kind == 3) {
            // NLMSG_DONE: complete only with error 0.
            if (length < 20 || data.getInt32(offset + 16, Endian.host) != 0) return null;
            done = true;
            break;
          }
          if (kind != 20 || length < 16 + 72) return null;
          final msg = offset + 16;
          final sport = data.getUint16(msg + 4, Endian.big);
          final uid = data.getUint32(msg + 64, Endian.host);
          if (++count > _netlinkMaxSockets) return null;
          if (data.getUint8(msg + 1) == 10 && sport == port) found.add((family, uid));
          offset += (length + 3) & ~3;
        }
      }
    }
    return found;
  } finally {
    c.free(buffer.cast());
    c.free(addr.cast());
    c.free(tv.cast());
    c.close(fd);
  }
}

/// Whether every TCP socket listening on [port] belongs to this user or a system service (`<= 999`):
/// `null` when nothing listens, `false` when another user's account listens or the kernel dump
/// could not be completed.
bool? portIsTrusted(int port, {List<(int, int)>? Function(int)? lister, int? uid}) {
  final found = (lister ?? netlinkListeners)(port);
  if (found == null) return false;
  if (found.isEmpty) return null;
  final mine = uid ?? currentUid();
  if (mine == null) return false;
  return found.every((l) => l.$2 == mine || l.$2 <= systemUidMax);
}

/// Whether a TCP connection to [host]:[port] succeeds within [timeout].
Future<bool> portOpen(String host, int port, {Duration timeout = const Duration(milliseconds: 500)}) async {
  try {
    final s = await Socket.connect(host, port, timeout: timeout);
    s.destroy();
    return true;
  } on Object {
    return false;
  }
}
