// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Where to download the model from, and the digest that anchors every
/// downloaded file.
///
/// The default [pinned] source is the fp32 variant of
/// `intsuc/Llama-3-ARDY-Mini-Core40-Browser` at a fixed commit. Its
/// `SHA256SUMS` must match [sha256SumsDigest]; every other file must match
/// `SHA256SUMS`, and every decompressed graph must match the hashes in the
/// verified `model.json`.
final class ArdyModelSource {
  const ArdyModelSource({
    required this.repository,
    required this.revision,
    required this.sha256SumsDigest,
    this.variant = 'fp32',
    this.baseUri,
  });

  /// The model this package is tested with.
  static const pinned = ArdyModelSource(
    repository: 'intsuc/Llama-3-ARDY-Mini-Core40-Browser',
    revision: '1c21362effeecec0454bfc0d818661525ae6b387',
    sha256SumsDigest: '2366d70af0f2f03fa96726961b135aa6b27aa3666cf23a08d4b6af5aaa41e456',
  );

  /// Hugging Face model repository (`owner/name`).
  final String repository;

  /// Commit to download.
  final String revision;

  /// SHA-256 (hex) of the repository's `SHA256SUMS` at [revision].
  final String sha256SumsDigest;

  /// `fp32` (the only variant this package is tested with) or `fp16`.
  final String variant;

  /// Overrides `https://huggingface.co/<repository>/resolve/<revision>/`
  /// (a mirror, or a local server in tests). Must end with `/`.
  final Uri? baseUri;

  Uri get _base => baseUri ?? Uri.parse('https://huggingface.co/$repository/resolve/$revision/');

  /// The model's license and attribution files, downloaded next to the
  /// variant directory.
  static bool _isLegalFile(String path) =>
      path == 'MODEL_TERMS.md' || path == 'NOTICE' || path == 'MODEL_PROVENANCE.json' || path.startsWith('LICENSES/');
}

/// What [ArdyModelStore.ensure] is doing.
enum ArdyDownloadStage { downloading, verifying, decompressing, done }

/// Progress of [ArdyModelStore.ensure].
final class ArdyDownloadProgress {
  const ArdyDownloadProgress(this.stage, this.path, this.bytes, this.totalBytes);

  final ArdyDownloadStage stage;

  /// The repository path being processed (empty for [ArdyDownloadStage.done]).
  final String path;

  /// Bytes of [path] processed so far.
  final int bytes;

  /// Size of [path], or -1 if unknown.
  final int totalBytes;

  @override
  String toString() => '${stage.name} $path $bytes/$totalBytes';
}

/// A model file failed verification (it has been deleted).
final class ArdyModelVerificationException implements Exception {
  ArdyModelVerificationException(this.path, this.expected, this.actual);
  final String path;
  final String expected;
  final String actual;

  @override
  String toString() => 'ArdyModelVerificationException: $path has SHA-256 $actual, expected $expected';
}

/// Downloads, verifies and caches the model under a directory the caller
/// chooses.
///
/// Layout: `<cacheDirectory>/<repository name>/<revision>/` holds the
/// license files (`MODEL_TERMS.md`, `NOTICE`, `LICENSES/`, ...) and
/// `<variant>/` holds `model.json`, the three `.onnx` graphs and
/// `tokenizer/`, decompressed. Pass [modelDirectory] to `ArdyRuntime.load`.
///
/// Downloads go to `.part` files and resume with HTTP range requests after an
/// interruption; finished files are verified and renamed into place, so a
/// crash never leaves a truncated file under its final name. A lock file
/// keeps two processes from downloading into the same directory at once.
final class ArdyModelStore {
  ArdyModelStore(this.cacheDirectory, {this.source = ArdyModelSource.pinned});

  final String cacheDirectory;
  final ArdyModelSource source;

  /// `<cacheDirectory>/<repository name>/<revision>`.
  String get revisionDirectory => p.join(cacheDirectory, source.repository.split('/').last, source.revision);

  /// The directory to pass to `ArdyRuntime.load`.
  String get modelDirectory => p.join(revisionDirectory, source.variant);

  File get _marker => File(p.join(modelDirectory, '.ardy_mini_complete.json'));

  /// Whether a previous [ensure] finished and the files still have their
  /// recorded sizes (no hashing).
  bool get isComplete {
    if (!_marker.existsSync()) return false;
    try {
      final sizes = (jsonDecode(_marker.readAsStringSync()) as Map)['sizes'] as Map;
      for (final entry in sizes.entries) {
        final file = File(p.join(revisionDirectory, entry.key as String));
        if (!file.existsSync() || file.lengthSync() != entry.value) return false;
      }
      return true;
    } on Object {
      return false;
    }
  }

  /// Makes sure the model is in [modelDirectory] and returns that path.
  ///
  /// When a previous call finished, this only checks file sizes, unless
  /// [verify] is true, which re-hashes every file. Throws
  /// [ArdyModelVerificationException] when a download does not match its
  /// hash (after deleting it, so calling again starts that file over).
  Future<String> ensure({
    void Function(ArdyDownloadProgress progress)? onProgress,
    bool verify = false,
    HttpClient? httpClient,
  }) async {
    if (!verify && isComplete) return modelDirectory;
    await Directory(revisionDirectory).create(recursive: true);
    final lock = await File(p.join(revisionDirectory, '.lock')).open(mode: FileMode.write);
    final client = httpClient ?? HttpClient();
    try {
      await lock.lock(FileLock.blockingExclusive);
      if (!verify && isComplete) return modelDirectory;
      if (_marker.existsSync()) _marker.deleteSync();
      final sizes = <String, int>{};
      final job = _Job(client, source._base, revisionDirectory, onProgress);

      final sums = await job.fetch('SHA256SUMS', source.sha256SumsDigest, verifyExisting: verify);
      sizes['SHA256SUMS'] = sums.lengthSync();
      final digests = _parseSums(sums.readAsStringSync());

      String digestOf(String path) =>
          digests[path] ?? (throw StateError('SHA256SUMS of ${source.revision} does not list $path'));

      for (final path in digests.keys.where(ArdyModelSource._isLegalFile)) {
        sizes[path] = (await job.fetch(path, digests[path]!, verifyExisting: verify)).lengthSync();
      }

      final variant = source.variant;
      final manifestFile = await job.fetchGzip(
        '$variant/model.json.gz',
        digestOf('$variant/model.json.gz'),
        verifyExisting: verify,
      );
      sizes['$variant/model.json'] = manifestFile.lengthSync();
      final manifest = jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
      final files = (manifest['files'] as Map).cast<String, dynamic>();
      for (final MapEntry(key: name, value: info as Map) in files.entries) {
        final transport = info['transport'] as Map?;
        if (transport == null || transport['compression'] != 'gzip') {
          throw StateError('$name: unsupported transport ${jsonEncode(transport)}');
        }
        final gzPath = '$variant/${transport['path']}';
        if (transport['sha256'] != digestOf(gzPath)) {
          throw StateError('$gzPath: model.json and SHA256SUMS disagree');
        }
        final out = await job.fetchGzip(
          gzPath,
          digestOf(gzPath),
          outputDigest: info['sha256'] as String,
          outputSize: info['size_bytes'] as int,
          verifyExisting: verify,
        );
        sizes['$variant/$name'] = out.lengthSync();
      }
      _marker.writeAsStringSync(
        jsonEncode({'repository': source.repository, 'revision': source.revision, 'variant': variant, 'sizes': sizes}),
      );
      onProgress?.call(const ArdyDownloadProgress(ArdyDownloadStage.done, '', 0, 0));
      return modelDirectory;
    } finally {
      if (httpClient == null) client.close(force: true);
      await lock.unlock();
      await lock.close();
    }
  }

  static Map<String, String> _parseSums(String text) {
    final result = <String, String>{};
    for (final line in const LineSplitter().convert(text)) {
      final match = RegExp(r'^([0-9a-f]{64})\s+\*?(.+)$').firstMatch(line.trim());
      if (match != null) result[match.group(2)!] = match.group(1)!;
    }
    return result;
  }
}

class _Job {
  _Job(this.client, this.base, this.root, this.onProgress);
  final HttpClient client;
  final Uri base;
  final String root;
  final void Function(ArdyDownloadProgress)? onProgress;

  void _report(ArdyDownloadStage stage, String path, int bytes, int total) =>
      onProgress?.call(ArdyDownloadProgress(stage, path, bytes, total));

  Future<String> _hashFile(File file, String path) async {
    final total = file.lengthSync();
    var done = 0;
    final output = _DigestSink();
    final input = sha256.startChunkedConversion(output);
    await for (final chunk in file.openRead()) {
      input.add(chunk);
      done += chunk.length;
      _report(ArdyDownloadStage.verifying, path, done, total);
    }
    input.close();
    return output.value.toString();
  }

  /// Downloads [path] (verified against [digest]) unless it is already there.
  Future<File> fetch(String path, String digest, {required bool verifyExisting}) async {
    final file = File(p.join(root, path));
    if (file.existsSync()) {
      if (!verifyExisting) return file;
      final actual = await _hashFile(file, path);
      if (actual == digest) return file;
      file.deleteSync();
    }
    await file.parent.create(recursive: true);
    final part = File('${file.path}.part');
    await _download(path, part);
    final actual = await _hashFile(part, path);
    if (actual != digest) {
      part.deleteSync();
      throw ArdyModelVerificationException(path, digest, actual);
    }
    part.renameSync(file.path);
    return file;
  }

  /// Downloads the gzip file [gzPath], verifies it, and decompresses it next
  /// to itself without the `.gz` suffix (verified against [outputDigest] and
  /// [outputSize] when given). The compressed file is deleted afterwards.
  Future<File> fetchGzip(
    String gzPath,
    String digest, {
    String? outputDigest,
    int? outputSize,
    required bool verifyExisting,
  }) async {
    final outPath = gzPath.substring(0, gzPath.length - 3);
    final out = File(p.join(root, outPath));
    if (out.existsSync() && (outputSize == null || out.lengthSync() == outputSize)) {
      if (!verifyExisting || outputDigest == null) return out;
      if (await _hashFile(out, outPath) == outputDigest) return out;
    }
    if (out.existsSync()) out.deleteSync();
    final gz = await fetch(gzPath, digest, verifyExisting: false);
    final temp = File('${out.path}.part');
    final total = outputSize ?? -1;
    var done = 0;
    final digestSink = _DigestSink();
    final hasher = sha256.startChunkedConversion(digestSink);
    final sink = temp.openWrite();
    try {
      // addStream waits for the disk, so memory stays bounded.
      await sink.addStream(
        gz.openRead().transform(gzip.decoder).map((chunk) {
          hasher.add(chunk);
          done += chunk.length;
          _report(ArdyDownloadStage.decompressing, outPath, done, total);
          return chunk;
        }),
      );
    } finally {
      await sink.close();
    }
    hasher.close();
    final actual = digestSink.value.toString();
    if ((outputDigest != null && actual != outputDigest) || (outputSize != null && done != outputSize)) {
      temp.deleteSync();
      gz.deleteSync();
      throw ArdyModelVerificationException(outPath, outputDigest ?? '$outputSize bytes', actual);
    }
    temp.renameSync(out.path);
    gz.deleteSync();
    return out;
  }

  Future<void> _download(String path, File part) async {
    var uri = base.resolve(path.split('/').map(Uri.encodeComponent).join('/'));
    var offset = part.existsSync() ? part.lengthSync() : 0;
    for (var redirects = 0; ; redirects++) {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      if (offset > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      final response = await request.close();
      if (response.isRedirect) {
        await response.drain<void>();
        if (redirects >= 10) throw HttpException('Too many redirects', uri: uri);
        uri = uri.resolve(response.headers.value(HttpHeaders.locationHeader)!);
        continue;
      }
      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable && offset > 0) {
        // The part file is complete (or longer than the file); verify it.
        await response.drain<void>();
        return;
      }
      final append = response.statusCode == HttpStatus.partialContent && offset > 0;
      if (!append && response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException('GET $path: HTTP ${response.statusCode}', uri: uri);
      }
      if (!append) offset = 0;
      final total = response.contentLength < 0 ? -1 : offset + response.contentLength;
      final sink = part.openWrite(mode: append ? FileMode.append : FileMode.write);
      var done = offset;
      try {
        await sink.addStream(
          response.map((chunk) {
            done += chunk.length;
            _report(ArdyDownloadStage.downloading, path, done, total);
            return chunk;
          }),
        );
      } finally {
        await sink.close();
      }
      return;
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? _value;
  Digest get value => _value!;

  @override
  void add(Digest data) => _value = data;

  @override
  void close() {}
}
