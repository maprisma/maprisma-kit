import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('XDG helpers use absolute overrides and fall back to HOME defaults', () {
    final base = {'HOME': '/home/alice'};
    expect(userHome(base), '/home/alice');
    expect(xdgConfigHome(base), p.join('/home/alice', '.config'));
    expect(xdgStateHome(base), p.join('/home/alice', '.local', 'state'));
    expect(xdgDataHome(base), p.join('/home/alice', '.local', 'share'));
    expect(xdgCacheHome(base), p.join('/home/alice', '.cache'));

    // Relative XDG overrides are ignored per XDG Base Directory Specification.
    final rel = {
      'HOME': '/home/alice',
      'XDG_CONFIG_HOME': 'relative/config',
      'XDG_STATE_HOME': '',
      'XDG_DATA_HOME': '/custom/data',
      'XDG_CACHE_HOME': '/custom/cache',
    };
    expect(xdgConfigHome(rel), p.join('/home/alice', '.config'));
    expect(xdgStateHome(rel), p.join('/home/alice', '.local', 'state'));
    expect(xdgDataHome(rel), '/custom/data');
    expect(xdgCacheHome(rel), '/custom/cache');
  });

  test('Windows environment falls back to USERPROFILE / APPDATA / LOCALAPPDATA', () {
    final win = {
      'USERPROFILE': r'C:\Users\Alice',
      'APPDATA': r'C:\Users\Alice\AppData\Roaming',
      'LOCALAPPDATA': r'C:\Users\Alice\AppData\Local',
    };
    expect(userHome(win), r'C:\Users\Alice');
    expect(xdgConfigHome(win), r'C:\Users\Alice\AppData\Roaming');
    expect(xdgDataHome(win), r'C:\Users\Alice\AppData\Local');
    expect(xdgStateHome(win), r'C:\Users\Alice\AppData\Local');
    expect(xdgCacheHome(win), r'C:\Users\Alice\AppData\Local');

    final minimal = {'USERPROFILE': r'C:\Users\Bob'};
    expect(xdgConfigHome(minimal), r'C:\Users\Bob\AppData\Roaming');
    expect(xdgDataHome(minimal), r'C:\Users\Bob\AppData\Local');

    final override = {...win, 'XDG_CONFIG_HOME': r'D:\CustomConfig'};
    expect(xdgConfigHome(override), r'D:\CustomConfig');
  });

  test('desktopKind / detectDesktop follows precedence rules', () {
    expect(desktopKind({'XDG_CURRENT_DESKTOP': 'COSMIC'}), DesktopId.cosmic);
    expect(desktopKind({'XDG_CURRENT_DESKTOP': 'KDE'}), DesktopId.kde);
    expect(desktopKind({'XDG_CURRENT_DESKTOP': 'Hyprland'}), DesktopId.hyprland);
    expect(desktopKind({'XDG_CURRENT_DESKTOP': 'GNOME'}), DesktopId.gnome);
    expect(
      desktopKind({'XDG_CURRENT_DESKTOP': 'GNOME', 'HYPRLAND_INSTANCE_SIGNATURE': 'sig'}),
      DesktopId.gnome,
    );
    expect(desktopKind({'XDG_CURRENT_DESKTOP': 'XFCE'}), DesktopId.other);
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
    // A Windows drive path cannot identify a live Linux Hyprland socket.
    expect(desktopKind(live), Platform.isWindows ? DesktopId.other : DesktopId.hyprland);
    expect(desktopKind({...live, 'XDG_CURRENT_DESKTOP': 'KDE'}), DesktopId.kde);
  });
}
