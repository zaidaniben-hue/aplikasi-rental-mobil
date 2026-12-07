import 'dart:typed_data';

import 'package:rentdesk/services/local_cache_service.dart';
import 'package:rentdesk/services/local_key_store.dart';

/// Deterministic 256-bit key so encrypted cache round-trips work in unit tests
/// without touching platform keystores.
final Uint8List testCacheKey =
    Uint8List.fromList(List<int>.generate(32, (i) => i + 1));

LocalCacheService createTestLocalCacheService() =>
    LocalCacheService(keyStore: FixedLocalKeyStore(testCacheKey));
