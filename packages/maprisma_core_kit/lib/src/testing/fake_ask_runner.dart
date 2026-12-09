/// Pure-Dart scripted fake [AskRunnerApi] for consumer unit and widget tests.
library;

import 'dart:async';

import '../ai/ask_helpers.dart';
import '../ai/ask_runner.dart';

/// Recorded call made to [FakeAskRunner.run].
typedef FakeAskCall = ({
  String helperId,
  String prompt,
  Duration timeout,
  bool web,
  double? temperature,
  Map<String, dynamic>? jsonSchema,
});

/// Scriptable pure-Dart [AskRunnerApi] double for tests.
class FakeAskRunner implements AskRunnerApi {
  FakeAskRunner({Future<String> Function(FakeAskCall call)? onRun}) : _onRun = onRun;

  final Future<String> Function(FakeAskCall call)? _onRun;
  final List<FakeAskCall> calls = [];
  final List<String?> releaseCalls = [];
  var cancelCount = 0;

  var _busy = false;
  AskSession? _session;

  @override
  bool get busy => _busy;

  @override
  AskSession begin() {
    if (_busy) throw AskError('another Ask is running');
    _busy = true;
    return _session = AskSession();
  }

  @override
  void end(AskSession session) {
    if (!identical(_session, session)) return;
    _session = null;
    _busy = false;
  }

  @override
  void cancel() {
    cancelCount++;
    _session?.markCancelled();
  }

  @override
  Future<String> run(
    String helperId,
    String prompt, {
    Duration timeout = askTimeout,
    bool web = false,
    AskSession? session,
    double? temperature,
    Map<String, dynamic>? jsonSchema,
    String jsonSchemaName = 'answer',
  }) async {
    final own = session == null;
    final current = session ?? begin();
    if (!identical(current, _session)) throw AskError('another Ask is running');
    try {
      if (current.cancelled) throw AskError('cancelled');
      final call = (
        helperId: helperId,
        prompt: prompt,
        timeout: timeout,
        web: web,
        temperature: temperature,
        jsonSchema: jsonSchema,
      );
      calls.add(call);
      if (_onRun == null) return '';
      final answer = await _onRun(call);
      if (current.cancelled) throw AskError('cancelled');
      return answer;
    } finally {
      if (own) end(current);
    }
  }

  @override
  Future<List<String>> release({String? keep}) async {
    releaseCalls.add(keep);
    return const [];
  }
}
