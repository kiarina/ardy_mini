import 'dart:convert';
import 'dart:io';

import 'package:ardy_mini/ardy_mini.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// A fake model repository served over HTTP, with a redirect like Hugging
/// Face's CDN and range support.
class _FakeRepo {
  final files = <String, List<int>>{};
  final requests = <String>[];
  late HttpServer server;

  String get sums =>
      files.entries.where((e) => e.key != 'SHA256SUMS').map((e) => '${sha256.convert(e.value)}  ${e.key}').join('\n');

  Future<void> start() async {
    final graph = List<int>.generate(300000, (i) => (i * 7919) % 251);
    final graphGz = gzip.encode(graph);
    files['NOTICE'] = utf8.encode('notice');
    files['MODEL_TERMS.md'] = utf8.encode('terms');
    files['LICENSES/A.txt'] = utf8.encode('license a');
    files['README.md'] = utf8.encode('not downloaded');
    files['fp32/model.json.gz'] = gzip.encode(
      utf8.encode(
        jsonEncode({
          'files': {
            'graph.onnx': {
              'sha256': sha256.convert(graph).toString(),
              'size_bytes': graph.length,
              'transport': {
                'compression': 'gzip',
                'path': 'graph.onnx.gz',
                'sha256': sha256.convert(graphGz).toString(),
              },
            },
          },
        }),
      ),
    );
    files['fp32/graph.onnx.gz'] = graphGz;
    files['SHA256SUMS'] = utf8.encode(sums);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      requests.add(range == null ? path : '$path $range');
      if (path.startsWith('/repo/')) {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(HttpHeaders.locationHeader, '/cdn/${path.substring(6)}');
        await request.response.close();
        return;
      }
      final body = files[Uri.decodeComponent(path.substring(5))];
      if (body == null) {
        request.response.statusCode = HttpStatus.notFound;
      } else if (range != null) {
        final start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        request.response
          ..statusCode = HttpStatus.partialContent
          ..contentLength = body.length - start
          ..add(body.sublist(start));
      } else {
        request.response
          ..contentLength = body.length
          ..add(body);
      }
      await request.response.close();
    });
  }

  ArdyModelSource source({String? digest}) => ArdyModelSource(
    repository: 'test/fake',
    revision: 'r1',
    sha256SumsDigest: digest ?? sha256.convert(files['SHA256SUMS']!).toString(),
    baseUri: Uri.parse('http://127.0.0.1:${server.port}/repo/'),
  );
}

void main() {
  late _FakeRepo repo;
  late Directory cache;

  setUp(() async {
    repo = _FakeRepo();
    await repo.start();
    cache = await Directory.systemTemp.createTemp('ardy_mini_store');
  });
  tearDown(() async {
    await repo.server.close(force: true);
    await cache.delete(recursive: true);
  });

  test('downloads, verifies, decompresses and then reuses the cache', () async {
    final store = ArdyModelStore(cache.path, source: repo.source());
    expect(store.isComplete, isFalse);
    final stages = <ArdyDownloadStage>{};
    final dir = await store.ensure(onProgress: (e) => stages.add(e.stage));
    expect(dir, p.join(cache.path, 'fake', 'r1', 'fp32'));
    expect(File(p.join(dir, 'graph.onnx')).lengthSync(), 300000);
    expect(File(p.join(dir, 'graph.onnx.gz')).existsSync(), isFalse);
    expect(File(p.join(dir, 'model.json')).existsSync(), isTrue);
    expect(File(p.join(store.revisionDirectory, 'LICENSES', 'A.txt')).readAsStringSync(), 'license a');
    expect(File(p.join(store.revisionDirectory, 'README.md')).existsSync(), isFalse);
    expect(stages, containsAll(ArdyDownloadStage.values));
    expect(store.isComplete, isTrue);

    repo.requests.clear();
    await store.ensure();
    expect(repo.requests, isEmpty);
    await store.ensure(verify: true);
    expect(repo.requests, isEmpty);
  });

  test('resumes a partial download with a range request', () async {
    final store = ArdyModelStore(cache.path, source: repo.source());
    final part = File(p.join(store.modelDirectory, 'graph.onnx.gz.part'));
    await part.parent.create(recursive: true);
    part.writeAsBytesSync(repo.files['fp32/graph.onnx.gz']!.sublist(0, 1000));
    await store.ensure();
    expect(repo.requests, contains('/cdn/fp32/graph.onnx.gz bytes=1000-'));
    expect(store.isComplete, isTrue);
  });

  test('rejects a SHA256SUMS that is not the pinned one', () async {
    final store = ArdyModelStore(cache.path, source: repo.source(digest: '0' * 64));
    await expectLater(store.ensure(), throwsA(isA<ArdyModelVerificationException>()));
    expect(File(p.join(store.revisionDirectory, 'SHA256SUMS')).existsSync(), isFalse);
    expect(File(p.join(store.revisionDirectory, 'SHA256SUMS.part')).existsSync(), isFalse);
  });

  test('rejects a file that does not match SHA256SUMS', () async {
    final store = ArdyModelStore(cache.path, source: repo.source());
    repo.files['fp32/graph.onnx.gz'] = gzip.encode([1, 2, 3]);
    await expectLater(store.ensure(), throwsA(isA<ArdyModelVerificationException>()));
    expect(store.isComplete, isFalse);
  });
}
