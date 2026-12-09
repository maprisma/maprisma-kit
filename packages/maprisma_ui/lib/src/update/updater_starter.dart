import 'dart:async';
import 'dart:io';

import 'package:maprisma_core_kit/update.dart';

/// The app's self-updater: the one given (tests, a shared one) or one of its own made by
/// `create`, started only when [startUpdater] says so (the app's `main` passes `true`; tests
/// keep the default `false`) and never under `FLUTTER_TEST`. Only an own updater is started
/// and disposed.
final class UpdaterStarter {
  UpdaterStarter({
    Updater? given,
    required Updater Function() create,
    this.startUpdater = false,
    Map<String, String>? environment,
    Future<void> Function(Updater updater)? startWith,
    void Function(Updater updater)? disposeWith,
  }) : ownsUpdater = given == null,
       updater = given ?? create(),
       _env = environment ?? Platform.environment,
       _start = startWith ?? ((u) => u.start()),
       _dispose = disposeWith ?? ((u) => u.dispose());

  final Updater updater;
  final bool ownsUpdater;
  final bool startUpdater;
  final Map<String, String> _env;

  /// How the updater is started and disposed (tests replace them).
  final Future<void> Function(Updater updater) _start;
  final void Function(Updater updater) _dispose;
  bool _started = false;

  /// Whether [start] would start the updater.
  bool get willStart => ownsUpdater && startUpdater && !_env.containsKey('FLUTTER_TEST');

  /// Starts the own updater once (its checks run in the background).
  void start() {
    if (_started || !willStart) return;
    _started = true;
    unawaited(_start(updater));
  }

  void dispose() {
    if (ownsUpdater) _dispose(updater);
  }
}
