import 'dart:io';

import 'package:maprisma_core_kit/ai.dart';
import 'package:test/test.dart';

Map<String, dynamic> _router(String source, List<Object?> args, {String value = 'unloaded'}) => {
  'id': 'm',
  'object': 'model',
  'source': source,
  'status': {'value': value, 'args': args},
};

void main() {
  const base = ['llama-server', '--host', '127.0.0.1', '--port', '41000'];

  test('preset without a model file is not loadable', () {
    final row = _router('preset', [...base, '--alias', 'qwen3-8b', '--ctx-size', '8192']);
    expect(localServerModelLoadable(row), isFalse);
  });

  test('models_dir row with --model is loadable', () {
    expect(localServerModelLoadable(_router('models_dir', [...base, '--model', '/m/q.gguf'])), isTrue);
    // a non-preset source alone is enough
    expect(localServerModelLoadable(_router('models_dir', base)), isTrue);
  });

  test('preset that names a model is loadable (all forms)', () {
    for (final a in [
      ['-m', '/m/a.gguf'],
      ['--model', '/m/a.gguf'],
      ['--model=/m/a.gguf'],
      ['-m=/m/a.gguf'],
      ['-hf', 'org/repo:Q4_K_M'],
      ['--hf-repo', 'org/repo'],
      ['--hf-repo=org/repo'],
      ['-mu', 'https://x/a.gguf'],
      ['--model-url=https://x/a.gguf'],
    ]) {
      expect(localServerModelLoadable(_router('preset', [...base, ...a])), isTrue, reason: '$a');
    }
  });

  test('look-alike flags and empty values do not count', () {
    for (final a in [
      ['--models-dir', '/m'],
      ['--models-preset', '/m/models.ini'],
      ['--model='],
      ['--model', ''],
      ['--model'],
      ['--alias', '--model'],
    ]) {
      expect(localServerModelLoadable(_router('preset', [...base, ...a])), isFalse, reason: '$a');
    }
  });

  test('single-model server, LM Studio and Ollama rows (no status) are loadable', () {
    expect(localServerModelLoadable({'id': 'qwen.gguf', 'object': 'model', 'owned_by': 'llamacpp', 'meta': {}}), isTrue);
    expect(localServerModelLoadable({'id': 'qwen3-8b', 'object': 'model', 'owned_by': 'organization_owner'}), isTrue);
    expect(localServerModelLoadable({'id': 'llama3:8b', 'object': 'model', 'created': 1, 'owned_by': 'library'}), isTrue);
  });

  test('malformed rows', () {
    // status that is no map: no router status
    expect(localServerModelLoadable({'id': 'x', 'status': 'loaded'}), isTrue);
    // router status without usable args
    expect(localServerModelLoadable({'id': 'x', 'status': <String, dynamic>{}}), isFalse);
    expect(localServerModelLoadable({'id': 'x', 'status': {'args': 'llama-server -m a.gguf'}}), isFalse);
    expect(localServerModelLoadable({'id': 'x', 'status': {'args': [1, null, '-m', 2]}}), isFalse);
    expect(localServerModelLoadable({'id': 'x', 'source': 7, 'status': {'args': []}}), isFalse);
    expect(localServerModelLoadable({'id': 'x', 'source': '', 'status': {'args': []}}), isFalse);
  });

  test('loadableLocalServerModels and localServerModelsState', () {
    final preset = _router('preset', [...base, '--alias', 'a']);
    final found = _router('models_dir', [...base, '--model', '/m/b.gguf']);
    final rows = <Object?>[preset, 'junk', null, 3, found];
    expect(loadableLocalServerModels(rows), [found]);
    expect(localServerModelsState(rows), LocalServerModels.loadable);
    expect(localServerModelsState([preset, 'junk']), LocalServerModels.notLoadable);
    expect(loadableLocalServerModels([preset]), isEmpty);
    expect(localServerModelsState(const []), LocalServerModels.none);
    expect(localServerModelsState(['junk']), LocalServerModels.none);
  });

  group('llamaModelsDir', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('kit-llama-env-'));
    tearDown(() => tmp.deleteSync(recursive: true));

    void env(String text) {
      Directory('${tmp.path}/llama.cpp').createSync();
      File('${tmp.path}/llama.cpp/server.env').writeAsStringSync(text);
    }

    test('missing file is null', () => expect(llamaModelsDir(configHome: tmp.path), isNull));

    test('reads plain, quoted, export forms; last wins', () {
      env('LLAMA_ARG_HOST=127.0.0.1\nLLAMA_ARG_MODELS_DIR=/mnt/Data/Ai/Models\n');
      expect(llamaModelsDir(configHome: tmp.path), '/mnt/Data/Ai/Models');
      env('# c\nexport LLAMA_ARG_MODELS_DIR="/a b"\nLLAMA_ARG_MODELS_DIR=\'/c\'\n');
      expect(llamaModelsDir(configHome: tmp.path), '/c');
    });

    test('expands home, empty value is null', () {
      final home = Platform.environment['HOME']!;
      env('LLAMA_ARG_MODELS_DIR=~/models\n');
      expect(llamaModelsDir(configHome: tmp.path), '$home/models');
      env(r'LLAMA_ARG_MODELS_DIR=$HOME/m' '\n');
      expect(llamaModelsDir(configHome: tmp.path), '$home/m');
      env('LLAMA_ARG_MODELS_DIR=\nLLAMA_ARG_PORT=1\n');
      expect(llamaModelsDir(configHome: tmp.path), isNull);
      env('LLAMA_ARG_PORT=1\n');
      expect(llamaModelsDir(configHome: tmp.path), isNull);
    });
  });
}
