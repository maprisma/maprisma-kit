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
      ['-dr', 'ai/gemma3'],
      ['--docker-repo', 'ai/gemma3:Q4'],
      ['--docker-repo=ai/gemma3'],
      ['--gpt-oss-20b-default'],
      ['--fim-qwen-1.5b-default'],
      ['--alias', 'x', '--model', '/m/a.gguf'],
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
      ['--alias', '--model', '/m/a.gguf'],
      ['-a', '-m', '/m/a.gguf'],
      ['--alias', '--gpt-oss-20b-default'],
      ['--model', '   '],
      ['--model=  '],
      ['--model', '--ctx-size', '8192'],
      ['--model=-x'],
      ['--spec-default'],
    ]) {
      expect(localServerModelLoadable(_router('preset', [...base, ...a])), isFalse, reason: '$a');
    }
  });

  test('status.value decides live and missing models, unloaded goes by args/source', () {
    for (final v in ['loaded', 'loading', 'sleeping']) {
      expect(localServerModelLoadable(_router('preset', base, value: v)), isTrue, reason: v);
    }
    for (final v in ['incomplete', 'downloading', 'download_failed', 'failed']) {
      expect(localServerModelLoadable(_router('cache', [...base, '--hf-repo', 'org/repo'], value: v)), isFalse, reason: v);
    }
    expect(localServerModelLoadable(_router('preset', base)), isFalse);
    expect(localServerModelLoadable(_router('cache', base)), isTrue);
    expect(localServerModelLoadable(_router('preset', [...base, '-m', '/m/a.gguf'], value: 'odd')), isTrue);
    expect(localServerModelLoadable({'id': 'x', 'source': 'preset', 'status': {'args': base}}), isFalse);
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
    const home = '/home/u';
    setUp(() => tmp = Directory.systemTemp.createTempSync('kit-llama-env-'));
    tearDown(() => tmp.deleteSync(recursive: true));

    String? read(String text, {Map<String, String> env = const {'HOME': home}}) {
      Directory('${tmp.path}/llama.cpp').createSync(recursive: true);
      File('${tmp.path}/llama.cpp/server.env').writeAsStringSync(text);
      return llamaModelsDir(configHome: tmp.path, env: env);
    }

    test('missing file is null', () => expect(llamaModelsDir(configHome: tmp.path, env: {'HOME': home}), isNull));

    test('default path from XDG_CONFIG_HOME (absolute only), null without a home', () {
      read('LLAMA_ARG_MODELS_DIR=/x\n');
      expect(llamaModelsDir(env: {'HOME': home, if (Platform.isWindows) 'USERPROFILE': home, 'XDG_CONFIG_HOME': tmp.path}), '/x');
      expect(llamaModelsDir(env: {'HOME': tmp.path, 'XDG_CONFIG_HOME': 'rel'}), isNull); // $HOME/.config
      expect(llamaModelsDir(env: {'XDG_CONFIG_HOME': tmp.path}), isNull);
      expect(llamaModelsDir(env: {'HOME': '', 'XDG_CONFIG_HOME': tmp.path}), isNull);
    });

    test('follows a symlinked server.env, refuses oversized or non-UTF-8', () {
      final real = File('${tmp.path}/real.env')..writeAsStringSync('LLAMA_ARG_MODELS_DIR=/s\n');
      Directory('${tmp.path}/llama.cpp').createSync();
      Link('${tmp.path}/llama.cpp/server.env').createSync(real.path);
      expect(llamaModelsDir(configHome: tmp.path, env: {'HOME': home}), '/s');
      File('${tmp.path}/llama.cpp/server.env').deleteSync();
      expect(read('LLAMA_ARG_MODELS_DIR=/a\n${'#' * 70000}\n'), isNull);
      File('${tmp.path}/llama.cpp/server.env').writeAsBytesSync([0xff, 0xfe, 0x0a]);
      expect(llamaModelsDir(configHome: tmp.path, env: {'HOME': home}), isNull);
    });

    test('reads plain, quoted, export forms; last wins', () {
      expect(read('LLAMA_ARG_HOST=127.0.0.1\nLLAMA_ARG_MODELS_DIR=/mnt/Data/Ai/Models\n'), '/mnt/Data/Ai/Models');
      expect(read('# c\nexport LLAMA_ARG_MODELS_DIR="/a b"\nLLAMA_ARG_MODELS_DIR=\'/c\'\n'), '/c');
      expect(read('export\tLLAMA_ARG_MODELS_DIR=/t\n'), '/t');
      expect(read('export   LLAMA_ARG_MODELS_DIR="/q" \n'), '/q');
      expect(read('LLAMA_ARG_MODELS_DIR=/m # my models\n'), '/m');
      expect(read('LLAMA_ARG_MODELS_DIR="/a #b" # c\n'), '/a #b');
      expect(read('LLAMA_ARG_MODELS_DIR=/x#y\n'), '/x#y');
    });

    test('expands home outside single quotes', () {
      expect(read('LLAMA_ARG_MODELS_DIR=~/models\n'), '$home/models');
      expect(read(r'LLAMA_ARG_MODELS_DIR=$HOME/m' '\n'), '$home/m');
      expect(read(r'LLAMA_ARG_MODELS_DIR="${HOME}/m"' '\n'), '$home/m');
      expect(read('LLAMA_ARG_MODELS_DIR=~\n'), home);
      expect(read(r'LLAMA_ARG_MODELS_DIR=$HOME' '\n'), home);
      expect(read(r'LLAMA_ARG_MODELS_DIR=${HOME}' '\n'), home);
      expect(read(r"LLAMA_ARG_MODELS_DIR='$HOME/m'" '\n'), r'$HOME/m');
      expect(read(r'LLAMA_ARG_MODELS_DIR=$HOMEX/m' '\n'), r'$HOMEX/m');
      expect(read('LLAMA_ARG_MODELS_DIR=~/m\n', env: {}), isNull);
      // configHome given: a plain path needs no home
      expect(read('LLAMA_ARG_MODELS_DIR=/p\n', env: {}), '/p');
    });

    test('empty, blank or absent value is null', () {
      expect(read('LLAMA_ARG_MODELS_DIR=\nLLAMA_ARG_PORT=1\n'), isNull);
      expect(read('LLAMA_ARG_MODELS_DIR=   \n'), isNull);
      expect(read('LLAMA_ARG_MODELS_DIR="  "\n'), isNull);
      expect(read('LLAMA_ARG_MODELS_DIR= # none\n'), isNull);
      expect(read('LLAMA_ARG_PORT=1\n'), isNull);
    });
  });

  test('shortcut and value edge cases', () {
    Map<String, dynamic> row(List args) => {'source': 'preset', 'status': {'value': 'unloaded', 'args': args}};
    expect(localServerModelLoadable(row(['llama-server', '--fim-qwen-7b-spec'])), isTrue);
    expect(localServerModelLoadable(row(['llama-server', '--default'])), isFalse);
    expect(localServerModelLoadable(row(['llama-server', '---default'])), isFalse);
    expect(localServerModelLoadable(row(['llama-server', '--model', ' --ctx-size'])), isFalse);
    expect(localServerModelLoadable(row(['llama-server', '--model= -x'])), isFalse);
  });
}
