// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'apk_patch.dart';

const _repository = '/Skyspeedy/Fossdrop';
const _maxApkBytes = maxUpdateBytes;
const _networkTimeout = Duration(seconds: 30);
const _channel = MethodChannel('org.fossdrop/updates');

class UpdateFailure implements Exception {
  const UpdateFailure(this.message);
  final String message;
}

class UpdateCancelled implements Exception {
  const UpdateCancelled();
}

class UpdateCancellation {
  bool _cancelled = false;
  final _clients = <HttpClient>{};
  void cancel() {
    _cancelled = true;
    for (final client in _clients.toList()) client.close(force: true);
  }

  void check() {
    if (_cancelled) throw const UpdateCancelled();
  }
}

class UpdateAsset {
  const UpdateAsset._(this.name, this.url, this.size, this.sha);
  final String name, sha;
  final Uri url;
  final int size;

  static UpdateAsset? _parse(Map asset, String tag) {
    final name = asset['name'], size = asset['size'], digest = asset['digest'];
    if (name is! String ||
        size is! int ||
        size <= 0 ||
        size > _maxApkBytes ||
        digest is! String ||
        !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest))
      return null;
    final expected = Uri(
      scheme: 'https',
      host: 'github.com',
      pathSegments: [
        '',
        ..._repository.substring(1).split('/'),
        'releases',
        'download',
        tag,
        name,
      ],
    );
    final link = asset['browser_download_url'];
    if (link is! String || Uri.tryParse(link) != expected) return null;
    return UpdateAsset._(name, expected, size, digest.substring(7));
  }
}

class AndroidRelease {
  const AndroidRelease._(
    this.version,
    this.label,
    this.full,
    this.apk,
    this.splits,
    this.abi,
    this.patch,
    this.sourceSha,
  );

  final int version;
  final String label;
  final UpdateAsset full, apk;
  final Map<String, UpdateAsset> splits;
  final String? abi, sourceSha;
  final UpdateAsset? patch;
  int get size => apk.size;
  String get sha => apk.sha;
  Uri get url => apk.url;

  static AndroidRelease? fromGitHub(
    Object? json,
    int installed, {
    List<String> abis = const [],
    String? sourceSha,
  }) {
    const invalid = UpdateFailure(
      'The latest release has no valid FossDrop Android APK.',
    );
    if (json is! Map ||
        json['draft'] != false ||
        json['prerelease'] != false ||
        json['assets'] is! List ||
        json['tag_name'] is! String) {
      throw invalid;
    }
    final tag = json['tag_name'] as String;
    if (tag.isEmpty || tag.length > 120) throw invalid;
    final candidates = (json['assets'] as List).whereType<Map>().where((asset) {
      final name = asset['name'];
      return name is String &&
          RegExp(r'^fossdrop-android-[1-9][0-9]{0,9}\.apk$').hasMatch(name);
    }).toList();
    if (candidates.length != 1) throw invalid;
    final name = candidates.single['name'] as String;
    final version = int.parse(
      name.substring('fossdrop-android-'.length, name.length - 4),
    );
    final full = UpdateAsset._parse(candidates.single, tag);
    if (version > 2100000000 || full == null) throw invalid;
    if (version <= installed) return null;
    final assets = (json['assets'] as List).whereType<Map>().toList();
    UpdateAsset? named(String name) {
      final matches = assets.where((a) => a['name'] == name).toList();
      return matches.length == 1
          ? UpdateAsset._parse(matches.single, tag)
          : null;
    }

    final splits = <String, UpdateAsset>{};
    for (final abi in const ['arm64-v8a', 'armeabi-v7a', 'x86_64']) {
      final split = named('fossdrop-android-$version-$abi.apk');
      if (split != null) splits[abi] = split;
    }
    String? selected;
    for (final abi in abis) {
      if (splits.containsKey(abi)) {
        selected = abi;
        break;
      }
    }
    final apk = splits[selected] ?? full;
    UpdateAsset? patch;
    if (sourceSha != null && RegExp(r'^[a-f0-9]{64}$').hasMatch(sourceSha)) {
      final candidate = named(
        'fossdrop-android-$installed-$version-${selected ?? 'universal'}-$sourceSha.fdpatch',
      );
      if (candidate != null && candidate.size < apk.size) patch = candidate;
    }
    return AndroidRelease._(
      version,
      tag,
      full,
      apk,
      Map.unmodifiable(splits),
      selected,
      patch,
      sourceSha,
    );
  }
}

class AndroidUpdates {
  String? _sourcePath;
  static final _latest = Uri.https(
    'api.github.com',
    '/repos$_repository/releases/latest',
  );

  Future<AndroidRelease?> check() async {
    final info = (await _channel.invokeMapMethod<String, Object>('info'))!;
    return _usingClient((client) async {
      final response = await _get(client, _latest, metadata: true);
      if (response.statusCode == HttpStatus.notFound) {
        throw const UpdateFailure(
          'No public FossDrop release is available yet.',
        );
      }
      _requireOk(response);
      const limit = 1024 * 1024;
      final bytes = <int>[];
      await for (final block in response.timeout(_networkTimeout)) {
        if (bytes.length + block.length > limit) {
          throw const UpdateFailure('GitHub returned too much release data.');
        }
        bytes.addAll(block);
      }
      final json = jsonDecode(utf8.decode(bytes));
      final installed = info['version'] as int;
      final abis = (info['abis'] as List?)?.cast<String>() ?? const <String>[];
      _sourcePath = info['sourcePath'] as String?;
      final release = AndroidRelease.fromGitHub(json, installed, abis: abis);
      if (release == null || _sourcePath == null) return release;
      // Hash only when a patch for this installed version is advertised.
      final prefix = 'fossdrop-android-$installed-${release.version}-';
      if ((json['assets'] as List).whereType<Map>().any(
        (a) =>
            a['name'] is String &&
            (a['name'] as String).startsWith(prefix) &&
            (a['name'] as String).endsWith('.fdpatch'),
      )) {
        try {
          final source = File(_sourcePath!);
          if (await source.length() > _maxApkBytes) return release;
          final sha = (await sha256.bind(source.openRead()).first).toString();
          return AndroidRelease.fromGitHub(
            json,
            installed,
            abis: abis,
            sourceSha: sha,
          );
        } on FileSystemException {
          /* Full download is still available. */
        }
      }
      return release;
    });
  }

  Future<void> download(
    AndroidRelease release,
    void Function(double) progress, {
    UpdateCancellation? cancellation,
    void Function(String)? status,
  }) async {
    final token = cancellation ?? UpdateCancellation();
    token.check();
    if (!await cleanup())
      throw const UpdateFailure('Finish the Android installer first.');
    final path = (await _channel.invokeMethod<String>('path', _args(release)))!;
    final apk = File(path);
    final staging = await apk.parent
        .create(recursive: true)
        .then((dir) => dir.createTemp('download-'));
    final part = File('${staging.path}/update.part');
    try {
      token.check();
      var patched = false;
      if (release.patch case final patch? when _sourcePath != null) {
        final delta = File('${staging.path}/update.fdpatch');
        try {
          status?.call('Downloading patch (${formatUpdateSize(patch.size)}).');
          await _download(patch, delta, progress, token);
          status?.call('Reconstructing and verifying the APK.');
          await applyApkPatch(
            base: File(_sourcePath!),
            patch: delta,
            output: part,
            size: release.size,
            sha: release.sha,
            baseSha: release.sourceSha!,
            checkCancelled: token.check,
          );
          patched = true;
        } catch (_) {
          token.check(); // A cancellation must never start a fallback download.
          if (await part.exists()) await part.delete();
          status?.call(
            'Patch unavailable or invalid. Downloading the complete APK (${formatUpdateSize(release.size)}).',
          );
        } finally {
          if (await delta.exists()) await delta.delete();
        }
      }
      if (!patched) await _download(release.apk, part, progress, token);
      token.check();
      await part.rename(path);
      token.check();
    } catch (_) {
      if (await apk.exists()) await apk.delete();
      token.check();
      rethrow;
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<void> _download(
    UpdateAsset asset,
    File part,
    void Function(double) progress,
    UpdateCancellation token,
  ) async {
    await _usingClient((client) async {
      token.check();
      final response = await _get(client, asset.url);
      _requireOk(response);
      if (response.contentLength >= 0 && response.contentLength != asset.size) {
        throw const UpdateFailure(
          'The download size does not match the GitHub release.',
        );
      }
      await _saveVerified(
        response.timeout(_networkTimeout),
        part,
        asset,
        progress,
        token.check,
      );
    }, cancellation: token);
  }

  Future<bool> cleanup() async =>
      (await _channel.invokeMethod<bool>('cleanup'))!;
  Future<bool> exists(AndroidRelease release) async =>
      (await _channel.invokeMethod<bool>('exists', _args(release)))!;

  Future<bool> install(AndroidRelease release) async {
    try {
      return (await _channel.invokeMethod<bool>('install', _args(release)))!;
    } catch (_) {
      await cleanup();
      rethrow;
    }
  }

  Map<String, Object> _args(AndroidRelease release) => {
    'version': release.version,
    'sha': release.sha,
  };

  static Future<T> _usingClient<T>(
    Future<T> Function(HttpClient) run, {
    UpdateCancellation? cancellation,
  }) async {
    final client = HttpClient()..connectionTimeout = _networkTimeout;
    cancellation?._clients.add(client);
    try {
      return await run(client);
    } finally {
      cancellation?._clients.remove(client);
      client.close(force: true);
    }
  }

  static Future<HttpClientResponse> _get(
    HttpClient client,
    Uri uri, {
    bool metadata = false,
  }) async {
    for (var redirects = 0; redirects <= 4; redirects++) {
      final hosts = metadata
          ? const {'api.github.com'}
          : const {
              'github.com',
              'release-assets.githubusercontent.com',
              'objects.githubusercontent.com',
            };
      if (uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443 ||
          !hosts.contains(uri.host)) {
        throw const UpdateFailure(
          'GitHub returned an unexpected update address.',
        );
      }
      final request = await client.getUrl(uri).timeout(_networkTimeout);
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'FossDrop Android updater',
      );
      request.headers.set(
        HttpHeaders.acceptHeader,
        metadata ? 'application/vnd.github+json' : 'application/octet-stream',
      );
      final response = await request.close().timeout(_networkTimeout);
      if (!const {301, 302, 303, 307, 308}.contains(response.statusCode))
        return response;
      final location = response.headers.value(HttpHeaders.locationHeader);
      // Cancel the redirect body rather than reading an unbounded response.
      await response.listen(null).cancel();
      if (location == null) break;
      uri = uri.resolve(location);
    }
    throw const UpdateFailure('GitHub returned too many update redirects.');
  }

  static void _requireOk(HttpClientResponse response) {
    if (response.statusCode != HttpStatus.ok) {
      throw UpdateFailure(
        'GitHub returned HTTP ${response.statusCode}. Try again later.',
      );
    }
  }
}

class _DigestOutput implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

Future<void> saveVerifiedApk(
  Stream<List<int>> bytes,
  File part,
  AndroidRelease release,
  void Function(double) progress,
) => _saveVerified(bytes, part, release.apk, progress, null);

Future<void> _saveVerified(
  Stream<List<int>> bytes,
  File part,
  UpdateAsset asset,
  void Function(double) progress,
  void Function()? checkCancelled,
) async {
  final digest = _DigestOutput();
  final hash = sha256.startChunkedConversion(digest);
  var received = 0;
  var reported = -1;
  final output = await part.open(mode: FileMode.write);
  try {
    await for (final block in bytes) {
      checkCancelled?.call();
      received += block.length;
      if (received > asset.size) {
        throw const UpdateFailure('The download exceeded the expected size.');
      }
      await output.writeFrom(block);
      hash.add(block);
      final percent = received * 100 ~/ asset.size;
      if (percent != reported) {
        reported = percent;
        progress(received / asset.size);
      }
    }
  } finally {
    try {
      await output.close();
    } finally {
      hash.close();
    }
  }
  if (received != asset.size || digest.value.toString() != asset.sha) {
    throw const UpdateFailure('The APK failed its size or SHA-256 check.');
  }
}

String formatUpdateSize(int bytes) =>
    '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MiB ($bytes bytes)';
