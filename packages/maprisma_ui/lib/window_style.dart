/// Shared Maprisma window style (`windows.json`), `WindowStyleWatcher`, and `withWindowAlpha`.
library;

export 'package:maprisma_core_kit/desktop.dart'
    show
        chosenWindowStyle,
        glassyAlpha,
        readWindowsFile,
        resolveWindowStyleFromSettings,
        resolvedWindowStyle,
        transparentAlpha,
        windowAlpha,
        windowStyleChoices,
        windowStyles,
        windowsFilePath,
        writeWindowsSetting;
export 'package:maprisma_core_kit/files.dart' show FileStatStamp, fileStatStamp;

export 'src/window_style/window_style.dart';
