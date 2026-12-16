import 'dart:async';
import 'dart:convert';
import 'package:ably_pubsub_device_flutter/ably_pubsub_device_flutter.dart' as ably;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../network/dio_client.dart';
import 'screen_command_handler.dart';
import 'secure_storage_service.dart';

class AblyService {
  static final AblyService _instance = AblyService._internal();
  factory AblyService() => _instance;
  AblyService._internal();

  ably.PubSubClient? _realtime;
  String? _activeToken;
  String? _activeScreenId;
  bool _connected = false;
  StreamSubscription<ably.ConnectionStateChange>? _connSub;
  StreamSubscription<ably.Message>? _channelSub;
  final Map<String, Map<String, dynamic>> _lastPlaybackByRegion = {};

  Function()? _onSyncCommand;
  Function()? _onRebootCommand;
  Function(Map<String, dynamic> data)? _onScreenUpdated;

  bool get isConnected => _connected;

  String? _extractScreenIdFromJwt(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final normalized = base64Url.normalize(parts[1]);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (decoded is Map && decoded['id'] != null) {
        return decoded['id'].toString();
      }
    } catch (_) {}
    return null;
  }

  void initPairingSocket({
    required String serialNumber,
    required Function(String screenId, String token, String? orientation)
        onPaired,
  }) {
    _cleanup();

    final normalizedSerial = serialNumber.trim().toUpperCase();
    final dio = DioClient().dio;

    _realtime = ably.createClient(
      options: ably.ClientOptions(
        authCallback: (_) async {
          final resp = await dio.get(
            '/realtime/pairing-token',
            queryParameters: {'serialNumber': normalizedSerial},
          );
          final map = Map<String, dynamic>.from(resp.data as Map);
          return ably.TokenRequest.fromMap(map);
        },
      ),
    );

    _connSub = _realtime!.connection.on().listen((stateChange) {
      _connected = stateChange.current == ably.ConnectionState.connected;
      debugPrint('[AblyService] Pairing connection: ${stateChange.current}');
    });

    final channel = _realtime!.channels.get('pairing:$normalizedSerial');
    _channelSub = channel.subscribe(name: 'screen:paired').listen((message) {
      final data = message.data;
      if (data is Map) {
        final screenId = data['screenId']?.toString();
        final token = data['screenToken']?.toString();
        final orientation = data['orientation']?.toString();
        if (screenId != null && token != null) {
          onPaired(screenId, token, orientation);
        }
      }
    });
  }

  void initAuthenticatedSocket({
    required String token,
    Function()? onSyncCommand,
    Function()? onRebootCommand,
    Function(Map<String, dynamic> data)? onScreenUpdated,
  }) {
    if (_realtime != null && _activeToken == token) {
      _onSyncCommand = onSyncCommand ?? _onSyncCommand;
      _onRebootCommand = onRebootCommand ?? _onRebootCommand;
      _onScreenUpdated = onScreenUpdated ?? _onScreenUpdated;
      return;
    }

    _cleanup();
    _activeToken = token;
    _onSyncCommand = onSyncCommand;
    _onRebootCommand = onRebootCommand;
    _onScreenUpdated = onScreenUpdated;

    final dio = DioClient().dio;

    _realtime = ably.createClient(
      options: ably.ClientOptions(
        authCallback: (_) async {
          final resp = await dio.get(
            '/realtime/token',
            options: Options(headers: {'Authorization': 'Bearer $token'}),
          );
          final map = Map<String, dynamic>.from(resp.data as Map);
          return ably.TokenRequest.fromMap(map);
        },
      ),
    );

    _connSub = _realtime!.connection.on().listen((stateChange) async {
      _connected = stateChange.current == ably.ConnectionState.connected;
      debugPrint('[AblyService] Authenticated connection: ${stateChange.current}');
      if (_connected) {
        try {
          await _realtime!.channels
              .get('screens:presence')
              .presence
              .enter({'platform': 'android'});
        } catch (e) {
          debugPrint('[AblyService] Presence enter failed: $e');
        }
        for (final entry in _lastPlaybackByRegion.values) {
          await _postPlayback(entry);
        }
      }
    });

    _subscribeScreenChannel(token);
  }

  Future<void> _subscribeScreenChannel(String token) async {
    final screenId = _extractScreenIdFromJwt(token) ??
        await SecureStorageService().getScreenId();
    if (screenId == null || _realtime == null) return;
    _activeScreenId = screenId;

    final channel = _realtime!.channels.get('screen:$screenId');
    _channelSub = channel.subscribe().listen((message) async {
      final name = message.name;
      final raw = message.data;
      final data = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};

      if (name == 'action:ping') {
        final reply = ScreenCommandHandler.buildPingResponse(data);
        if (reply != null && _activeScreenId != null) {
          try {
            await DioClient().dio.post(
                  '/android/screens/$_activeScreenId/ping-response',
                  data: reply,
                );
          } catch (e) {
            debugPrint('[AblyService] Ping response POST failed: $e');
          }
        }
      } else if (name == 'action:sync') {
        _onSyncCommand?.call();
      } else if (name == 'action:reboot') {
        _onRebootCommand?.call();
      } else if (name == 'screen:updated') {
        await ScreenCommandHandler.handleScreenUpdated(data);
        _onScreenUpdated?.call(data);
      } else if (name == 'config:updated') {
        await ScreenCommandHandler.handleConfigUpdated(data);
      }
    });
  }

  void emitTelemetry(Map<String, dynamic> vitals) {
    final screenId = _activeScreenId;
    if (screenId == null) return;
    unawaited(
      DioClient()
          .dio
          .post('/android/screens/$screenId/heartbeat', data: vitals)
          .catchError((Object e) {
        debugPrint('[AblyService] Telemetry heartbeat failed: $e');
        return Response(requestOptions: RequestOptions(path: ''));
      }),
    );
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
    final payload = <String, dynamic>{
      'regionId': regionId,
      'contentId': contentId,
      if (campaignId != null && campaignId.isNotEmpty) 'campaignId': campaignId,
      if (scheduleId != null && scheduleId.isNotEmpty) 'scheduleId': scheduleId,
      if (nextContentId != null && nextContentId.isNotEmpty)
        'nextContentId': nextContentId,
      if (nextCampaignId != null && nextCampaignId.isNotEmpty)
        'nextCampaignId': nextCampaignId,
      if (durationSeconds != null) 'durationSeconds': durationSeconds,
      if (playlistIndex != null) 'playlistIndex': playlistIndex,
      'startedAt': DateTime.now().toUtc().toIso8601String(),
    };
    _lastPlaybackByRegion[regionId] = payload;
    unawaited(_postPlayback(payload));
  }

  Future<void> _postPlayback(Map<String, dynamic> payload) async {
    final screenId = _activeScreenId;
    if (screenId == null) return;
    try {
      await DioClient()
          .dio
          .post('/android/screens/$screenId/playback', data: payload);
    } catch (e) {
      debugPrint('[AblyService] Playback POST failed: $e');
    }
  }

  void dispose() {
    _cleanup();
  }

  void _cleanup() {
    _channelSub?.cancel();
    _channelSub = null;
    _connSub?.cancel();
    _connSub = null;
    if (_realtime != null) {
      _realtime!.close();
      _realtime = null;
    }
    _connected = false;
    _activeToken = null;
    _activeScreenId = null;
    _onSyncCommand = null;
    _onRebootCommand = null;
    _onScreenUpdated = null;
  }
}
