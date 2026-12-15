import '../../data/local/isar_database_manager.dart';
import '../../data/local/metrics_buffer_manager.dart';
import 'orientation_service.dart';
import 'screen_update_notifier.dart';
import 'secure_storage_service.dart';

class ScreenCommandHandler {
  static Map<String, dynamic>? buildPingResponse(Map<String, dynamic> data) {
    final timestampStr = data['timestamp']?.toString();
    if (timestampStr == null) return null;
    final reqTime = DateTime.tryParse(timestampStr);
    final latencyMs =
        reqTime != null ? DateTime.now().difference(reqTime).inMilliseconds : 0;
    return {
      'timestamp': timestampStr,
      'latency': latencyMs,
      'diagnostics': {
        'platform': 'android',
        'timestamp': DateTime.now().toIso8601String(),
      },
    };
  }

  static Future<void> handleScreenUpdated(Map<String, dynamic> payload) async {
    final rawOrientation = OrientationService.extractFromPayload(payload);
    if (rawOrientation != null) {
      await OrientationService.applyOrientation(rawOrientation);
    }

    final screenName = payload['screenName']?.toString();
    final venue = payload['venue'];
    if (screenName != null || venue is Map) {
      final secureStorage = SecureStorageService();
      final existing = await secureStorage.getScreenDetails();
      final venueMap =
          venue is Map ? Map<String, dynamic>.from(venue) : <String, dynamic>{};
      final nextScreenName = screenName ?? existing['screenName']!;
      final nextVenueName =
          venueMap['name']?.toString() ?? existing['venueName']!;
      final address = venueMap['address']?.toString() ?? '';
      final city = venueMap['city']?.toString() ?? '';
      final combinedAddress =
          [address, city].where((part) => part.trim().isNotEmpty).join(', ');
      await secureStorage.saveScreenDetails(
        nextScreenName,
        nextVenueName,
        combinedAddress.isNotEmpty
            ? combinedAddress
            : existing['venueAddress']!,
      );
    }

    final config = payload['config'];
    if (config is Map && config['metricsUploadBatchSize'] != null) {
      final batchSize = (config['metricsUploadBatchSize'] as num?)?.toInt();
      if (batchSize != null && batchSize >= 1) {
        await IsarDatabaseManager.updateMetricsBatchSize(batchSize);
        MetricsBufferManager.syncStateVersion.value++;
      }
    }

    ScreenUpdateNotifier.notify(payload);
  }

  static Future<void> handleConfigUpdated(Map<String, dynamic> data) async {
    final batchSize = (data['metricsUploadBatchSize'] as num?)?.toInt();
    if (batchSize != null && batchSize >= 1) {
      final secureStorage = SecureStorageService();
      await IsarDatabaseManager.updateMetricsBatchSize(
        batchSize,
        screenId: await secureStorage.getScreenId(),
        screenToken: await secureStorage.getScreenToken(),
      );
      MetricsBufferManager.syncStateVersion.value++;
    }
  }
}
