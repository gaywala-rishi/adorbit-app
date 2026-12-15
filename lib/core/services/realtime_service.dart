import 'package:flutter/foundation.dart';
import 'ably_service.dart';
import 'socket_service.dart';

class RealtimeService {
  static final RealtimeService _instance = RealtimeService._internal();
  factory RealtimeService() => _instance;
  RealtimeService._internal();

  static const String _configuredProvider = String.fromEnvironment(
    'REALTIME_PROVIDER',
    defaultValue: kReleaseMode ? 'ably' : 'socket',
  );

  static bool get useAbly {
    if (kIsWeb || defaultTargetPlatform == TargetPlatform.windows) {
      // ably_flutter supports Android/iOS/macOS; keep Socket.IO on Web/Windows
      return false;
    }
    return _configuredProvider.toLowerCase() == 'ably';
  }

  bool get isConnected =>
      useAbly ? AblyService().isConnected : SocketService().isConnected;

  void initPairingSocket({
    required String serialNumber,
    required Function(String screenId, String token, String? orientation)
        onPaired,
  }) {
    if (useAbly) {
      AblyService().initPairingSocket(
        serialNumber: serialNumber,
        onPaired: onPaired,
      );
      return;
    }
    SocketService().initPairingSocket(
      serialNumber: serialNumber,
      onPaired: onPaired,
    );
  }

  void initAuthenticatedSocket({
    required String token,
    Function()? onSyncCommand,
    Function()? onRebootCommand,
    Function(Map<String, dynamic> data)? onScreenUpdated,
  }) {
    if (useAbly) {
      AblyService().initAuthenticatedSocket(
        token: token,
        onSyncCommand: onSyncCommand,
        onRebootCommand: onRebootCommand,
        onScreenUpdated: onScreenUpdated,
      );
      return;
    }
    SocketService().initAuthenticatedSocket(
      token: token,
      onSyncCommand: onSyncCommand,
      onRebootCommand: onRebootCommand,
      onScreenUpdated: onScreenUpdated,
    );
  }

  void emitTelemetry(Map<String, dynamic> vitals) {
    if (useAbly) {
      AblyService().emitTelemetry(vitals);
      return;
    }
    SocketService().emitTelemetry(vitals);
  }

  void emitPlaybackState({
    required String regionId,
    required String contentId,
    String? campaignId,
    String? scheduleId,
    String? nextContentId,
    String? nextCampaignId,
    int? durationSeconds,
    int? playlistIndex,
  }) {
    if (useAbly) {
      AblyService().emitPlaybackState(
        regionId: regionId,
        contentId: contentId,
        campaignId: campaignId,
        scheduleId: scheduleId,
        nextContentId: nextContentId,
        nextCampaignId: nextCampaignId,
        durationSeconds: durationSeconds,
        playlistIndex: playlistIndex,
      );
      return;
    }
    SocketService().emitPlaybackState(
      regionId: regionId,
      contentId: contentId,
      campaignId: campaignId,
      scheduleId: scheduleId,
      nextContentId: nextContentId,
      nextCampaignId: nextCampaignId,
      durationSeconds: durationSeconds,
      playlistIndex: playlistIndex,
    );
  }

  void dispose() {
    if (useAbly) {
      AblyService().dispose();
      return;
    }
    SocketService().dispose();
  }
}
