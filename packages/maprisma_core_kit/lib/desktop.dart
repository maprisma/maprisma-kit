/// Desktop palette/font detection, window-style settings (`windows.json`), and window geometry/position persistence.
library;

export 'src/desktop/desktop_look.dart';
export 'src/desktop/window_size_store.dart';
export 'src/desktop/window_style_data.dart';
export 'src/files/paths.dart' show DesktopId, desktopKind, detectDesktop, hyprlandSocketLive;
