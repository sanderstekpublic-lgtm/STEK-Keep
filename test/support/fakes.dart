// The data folder and key store of a test: never the owner's.
import 'dart:io';

import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart' show Fake;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class TempPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String root;
  TempPaths(this.root);
  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
  @override
  Future<String?> getApplicationCachePath() async => '$root/temp';
  @override
  Future<String?> getTemporaryPath() async => '$root/temp';
}

class MemoryStore extends FlutterSecureStoragePlatform
    with MockPlatformInterfaceMixin {
  final values = <String, String>{};
  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async => values[key] = value;
  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async => values[key];
  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async => values.remove(key);
  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) async => Map.of(values);
  @override
  Future<void> deleteAll({required Map<String, String> options}) async =>
      values.clear();
  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) async => values.containsKey(key);
}

/// A stage folder Windows refuses to delete, as when a handle on the staged
/// file is still open. Every other call reaches the real folder.
class HeldStage extends Fake implements Directory {
  final Directory real;
  HeldStage(this.real);
  @override
  String get path => real.path;
  @override
  Future<Directory> create({bool recursive = false}) async {
    await real.create(recursive: recursive);
    return this;
  }

  @override
  Future<bool> exists() => real.exists();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw FileSystemException(
        'Deletion failed',
        path,
        const OSError('The file is being used by another process', 32),
      );
}

/// Answers one public host from a server on this machine. Keep's connection
/// policy opens every socket through connectionFactory. For [host] this
/// replaces that socket with a plain one to the loopback server, and
/// HttpClient sends the request unencrypted over it, since it uses a
/// factory's socket as given. Every other destination keeps the policy's own
/// connection.
class ServedHere extends HttpOverrides {
  final String host;
  final int port;
  ServedHere(this.host, this.port);
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _HereClient(super.createHttpClient(context), host, port);
}

class _HereClient extends Fake implements HttpClient {
  final HttpClient _inner;
  final String _host;
  final int _port;
  _HereClient(this._inner, this._host, this._port);
  @override
  set userAgent(String? value) => _inner.userAgent = value;
  @override
  set findProxy(String Function(Uri url)? f) => _inner.findProxy = f;
  @override
  set connectionTimeout(Duration? value) => _inner.connectionTimeout = value;
  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(
      Uri url,
      String? proxyHost,
      int? proxyPort,
    )?
    f,
  ) => _inner.connectionFactory = f == null
      ? null
      : (url, host, port) => url.host == _host
            ? Socket.startConnect(InternetAddress.loopbackIPv4, _port)
            : f(url, host, port);
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _inner.openUrl(method, url);
  @override
  void close({bool force = false}) => _inner.close(force: force);
}
