// SPDX-License-Identifier: Apache-2.0
// In-memory HTTP routing for updater tests and the disposable AOSP entry points.
import 'dart:async';
import 'dart:io';

class UpdateNetwork extends HttpOverrides {
  UpdateNetwork(this.response);
  final UpdateResponse Function(Uri) response;
  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(response);
}

class _Client implements HttpClient {
  _Client(this.response);
  final UpdateResponse Function(Uri) response;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _Request(response(url));
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.response);
  final UpdateResponse response;
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Headers implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class UpdateResponse extends Stream<List<int>> implements HttpClientResponse {
  UpdateResponse(
    this.stream,
    this.contentLength, {
    this.statusCode = HttpStatus.ok,
  });
  final Stream<List<int>> stream;
  @override
  final int contentLength;
  @override
  final int statusCode;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
