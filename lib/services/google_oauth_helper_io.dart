import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

bool get isDesktopLoopbackSupported =>
    !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

/// Escapes untrusted text before it is interpolated into the callback HTML.
String _escapeHtml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');

/// Starts a temporary localhost HTTP callback server on desktop platforms so
/// Google OAuth redirects back cleanly on Windows/macOS/Linux.
Future<bool> signInWithGoogleDesktopLoopback(SupabaseClient client) async {
  // Bind IPv4 loopback and also attempt IPv6 loopback on the same port in case
  // Windows resolves `localhost` to ::1 before 127.0.0.1.
  final serverV4 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  HttpServer? serverV6;
  try {
    serverV6 = await HttpServer.bind(InternetAddress.loopbackIPv6, serverV4.port);
  } catch (_) {
    serverV6 = null;
  }

  final redirectUrl = 'http://localhost:${serverV4.port}/callback';
  final completer = Completer<bool>();
  StreamSubscription<HttpRequest>? subV4;
  StreamSubscription<HttpRequest>? subV6;

  Future<void> cleanup() async {
    await subV4?.cancel();
    await subV6?.cancel();
    await serverV4.close(force: true);
    await serverV6?.close(force: true);
  }

  Future<void> handleRequest(HttpRequest request) async {
    try {
      if (request.uri.path == '/callback' || request.uri.path == '/token') {
        final qp = request.uri.queryParameters;
        final errorMsg = qp['error_description'] ?? qp['error'];
        final hasCode = qp.containsKey('code');
        final refreshToken = qp['refresh_token'];

        // If neither code nor error nor refresh_token is in query params,
        // the provider may have returned tokens in the URL #fragment (implicit flow).
        // Serve a tiny JS bridge to forward location.hash to /token.
        if (request.uri.path == '/callback' &&
            !hasCode &&
            errorMsg == null &&
            refreshToken == null) {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(
              '<html><body style="font-family:sans-serif;background:#061617;color:#F0FDFA;padding:40px;text-align:center;">'
              '<p>Memproses sesi Google...</p>'
              '<script>'
              'const hash = window.location.hash ? window.location.hash.substring(1) : "";'
              'if (hash) { window.location.replace("/token?" + hash); }'
              'else { document.body.innerHTML = "<h2>Login Google Tidak Lengkap</h2><p>Tidak ada kode otorisasi. Periksa Redirect URLs di Supabase.</p>"; }'
              '</script></body></html>',
            );
          await request.response.close();
          return;
        }

        bool ok = false;
        String? failureReason = errorMsg;

        if (errorMsg == null) {
          if (hasCode) {
            await client.auth.getSessionFromUrl(request.requestedUri);
            ok = client.auth.currentSession != null;
          } else if (refreshToken != null && refreshToken.isNotEmpty) {
            await client.auth.setSession(refreshToken);
            ok = client.auth.currentSession != null;
          }
        }

        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.html
          ..write(
            ok
                ? '<html><body style="font-family:sans-serif;background:#061617;color:#F0FDFA;padding:40px;text-align:center;">'
                  '<h2 style="color:#5EEAD4;">Login Google Berhasil!</h2>'
                  '<p>Sesi terautentikasi. Anda dapat menutup tab browser ini dan kembali ke aplikasi RentDesk.</p></body></html>'
                : '<html><body style="font-family:sans-serif;background:#061617;color:#F0FDFA;padding:40px;text-align:center;">'
                  '<h2 style="color:#EF4444;">Login Google Gagal</h2>'
                  '<p>${_escapeHtml(failureReason ?? "Sesi tidak diterima. Pastikan http://localhost:** terdaftar di Supabase Redirect URLs.")}</p></body></html>',
          );
        await request.response.close();

        if (!completer.isCompleted) {
          completer.complete(ok);
        }
        await cleanup();
      } else {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
    } catch (e) {
      debugPrint('Desktop Google OAuth callback error: $e');
      try {
        request.response
          ..statusCode = HttpStatus.internalServerError
          ..headers.contentType = ContentType.html
          ..write(
            '<html><body style="font-family:sans-serif;background:#061617;color:#F0FDFA;padding:40px;text-align:center;">'
            '<h2 style="color:#EF4444;">Terjadi Kesalahan OAuth</h2><p>${_escapeHtml(e.toString())}</p></body></html>',
          );
        await request.response.close();
      } catch (_) {}
      if (!completer.isCompleted) {
        completer.complete(false);
      }
      await cleanup();
    }
  }

  subV4 = serverV4.listen(handleRequest);
  subV6 = serverV6?.listen(handleRequest);

  try {
    final launched = await client.auth.signInWithOAuth(
      OAuthProvider.google,
      redirectTo: redirectUrl,
      queryParams: const {'prompt': 'select_account'},
    );
    if (!launched) {
      await cleanup();
      return false;
    }

    return await completer.future.timeout(
      const Duration(minutes: 2),
      onTimeout: () async {
        await cleanup();
        return false;
      },
    );
  } catch (e) {
    await cleanup();
    rethrow;
  }
}
