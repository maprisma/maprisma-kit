/// Shared self-update, release discovery, atomic AppImage swap, and desktop
/// compatibility advisory evaluation for the Maprisma app family.
library;

export 'src/update/appimage_swap.dart';
export 'src/update/compat.dart';
export 'src/update/install_mode.dart';
export 'src/update/installed.dart' show readInstalledAppVersion, WindowsInstall;
export 'src/update/models.dart';
export 'src/update/network.dart';
export 'src/update/store.dart';
export 'src/update/updater.dart';
export 'src/update/version.dart';
