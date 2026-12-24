import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

/// These clients own every application HTTP connection, including sync and model
/// downloads. Dart otherwise consults host proxy settings and advertises its SDK
/// version before any provider-specific code gets to choose headers.
// All network adapters should enter this common policy rather than create
// independent default clients. This is an intentional product boundary,
// covering provider discovery, inference, speech, hosted sync and downloads.
// A connection policy change can affect every one of those features without
// touching their call sites; review the protection audit before changing it.
HttpClient privateClient({bool allowLocalModels = false}) => HttpClient()
  ..userAgent = 'Keep'
  ..findProxy = ((_) => 'DIRECT')
  ..connectionFactory = (uri, _, _) => _connect(uri, allowLocalModels);

bool localModelHost(String host) {
  final ip = InternetAddress.tryParse(host);
  if (ip == null) return host == 'localhost';
  final b = ip.rawAddress;
  return ip.isLoopback ||
      (b.length == 4
          ? b[0] == 10 ||
                b[0] == 192 && b[1] == 168 ||
                b[0] == 172 && b[1] >= 16 && b[1] <= 31
          : (b[0] & 0xfe) == 0xfc || ip.isLinkLocal);
}

bool _publicAddress(InternetAddress ip) {
  final b = ip.rawAddress;
  if (b.length == 16) {
    // Global unicast only. Translation, mapped IPv4 and 6to4 could otherwise
    // smuggle a private IPv4 destination through a globally-shaped literal.
    return (b[0] & 0xe0) == 0x20 &&
        !(b[0] == 0x20 &&
            (b[1] == 2 ||
                b[1] == 1 && (b[2] < 2 || b[2] == 0x0d && b[3] == 0xb8)));
  }
  return !localModelHost(ip.address) &&
      !ip.isLinkLocal &&
      !ip.isMulticast &&
      b[0] != 0 &&
      b[0] < 224 &&
      !(b[0] == 100 && b[1] >= 64 && b[1] <= 127) &&
      !(b[0] == 192 &&
          (b[1] == 0 && (b[2] == 0 || b[2] == 2) ||
              b[1] == 88 && b[2] == 99)) &&
      !(b[0] == 198 &&
          (b[1] == 18 || b[1] == 19 || b[1] == 51 && b[2] == 100)) &&
      !(b[0] == 203 && b[1] == 0 && b[2] == 113);
}

Future<ConnectionTask<Socket>> _connect(Uri uri, bool allowLocalModels) async {
  final local = allowLocalModels && localModelHost(uri.host);
  if (!local && (uri.scheme != 'https' || uri.port != 443)) {
    throw const FormatException('Public services require HTTPS on port 443.');
  }
  final literal = InternetAddress.tryParse(uri.host);
  final ips = literal == null
      ? await InternetAddress.lookup(
          uri.host,
        ).timeout(const Duration(seconds: 10))
      : [literal];
  final candidates = ips
      .where(
        (ip) => local
            ? (uri.host != 'localhost' || ip.isLoopback)
            : _publicAddress(ip),
      )
      .toList();
  if (candidates.isEmpty) {
    throw const FormatException(
      'The configured host did not resolve to an allowed destination.',
    );
  }
  // Connect to the checked numeric result. Re-resolving a name here would
  // discard the address decision. TLS still authenticates the original name.
  bool cancelled = false;
  Socket? opened;
  Future<Socket> connect() async {
    for (final ip in candidates) {
      if (cancelled) throw const SocketException('Connection cancelled.');
      try {
        opened = await Socket.connect(
          ip,
          uri.port,
          timeout: const Duration(seconds: 5),
        );
      } on SocketException {
        // Retain the final socket error for diagnosis after trying the allowed
        // addresses. A connection failure does not authorize a second DNS lookup
        // or a broader destination.
        if (ip == candidates.last) rethrow;
        continue;
      }
      // secure detaches the TCP socket. If the handshake outlives a
      // timeout or Stop, close the newly returned socket as well.
      if (!cancelled && uri.scheme == 'https') {
        opened = await SecureSocket.secure(opened!, host: uri.host);
      }
      if (cancelled) {
        opened!.destroy();
        throw const SocketException('Connection cancelled.');
      }
      return opened!;
    }
    throw const SocketException('No reachable address.');
  }

  return ConnectionTask.fromSocket(connect(), () {
    cancelled = true;
    opened?.destroy();
  });
}

bool isRouterHost(Uri uri) =>
    uri.scheme == 'https' && uri.port == 443 && hostUnder(uri, 'openrouter.ai');

/// Whether [uri] points at [domain] or one of its subdomains.
bool hostUnder(Uri uri, String domain) {
  final host = uri.host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  return host == domain || host.endsWith('.$domain');
}

typedef WireCredential = ({Uri origin, String header, String value});

/// Callers supply intent here once, before writing any body bytes. Dart can
/// start sending headers on the first add(), so filtering at close() is late.
/// The transport builds its own headers. Provider files cannot inject any.
Future<HttpClientRequest> privateRequest(
  HttpClient client,
  String method,
  Uri uri, {
  WireCredential? credential,
  bool json = false,
  bool etag = false,
  String? match,
  bool anthropic = false,
  bool routerMetadata = false,
}) async {
  if (uri.userInfo.isNotEmpty || uri.hasFragment) {
    throw const FormatException(
      'Remove credentials and fragments from the endpoint.',
    );
  }
  if (credential != null) {
    final local =
        uri.host == 'localhost' ||
        InternetAddress.tryParse(uri.host)?.isLoopback == true;
    if (uri.origin != credential.origin.origin ||
        (uri.scheme != 'https' && !(uri.scheme == 'http' && local))) {
      throw StateError(
        'A credential requires HTTPS to its configured origin, or loopback on this device.',
      );
    }
    if (!const {
          'authorization',
          'x-api-key',
          'x-goog-api-key',
        }.contains(credential.header.toLowerCase()) ||
        credential.value.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw const FormatException('Invalid service credential.');
    }
  }
  final req = await client.openUrl(method, uri);
  req.followRedirects = false;
  if (json) req.headers.contentType = ContentType.json;
  if (etag) req.headers.set('X-Firebase-ETag', 'true');
  if (match != null) req.headers.set('If-Match', match);
  if (anthropic) req.headers.set('anthropic-version', '2023-06-01');
  if (isRouterHost(uri) && uri.host.toLowerCase() == 'openrouter.ai') {
    req.headers.set('X-Title', 'Keep');
    req.headers.set('X-OpenRouter-Title', 'Keep');
    req.headers.set('HTTP-Referer', 'https://keep.local/app');
    if (routerMetadata) req.headers.set('X-OpenRouter-Metadata', 'enabled');
  }
  if (credential != null) req.headers.set(credential.header, credential.value);
  return req;
}

// The caller owns the client and closes its sockets on failure. Connection
// timeout covers opening a socket. A CDN can also accept the connection and
// then stall before headers or before the end of a redirect. Bound each of
// those waits. A model body can take much longer with steady progress.
// Each redirect starts a fresh credential-free GET. Nothing here checks what
// arrives: the model installer compares its file with the digest pinned in
// Keep, and the update check (updates.dart) only reads a small record.
Future<HttpClientResponse> publicDownload(HttpClient client, Uri uri) async {
  const wait = Duration(minutes: 2);
  for (var hop = 0; hop <= 5; hop++) {
    if (uri.scheme != 'https') {
      throw const FormatException('Downloads require HTTPS.');
    }
    final request = await privateRequest(client, 'GET', uri);
    final response = await request.close().timeout(wait);
    if (!response.isRedirect) return response;
    final location = response.headers.value(HttpHeaders.locationHeader);
    await response.drain<void>().timeout(wait);
    if (location == null) {
      throw const FormatException('Download redirect has no location.');
    }
    uri = uri.resolve(location);
  }
  throw const FormatException('Too many download redirects.');
}

Future<Object?> boundedJson(HttpClientResponse response, int limit) async =>
    jsonDecode(utf8.decode(await boundedBytes(response, limit)));

Future<Uint8List> boundedBytes(HttpClientResponse response, int limit) async {
  final buffer = BytesBuilder(copy: false);
  await for (final block in response.timeout(const Duration(seconds: 20))) {
    if (buffer.length + block.length > limit) {
      throw const FormatException(
        'The service response exceeds its size limit.',
      );
    }
    buffer.add(block);
  }
  return buffer.takeBytes();
}
