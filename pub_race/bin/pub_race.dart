// Stress test: N concurrent `pub get` / `pub upgrade` sharing one PUB_CACHE,
// with git dependencies on one local repository (two packages, root and b/).
//
//   dart run pub_race --pub-repo <tekartikdev/pub checkout>
//       [-n 8] [--rounds 30] [--work <dir>] [<label>=<rev>|stock ...]
//
// Each `<label>=<rev>` builds pub at that revision of the checkout (a git
// worktree, `dart pub get`, `dart compile kernel`), `stock` is the pub of the
// SDK running this script. Default variants: stock, base=fe190660 (upstream),
// final=d49a3835 (branch git_parallel_fetch).
//
// A: cold cache, N concurrent `pub get` (clone races), [rounds] times.
// B: warm cache, a new commit, N concurrent `pub upgrade` (fetch of the
//    same canonical clone, creation of the same revision cache).
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:process_run/shell.dart';

final dart = Platform.resolvedExecutable;

Shell _shell(String dir, {String? cache}) => Shell(
  workingDirectory: dir,
  environment: {if (cache != null) 'PUB_CACHE': cache},
  includeParentEnvironment: true,
  throwOnError: false,
  verbose: false,
);

Future<ProcessResult> _run(
  String dir,
  String executable,
  List<String> args, {
  String? cache,
}) => _shell(dir, cache: cache).runExecutableArguments(executable, args);

Future<ProcessResult> _check(
  String dir,
  String executable,
  List<String> args,
) async {
  final result = await _run(dir, executable, args);
  if (result.exitCode != 0) {
    stderr.writeln('$executable ${args.join(' ')} in $dir failed:');
    stderr.writeln('${result.stdout}\n${result.stderr}');
    exit(1);
  }
  return result;
}

const _gitUser = ['-c', 'user.email=race@example.com', '-c', 'user.name=race'];

Future<void> main(List<String> args) async {
  String? pubRepo;
  var n = 8;
  var rounds = 30;
  var work = p.join(Directory.systemTemp.path, 'pub_race');
  final variants = <String, String?>{};
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--pub-repo':
        pubRepo = p.absolute(args[++i]);
      case '-n':
        n = int.parse(args[++i]);
      case '--rounds':
        rounds = int.parse(args[++i]);
      case '--work':
        work = p.absolute(args[++i]);
      case 'stock':
        variants['stock'] = null;
      case final String variant when variant.contains('='):
        final [label, rev] = variant.split('=');
        variants[label] = rev;
      default:
        stderr.writeln('Unknown argument ${args[i]}');
        exit(64);
    }
  }
  if (variants.isEmpty) {
    variants.addAll({'stock': null, 'base': 'fe190660', 'final': 'd49a3835'});
  }
  if (variants.values.any((rev) => rev != null) && pubRepo == null) {
    stderr.writeln('--pub-repo <tekartikdev/pub checkout> is required');
    exit(64);
  }

  if (Directory(work).existsSync()) Directory(work).deleteSync(recursive: true);
  Directory(work).createSync(recursive: true);

  final git =
      (await _check(work, 'git', ['--version'])).stdout.toString().trim();
  final sdk =
      (await _check(work, dart, ['--version'])).stdout.toString().trim();
  stdout.writeln(
    '${Platform.operatingSystem} ${Platform.operatingSystemVersion}, '
    '${Platform.numberOfProcessors} cores, $git, $sdk',
  );
  stdout.writeln('$n processes, $rounds rounds, work $work');

  // Build each pub variant.
  final pubArgs = <String, List<String>>{};
  for (final MapEntry(key: label, value: rev) in variants.entries) {
    if (rev == null) {
      pubArgs[label] = ['pub'];
      continue;
    }
    final tree = p.join(work, 'pub_$label');
    await _check(pubRepo!, 'git', ['worktree', 'add', '--detach', tree, rev]);
    try {
      final head =
          (await _check(tree, 'git', [
            'log',
            '-1',
            '--format=%h %s',
          ])).stdout.toString().trim();
      stdout.writeln('$label: $head');
      await _check(tree, dart, ['pub', 'get']);
      final dill = p.join(work, '$label.dill');
      await _check(tree, dart, [
        'compile',
        'kernel',
        p.join('bin', 'pub.dart'),
        '-o',
        dill,
      ]);
      pubArgs[label] = [dill];
    } finally {
      await _run(pubRepo, 'git', ['worktree', 'remove', '--force', tree]);
    }
  }

  for (final MapEntry(key: label, value: pub) in pubArgs.entries) {
    await _stress(label, pub, p.join(work, label), n, rounds);
  }
}

Future<void> _stress(
  String label,
  List<String> pub,
  String work,
  int n,
  int rounds,
) async {
  Directory(work).createSync(recursive: true);
  final repo = p.join(work, 'lib_repo');
  for (final (dir, name) in [(repo, 'race_a'), (p.join(repo, 'b'), 'race_b')]) {
    Directory(p.join(dir, 'lib')).createSync(recursive: true);
    File(p.join(dir, 'pubspec.yaml')).writeAsStringSync(
      'name: $name\nversion: 1.0.0\nenvironment:\n  sdk: ^3.0.0\n',
    );
    File(p.join(dir, 'lib', '$name.dart')).writeAsStringSync('var v = 0;\n');
  }
  await _check(repo, 'git', ['init', '-q', '-b', 'main']);
  await _check(repo, 'git', ['add', '.']);
  await _check(repo, 'git', [..._gitUser, 'commit', '-q', '-m', 'init']);

  final url = Uri.file(repo).toString();
  for (var i = 0; i < n; i++) {
    final dir = p.join(work, 'c$i');
    Directory(dir).createSync();
    File(p.join(dir, 'pubspec.yaml')).writeAsStringSync('''
name: c$i
environment:
  sdk: ^3.0.0
dependencies:
  race_a:
    git:
      url: $url
      ref: main
  race_b:
    git:
      url: $url
      path: b
      ref: main
''');
  }

  final failures = <String, int>{};
  var runs = 0;
  var failed = 0;

  Future<void> concurrent(String command, String cache) async {
    final results = await Future.wait([
      for (var i = 0; i < n; i++)
        _run(p.join(work, 'c$i'), dart, [...pub, command], cache: cache),
    ]);
    for (final result in results) {
      runs++;
      if (result.exitCode == 0) continue;
      failed++;
      final output = '${result.stderr}\n${result.stdout}';
      final String kind;
      if (output.contains('incorrect old value') ||
          output.contains('cannot lock ref')) {
        kind = 'git fetch race (ref lock)';
      } else if (output.contains('index.lock')) {
        kind = 'git checkout race (index.lock)';
      } else if (output.contains('deadlock')) {
        kind = 'lock refused as a deadlock';
      } else {
        kind =
            'other: ${output.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty && !l.startsWith('Resolving') && !l.startsWith('Downloading')).take(4).join(' | ')}';
      }
      final key = '$command, exit ${result.exitCode}, $kind';
      failures[key] = (failures[key] ?? 0) + 1;
    }
  }

  final swA = Stopwatch()..start();
  for (var r = 0; r < rounds; r++) {
    for (var i = 0; i < n; i++) {
      final lock = File(p.join(work, 'c$i', 'pubspec.lock'));
      if (lock.existsSync()) lock.deleteSync();
    }
    await concurrent('get', p.join(work, 'cache_a$r'));
  }
  final timeA = swA.elapsed.inMilliseconds / 1000;

  final swB = Stopwatch()..start();
  final cache = p.join(work, 'cache_b');
  await _run(p.join(work, 'c0'), dart, [...pub, 'get'], cache: cache);
  var badCheckouts = 0;
  for (var r = 0; r < rounds; r++) {
    File(
      p.join(repo, 'lib', 'race_a.dart'),
    ).writeAsStringSync('var v = ${r + 1};\n');
    await _check(repo, 'git', [..._gitUser, 'commit', '-q', '-am', 'r$r']);
    final head =
        (await _check(repo, 'git', [
          'rev-parse',
          'HEAD',
        ])).stdout.toString().trim();
    await concurrent('upgrade', cache);
    for (final dir
        in Directory(p.join(cache, 'git')).listSync().whereType<Directory>()) {
      if (!p.basename(dir.path).endsWith(head)) continue;
      if (!File(p.join(dir.path, 'pubspec.yaml')).existsSync() ||
          !File(p.join(dir.path, 'b', 'pubspec.yaml')).existsSync()) {
        badCheckouts++;
      }
    }
  }
  final timeB = swB.elapsed.inMilliseconds / 1000;

  stdout.writeln(
    '$label: $failed failed / $runs runs, $badCheckouts incomplete checkouts, '
    'cold get ${timeA.toStringAsFixed(1)} s, '
    'upgrade ${timeB.toStringAsFixed(1)} s',
  );
  for (final MapEntry(:key, :value) in failures.entries) {
    stdout.writeln('  $value x $key');
  }
}
