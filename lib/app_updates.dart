// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

const _repository = '/Skyspeedy/Fossdrop';
const _maxApkBytes = 256 * 1024 * 1024;
const _networkTimeout = Duration(seconds: 30);
const _channel = MethodChannel('org.fossdrop/updates');

class UpdateFailure implements Exception {
  const UpdateFailure(this.message);
  final String message;
}

class AndroidRelease {
  const AndroidRelease._(
    this.version,
    this.label,
    this.url,
    this.size,
    this.sha,
  );

  final int version, size;
  final String label, sha;
  final Uri url;

  static AndroidRelease? fromGitHub(Object? json, int installed) {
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
    final asset = candidates.single;
    final name = asset['name'] as String;
    final version = int.parse(
      name.substring('fossdrop-android-'.length, name.length - 4),
    );
    final size = asset['size'];
    final digest = asset['digest'];
    final link = asset['browser_download_url'];
    final url = link is String ? Uri.tryParse(link) : null;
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
    if (version > 2100000000 ||
        size is! int ||
        size <= 0 ||
        size > _maxApkBytes ||
        digest is! String ||
        !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest) ||
        url != expected) {
      throw invalid;
    }
    return version > installed
        ? AndroidRelease._(version, tag, expected, size, digest.substring(7))
        : null;
  }
}

class AndroidUpdates {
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
      return AndroidRelease.fromGitHub(
        jsonDecode(utf8.decode(bytes)),
        info['version'] as int,
      );
    });
  }

  Future<void> download(
    AndroidRelease release,
    void Function(double) progress,
  ) async {
    final path = (await _channel.invokeMethod<String>('path', _args(release)))!;
    final apk = File(path);
    final staging = await apk.parent
        .create(recursive: true)
        .then((dir) => dir.createTemp('download-'));
    final part = File('${staging.path}/update.part');
    try {
      await _usingClient((client) async {
        final response = await _get(client, release.url);
        _requireOk(response);
        if (response.contentLength >= 0 &&
            response.contentLength != release.size) {
          throw const UpdateFailure(
            'The download size does not match the GitHub release.',
          );
        }
        await saveVerifiedApk(
          response.timeout(_networkTimeout),
          part,
          release,
          progress,
        );
        await part.rename(path);
      });
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<bool> install(AndroidRelease release) async =>
      (await _channel.invokeMethod<bool>('install', _args(release)))!;

  Map<String, Object> _args(AndroidRelease release) => {
    'version': release.version,
    'sha': release.sha,
  };

  static Future<T> _usingClient<T>(Future<T> Function(HttpClient) run) async {
    final client = HttpClient()..connectionTimeout = _networkTimeout;
    try {
      return await run(client);
    } finally {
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
) async {
  final digest = _DigestOutput();
  final hash = sha256.startChunkedConversion(digest);
  var received = 0;
  var reported = -1;
  final output = await part.open(mode: FileMode.write);
  try {
    await for (final block in bytes) {
      received += block.length;
      if (received > release.size) {
        throw const UpdateFailure('The download exceeded the expected size.');
      }
      await output.writeFrom(block);
      hash.add(block);
      final percent = received * 100 ~/ release.size;
      if (percent != reported) {
        reported = percent;
        progress(received / release.size);
      }
    }
  } finally {
    try {
      await output.close();
    } finally {
      hash.close();
    }
  }
  if (received != release.size || digest.value.toString() != release.sha) {
    throw const UpdateFailure('The APK failed its size or SHA-256 check.');
  }
}
