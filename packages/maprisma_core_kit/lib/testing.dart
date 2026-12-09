/// Test helpers for Maprisma apps and `<app>_core` packages (pure Dart, no `flutter_test`):
/// `FakeAskRunner`, `FakeFetcher`, `FakeProcessRunner`, `FakeVoice` (a fake `maprisma-voice` on a
/// temporary PATH), `FixedClock` and `TempHome`. Not part of the main barrel: import
/// `package:maprisma_core_kit/testing.dart` from tests only.
library;

export 'src/testing/fake_ask_runner.dart';
export 'src/testing/fake_voice.dart';
export 'src/testing/fakes.dart';
