import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('XDG helpers use absolute overrides and fall back to HOME defaults', () {
    final base = {'HOME': '/home/alice'};
    expect(userHome(base), '/home/alice');
    expect(xdgConfigHome(base), '/home/alice/.config');
    expect(xdgStateHome(base), '/home/alice/.local/state');
    expect(xdgDataHome(base), '/home/alice/.local/share');
    expect(xdgCacheHome(base), '/home/alice/.cache');

    // Relative XDG overrides are ignored per XDG Base Directory Specification.
    final rel = {
      'HOME': '/home/alice',
      'XDG_CONFIG_HOME': 'relative/config',
      'XDG_STATE_HOME': '',
      'XDG_DATA_HOME': '/custom/data',
      'XDG_CACHE_HOME': '/custom/cache',
    };
    expect(xdgConfigHome(rel), '/home/alice/.config');
    expect(xdgStateHome(rel), '/home/alice/.local/state');
    expect(xdgDataHome(rel), '/custom/data');
    expect(xdgCacheHome(rel), '/custom/cache');
  });

  test('desktopKind / detectDesktop follows precedence rules', () {
    expect(desktopKind({'XDG_CURRENT_DESKTOP': 'COSMIC'}), DesktopId.cosmic);
    expect(desktopKind({'XDG_CURRENT_DESKTOP': 'KDE'}), DesktopId.kde);
    expect(desktopKind({'XDG_CURRENT_DESKTOP': 'Hyprland'}), DesktopId.hyprland);
    expect(desktopKind({'XDG_CURRENT_DESKTOP': 'GNOME'}), DesktopId.other);
    expect(
      desktopKind({'XDG_CURRENT_DESKTOP': 'GNOME', 'HYPRLAND_INSTANCE_SIGNATURE': 'sig'}),
      DesktopId.other,
    );
    expect(desktopKind({'XDG_SESSION_DESKTOP': 'COSMIC'}), DesktopId.cosmic);
    expect(desktopKind({'DESKTOP_SESSION': '/usr/share/wayland-sessions/plasma'}), DesktopId.kde);
    expect(desktopKind({'KDE_FULL_SESSION': 'true'}), DesktopId.kde);
    expect(desktopKind({'MAPRISMA_DESKTOP': 'kde', 'XDG_CURRENT_DESKTOP': 'COSMIC'}), DesktopId.kde);
    expect(
      desktopKind({'APP_DESKTOP': 'hyprland', 'XDG_CURRENT_DESKTOP': 'COSMIC'}, 'APP_DESKTOP'),
      DesktopId.hyprland,
    );

    final runtime = Directory.systemTemp.createTempSync('kit-rt-');
    addTearDown(() => runtime.deleteSync(recursive: true));
    final live = {'XDG_CURRENT_DESKTOP': '', 'HYPRLAND_INSTANCE_SIGNATURE': 'abc', 'XDG_RUNTIME_DIR': runtime.path};
    expect(desktopKind(live), DesktopId.other);
    File(p.join(runtime.path, 'hypr', 'abc', '.socket.sock')).createSync(recursive: true);
    expect(desktopKind(live), DesktopId.hyprland);
    expect(desktopKind({...live, 'XDG_CURRENT_DESKTOP': 'KDE'}), DesktopId.kde);
  });
}
