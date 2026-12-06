import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'supabase_service.dart';

/// Monitors network reachability to Supabase so the app detects transitions
/// between underground/garage dead zones and online connectivity.
class ConnectivityService {
  final Future<bool> Function()? _customProbe;
  Timer? _timer;
  bool _isOnline = true;
  bool get isOnline => _isOnline;

  ConnectivityService({Future<bool> Function()? customProbe}) : _customProbe = customProbe;

  Future<bool> checkOnline() async {
    if (_customProbe != null) {
      _isOnline = await _customProbe();
      return _isOnline;
    }

    final url = SupabaseService().supabaseUrl;
    final key = SupabaseService().supabaseAnonKey;
    if (url == null || url.isEmpty) {
      _isOnline = false;
      return false;
    }

    try {
      final uri = Uri.parse('$url/rest/v1/');
      final response = await http
          .head(
            uri,
            headers: {
              if (key != null && key.isNotEmpty) 'apikey': key,
            },
          )
          .timeout(const Duration(seconds: 3));
      _isOnline = response.statusCode < 500;
    } catch (e) {
      debugPrint('Connectivity probe offline: $e');
      _isOnline = false;
    }
    return _isOnline;
  }

  void startMonitoring({
    Duration interval = const Duration(seconds: 15),
    required void Function(bool isOnline) onStatusChanged,
  }) {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) async {
      final prev = _isOnline;
      final current = await checkOnline();
      if (current != prev) {
        onStatusChanged(current);
      }
    });
  }

  void stopMonitoring() {
    _timer?.cancel();
    _timer = null;
  }
}
