/// The current wall-clock time; injectable where wall time is the subject (cache ages, update
/// schedules, throttling). Lock waits use a monotonic `Stopwatch`; unique temp names keep their
/// own source.
typedef Clock = DateTime Function();

/// The real [Clock] (`DateTime.now()`).
DateTime systemClock() => DateTime.now();
