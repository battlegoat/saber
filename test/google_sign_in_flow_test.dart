import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis_auth/auth_io.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:saber/data/sync/google_sign_in_flow.dart';

/// No Flutter test binding here: it blocks the real requests to the
/// sign-in server that stand in for the browser.
void main() {
  final browser = IOClient();
  tearDownAll(browser.close);

  /// Starts signing in. `google` answers the request for credentials.
  Future<({Uri url, Uri redirect, Future<AccessCredentials> result})> start({
    required Future<http.Response> Function(http.Request) google,
    Future<void> Function()? waitUntilInFront,
  }) async {
    final opened = Completer<Uri>();
    final result = GoogleSignInFlow(
      clientId: ClientId('id', 'secret'),
      scopes: ['scope'],
      client: MockClient(google),
      openBrowser: opened.complete,
      waitUntilInFront: waitUntilInFront ?? () async {},
      retryDelay: Duration.zero,
    ).run();
    result.ignore();
    final url = await opened.future;
    return (
      url: url,
      redirect: Uri.parse(url.queryParameters['redirect_uri']!),
      result: result,
    );
  }

  Uri reply(Uri url, Uri redirect, Map<String, String> query) =>
      redirect.replace(
        queryParameters: {'state': url.queryParameters['state']!, ...query},
      );

  http.Response credentials() => http.Response(
    jsonEncode({
      'access_token': 'access',
      'refresh_token': 'refresh',
      'token_type': 'Bearer',
      'expires_in': 3600,
      'scope': 'scope',
    }),
    200,
    headers: {'content-type': 'application/json'},
  );

  test('answers the browser, then waits for Saber to be in front', () async {
    final inFront = Completer<void>();
    final requests = <http.Request>[];
    final flow = await start(
      google: (request) async {
        requests.add(request);
        return credentials();
      },
      waitUntilInFront: () => inFront.future,
    );

    final page = await browser.get(
      reply(flow.url, flow.redirect, {'code': 'abc'}),
    );
    expect(page.statusCode, 200);
    expect(page.body, contains('Go back to Saber'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(requests, isEmpty, reason: 'there is no internet in the background');

    inFront.complete();
    expect((await flow.result).refreshToken, 'refresh');
    final sent = requests.single.bodyFields;
    expect(sent['code'], 'abc');
    expect(sent['redirect_uri'], flow.url.queryParameters['redirect_uri']);
    // Google checks the verifier against the challenge in the first URL.
    expect(
      base64UrlEncode(
        sha256.convert(ascii.encode(sent['code_verifier']!)).bytes,
      ).replaceAll('=', ''),
      flow.url.queryParameters['code_challenge'],
    );
  });

  test('tries again while the connection comes back', () async {
    var attempts = 0;
    final flow = await start(
      google: (_) async {
        if (++attempts < 3) throw const SocketException('Failed host lookup');
        return credentials();
      },
    );
    await browser.get(reply(flow.url, flow.redirect, {'code': 'abc'}));
    expect((await flow.result).refreshToken, 'refresh');
    expect(attempts, 3);
  });

  test('gives up if Google refuses, without retrying', () async {
    var attempts = 0;
    final flow = await start(
      google: (_) async {
        attempts++;
        return http.Response(
          '{"error": "invalid_grant"}',
          400,
          headers: {'content-type': 'application/json'},
        );
      },
    );
    await browser.get(reply(flow.url, flow.redirect, {'code': 'abc'}));
    await expectLater(flow.result, throwsException);
    expect(attempts, 1);
  });

  test('ignores requests that are not from Google', () async {
    final flow = await start(google: (_) async => credentials());
    final icon = await browser.get(flow.redirect.resolve('/favicon.ico'));
    expect(icon.statusCode, 404);
    final forged = await browser.get(
      flow.redirect.replace(queryParameters: {'state': 'x', 'code': 'bad'}),
    );
    expect(forged.statusCode, 404);

    await browser.get(reply(flow.url, flow.redirect, {'code': 'abc'}));
    expect((await flow.result).refreshToken, 'refresh');
  });

  test('says so if access is refused', () async {
    final flow = await start(google: (_) async => credentials());
    final page = await browser.get(
      reply(flow.url, flow.redirect, {'error': 'access_denied'}),
    );
    expect(page.statusCode, 200);
    await expectLater(flow.result, throwsA(isA<UserConsentException>()));
  });
}
