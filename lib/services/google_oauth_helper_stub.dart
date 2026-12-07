import 'package:supabase_flutter/supabase_flutter.dart';

bool get isDesktopLoopbackSupported => false;

Future<bool> signInWithGoogleDesktopLoopback(SupabaseClient client) async {
  throw UnsupportedError('Desktop loopback OAuth is only supported on IO platforms.');
}
