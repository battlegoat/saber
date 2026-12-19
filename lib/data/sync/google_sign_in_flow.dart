import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:googleapis_auth/auth_io.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';

/// Signs in to Google through the browser, which Google sends back to a
/// small web server on this device.
///
/// googleapis_auth has the same flow, but it contacts Google while the
/// browser is still in front. Android cuts off a background app's internet
/// after about 5 seconds, so that failed for anyone who took longer to
/// allow access. Here the browser is answered straight away, and Google is
/// only contacted once the user is back in Saber.
class GoogleSignInFlow {
  new({
    required this.clientId,
    required this.scopes,
    required this.client,
    required this.openBrowser,
    this.waitUntilInFront = waitUntilAppInFront,
    this.retryDelay = const Duration(seconds: 1),
  });

  static final log = Logger('GoogleSignInFlow');

  final ClientId clientId;
  final List<String> scopes;
  final http.Client client;
  final void Function(Uri url) openBrowser;
  final Future<void> Function() waitUntilInFront;
  final Duration retryDelay;

  /// The connection can take a moment to return after coming back to Saber.
  static const maxAttempts = 5;

  Future<AccessCredentials> run() async {
    final server = await HttpServer.bind('localhost', 0);
    final String code;
    final redirectUrl = 'http://localhost:${server.port}';
    final codeVerifier = _randomString(96);
    try {
      final state = _randomString(24);
      openBrowser(
        const GoogleAuthEndpoints().authorizationEndpoint.replace(
          queryParameters: {
            'client_id': clientId.identifier,
            'response_type': 'code',
            'redirect_uri': redirectUrl,
            'scope': scopes.join(' '),
            'code_challenge': _withoutPadding(
              sha256.convert(ascii.encode(codeVerifier)).bytes,
            ),
            'code_challenge_method': 'S256',
            'access_type': 'offline',
            'state': state,
          },
        ),
      );
      code = await _waitForCode(server, state);
    } finally {
      await server.close();
    }

    await waitUntilInFront();
    return _exchange(code, redirectUrl, codeVerifier);
  }

  /// Waits for Google's reply, ignoring any other request
  /// (e.g. the browser asking for an icon).
  Future<String> _waitForCode(HttpServer server, String state) async {
    await for (final request in server) {
      final query = request.uri.queryParameters;
      final code = query['code'] ?? '';
      final error = query['error'];
      if (request.method != 'GET' ||
          query['state'] != state ||
          (code.isEmpty && error == null)) {
        request.response.statusCode = HttpStatus.notFound;
        await _close(request.response);
        continue;
      }

      request.response.headers.contentType = ContentType.html;
      request.response.write(
        _page(
          error == null
              ? 'Go back to Saber to finish signing in'
              : "Saber wasn't given access",
        ),
      );
      await _close(request.response);
      if (error != null) throw UserConsentException(error);
      return code;
    }
    throw StateError('The sign-in server closed');
  }

  /// The browser may have gone away, which doesn't matter.
  static Future<void> _close(HttpResponse response) async {
    try {
      await response.close();
    } catch (e) {
      log.info('Failed to answer the browser: $e');
    }
  }

  Future<AccessCredentials> _exchange(
    String code,
    String redirectUrl,
    String codeVerifier,
  ) async {
    for (var attempt = 1; ; attempt++) {
      try {
        return await obtainAccessCredentialsViaCodeExchange(
          client,
          clientId,
          code,
          redirectUrl: redirectUrl,
          codeVerifier: codeVerifier,
        );
      } on Exception catch (e) {
        final isNetworkError = e is http.ClientException || e is IOException;
        if (!isNetworkError || attempt >= maxAttempts) rethrow;
        log.info('No connection to Google yet (attempt $attempt): $e');
        await Future<void>.delayed(retryDelay);
        await waitUntilInFront();
      }
    }
  }

  /// On a phone or tablet, completes once Saber is the app in front.
  static Future<void> waitUntilAppInFront() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == .resumed) return;
    final resumed = Completer<void>();
    final listener = AppLifecycleListener(
      onResume: () {
        if (!resumed.isCompleted) resumed.complete();
      },
    );
    try {
      await resumed.future;
    } finally {
      listener.dispose();
    }
  }

  static String _randomString(int bytes) {
    final random = Random.secure();
    return _withoutPadding([
      for (var i = 0; i < bytes; i++) random.nextInt(256),
    ]);
  }

  static String _withoutPadding(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  static String _page(String message) =>
      '''
<!DOCTYPE html>
<html>
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Saber</title>
  </head>
  <body style="font-family: sans-serif; text-align: center; padding: 3em 1em">
    <h2>$message</h2>
    <p>You can close this page.</p>
  </body>
</html>''';
}
