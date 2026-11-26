import 'dart:ui' show AppLifecycleState;

import 'package:maprisma_core_kit/desktop.dart';

export 'package:maprisma_core_kit/desktop.dart'
    show
        AppLifecycleStateName,
        WindowPlaceKeeper,
        WindowSizeKeeper,
        hyprNotUsers,
        hyprPosition,
        hyprlandSizeNotUsers,
        minWindowHeight,
        minWindowWidth,
        onAMonitor,
        parseWindowPosition,
        parseWindowSize,
        sizeToSave,
        tiledByMaprismaTiling;

/// Maps Flutter's [AppLifecycleState] to [AppLifecycleStateName] for [WindowPlaceKeeper.lifecycle].
extension AppLifecycleStateMapping on AppLifecycleState {
  AppLifecycleStateName toLifecycleStateName() => AppLifecycleStateName.values.byName(name);
}
