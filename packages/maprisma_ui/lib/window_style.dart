/// Shared Maprisma window style (`windows.json`), `WindowStyleWatcher`, and `withWindowAlpha`.
library;

export 'package:maprisma_core_kit/desktop.dart'
    show
        chosenWindowStyle,
        glassyAlpha,
        readWindowsFile,
        resolvedWindowStyle,
        transparentAlpha,
        windowAlpha,
        windowStyleChoices,
        windowStyles,
        windowsFilePath,
        writeWindowsSetting;

export 'src/window_style/window_style.dart';
