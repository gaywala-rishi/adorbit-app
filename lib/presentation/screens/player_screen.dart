import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'provisioning_screen.dart';
import '../../core/services/secure_storage_service.dart';
import 'package:dio/dio.dart';
import '../../core/network/dio_client.dart';
import '../../domain/models/layout_config.dart';
import '../../domain/models/playlist_content.dart';
import '../../data/local/isar_database_manager.dart';
import '../../data/local/metrics_buffer_manager.dart';
import '../widgets/multi_zone_presenter.dart';
import '../widgets/diagnostics_hud.dart';
import '../widgets/system_marketing_video_player.dart';
import '../../core/services/orientation_service.dart';
import '../../core/services/offline_schedule_evaluator.dart';
import '../../core/services/playing_content_notifier.dart';
import '../../core/services/realtime_service.dart';
import '../../core/services/playlist_update_notifier.dart';
import '../../data/remote/asset_download_manager.dart';

class PlayerScreen extends StatefulWidget {
  final bool isMuted;
  final bool showBackButton;
  const PlayerScreen({super.key, this.isMuted = false, this.showBackButton = false});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final _dioClient = DioClient();
  LayoutConfig? _layout;
  bool _isLoading = true;
  String? _error;
  bool _showHUD = false;
  bool _isRebooting = false;

  int _playlistVersion = 0;
  String? _lastScheduleFingerprint;
  Timer? _syncTimer;

  @override
  void initState() {
    super.initState();
    _fetchContent();
    _syncTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      _fetchContent();
    });
    PlaylistUpdateNotifier.notifier.addListener(_onPlaylistUpdated);
  }

  void _onPlaylistUpdated() {
    if (mounted) {
      setState(() {
        _playlistVersion++;
      });
      if (_error != null || _layout == null) {
        _fetchContent();
      }
    }
  }

  Future<void> _ensureAuthenticatedSocket(SecureStorageService secureStorage) async {
    final token = await secureStorage.getScreenToken();
    if (token != null) {
      RealtimeService().initAuthenticatedSocket(
        token: token,
        onSyncCommand: () {
          debugPrint('[PlayerScreen] WebSocket command: SYNC content');
          _fetchContent();
        },
        onRebootCommand: () {
          debugPrint('[PlayerScreen] WebSocket command: REBOOT device');
          _simulateReboot();
        },
        onScreenUpdated: (data) async {
          debugPrint('[PlayerScreen] WebSocket event: screen:updated ($data)');
          if (data['status']?.toString() == 'inactive') {
            RealtimeService().dispose();
            await AssetDownloadManager.clearAllCachedAssets();
            await IsarDatabaseManager.clearDatabase();
            await secureStorage.clearCredentials();
            await OrientationService.resetToDefault();
            if (mounted) {
              Navigator.of(context).pushReplacement(
                MaterialPageRoute(builder: (_) => const ProvisioningScreen()),
              );
            }
            return;
          }
          _fetchContent();
        },
      );
    }
  }

  Future<void> _fetchContent() async {
    final secureStorage = SecureStorageService();
    try {
      final isPaired = await secureStorage.hasCredentials();

      if (!isPaired) {
        if (mounted) {
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const ProvisioningScreen()),
          );
        }
        return;
      }

      await _ensureAuthenticatedSocket(secureStorage);

      final screenId = await secureStorage.getScreenId() ?? 'MOCK-ID';
      final response = await _dioClient.dio.get('/android/screens/$screenId/content');
      if (response.statusCode == 200) {
        final responseData = response.data;
        if (responseData is Map<String, dynamic>) {
          responseData['_offlineCachedAtUtcMs'] =
              DateTime.now().toUtc().millisecondsSinceEpoch;
          await secureStorage.saveCachedLayout(responseData);
          await _parseAndDisplaySchedule(responseData, secureStorage);
        }
        unawaited(_syncRemoteConfig(screenId, secureStorage));
        unawaited(MetricsBufferManager().syncMetrics());
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 401 || e.response?.statusCode == 403 || e.response?.statusCode == 404) {
        RealtimeService().dispose();
        await secureStorage.clearCredentials();
        await OrientationService.resetToDefault();
        if (mounted) {
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const ProvisioningScreen()),
          );
        }
        return;
      }

      // Offline fallback: try loading from cache and re-evaluating local calendar/time rules
      final cachedJson = await secureStorage.getCachedLayout();
      if (cachedJson != null) {
        debugPrint('[PlayerScreen] Offline mode: evaluating cached offline manifest');
        await _parseAndDisplaySchedule(
          cachedJson,
          secureStorage,
          fromOfflineCache: true,
        );
        return;
      }
      
      if (e.type == DioExceptionType.receiveTimeout || e.type == DioExceptionType.connectionTimeout) {
        debugPrint('[PlayerScreen] Network timeout while fetching content: $e');
        if (mounted) {
          setState(() {
            _error = "No campaign assigned or connection timed out.";
            _isLoading = false;
          });
        }
        return;
      }

      debugPrint('[PlayerScreen] Content fetch error: $e');
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('[PlayerScreen] Unexpected content parse/load error: $e');
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _syncRemoteConfig(
    String screenId,
    SecureStorageService secureStorage,
  ) async {
    try {
      final response = await _dioClient.dio.get('/android/screens/$screenId/config');
      if (response.statusCode == 200 && response.data is Map) {
        final data = response.data['data'];
        if (data is Map && data['config'] is Map) {
          final batchSize =
              (data['config']['metricsUploadBatchSize'] as num?)?.toInt();
          if (batchSize != null && batchSize >= 1) {
            await IsarDatabaseManager.updateMetricsBatchSize(
              batchSize,
              screenId: screenId,
              screenToken: await secureStorage.getScreenToken(),
            );
            MetricsBufferManager.syncStateVersion.value++;
          }
        }
      }
    } catch (_) {
      // Non-critical background config refresh
    }
  }

  Future<void> _activateMarketingFallback({String reason = "No campaigns assigned"}) async {
    await IsarDatabaseManager.updatePlaylist([]);
    PlayingContentNotifier.notifier.value = <String, ActivePlayingItem>{};
    AssetDownloadManager().syncSystemAssets();
    _lastScheduleFingerprint = null;
    if (!mounted) return;
    setState(() {
      _layout = null;
      _error = reason;
      _isLoading = false;
    });
  }

  Future<void> _parseAndDisplaySchedule(
    Map<String, dynamic> responseData,
    SecureStorageService secureStorage, {
    bool fromOfflineCache = false,
  }) async {
    final offlineManifest = OfflineScheduleEvaluator.extractManifest(responseData);
    if (offlineManifest != null) {
      final prefetchItems =
          OfflineScheduleEvaluator.extractAllManifestContents(offlineManifest);
      if (prefetchItems.isNotEmpty) {
        unawaited(AssetDownloadManager().syncManifestMedia(prefetchItems));
      }
    }

    Map<String, dynamic>? schedule;
    if (fromOfflineCache && offlineManifest != null) {
      final wallNow = OfflineScheduleEvaluator.computeServerWallTime(
        manifest: offlineManifest,
        cachedRoot: responseData,
      );
      schedule = OfflineScheduleEvaluator.buildEvaluatedSchedulePayload(
        manifest: offlineManifest,
        wallNow: wallNow,
      );
    } else if (responseData.containsKey('data') && responseData['data'] is Map<String, dynamic> && responseData['data'].containsKey('schedule')) {
      schedule = responseData['data']['schedule'] as Map<String, dynamic>?;
    } else if (responseData.containsKey('schedule')) {
      schedule = responseData['schedule'] as Map<String, dynamic>?;
    } else if (responseData.containsKey('layout')) {
      schedule = responseData;
    }

    if (schedule == null) {
      final rawOrientation = OrientationService.extractFromPayload(responseData);
      await OrientationService.applyOrientation(rawOrientation);
      await _activateMarketingFallback();
      return;
    }

    // 1. Parse Layout and apply screen/layout orientation (defaults to landscape when absent)
    final layout = LayoutConfig.fromJson(schedule['layout'] as Map<String, dynamic>);
    final rawOrientation =
        OrientationService.extractFromPayload(responseData) ?? layout.orientation;
    await OrientationService.applyOrientation(rawOrientation);

    // Build a deterministic fingerprint so periodic syncs don't restart videos unnecessarily
    final scheduleId = schedule['scheduleId']?.toString();
    final regionsData = schedule['regionsData'] as Map<String, dynamic>? ?? {};
    final fpBuffer = StringBuffer()
      ..write(scheduleId ?? '')
      ..write('|')
      ..write(layout.id)
      ..write('|')
      ..write(rawOrientation);
    final sortedRegionKeys = regionsData.keys.toList()..sort();
    for (final regionId in sortedRegionKeys) {
      final regionObj = regionsData[regionId];
      if (regionObj is Map<String, dynamic> && regionObj.containsKey('items')) {
        final list = regionObj['items'] as List? ?? [];
        fpBuffer.write('|$regionId:');
        for (final item in list) {
          fpBuffer.write(
            '${item['contentId']}:${item['campaignId'] ?? ''}:${item['durationSeconds'] ?? ''}:${item['url'] ?? ''},',
          );
        }
      }
    }
    final nextFingerprint = fpBuffer.toString();

    if (_lastScheduleFingerprint == nextFingerprint &&
        _layout != null &&
        _error == null) {
      await _ensureAuthenticatedSocket(secureStorage);
      return;
    }
    _lastScheduleFingerprint = nextFingerprint;

    // 2. Parse and Save Playlists to Isar, preserving cached flags
    final existingContents = await IsarDatabaseManager.getAllContents();
    final existingMap = {for (var c in existingContents) c.contentId: c};

    List<PlaylistContent> allContents = [];
    
    for (final entry in regionsData.entries) {
      final regionId = entry.key;
      final regionObj = entry.value;
      if (regionObj is Map<String, dynamic> && regionObj.containsKey('items')) {
        final list = regionObj['items'] as List? ?? [];
        int order = 0;
        for (var item in list) {
          final contentId = item['contentId']?.toString() ?? '';
          final url = item['url']?.toString() ?? '';
          final type = item['contentType']?.toString() ?? 'image';
          final existing = existingMap[contentId];
          String? localPath = existing?.localPath;
          bool isDownloaded = existing?.isDownloaded ?? false;
          if ((!isDownloaded || localPath == null) &&
              type != 'youtube_url' &&
              url.isNotEmpty) {
            final prefetchedPath =
                await AssetDownloadManager.getCachedFilePathForUrl(
              url,
              fallbackId: contentId,
            );
            if (prefetchedPath != null) {
              localPath = prefetchedPath;
              isDownloaded = true;
            }
          }
          allContents.add(PlaylistContent(
            contentId: contentId,
            url: url,
            type: type,
            durationSeconds: (item['durationSeconds'] as num?)?.toInt() ?? 30,
            regionId: regionId,
            order: order++,
            isDownloaded: isDownloaded,
            localPath: localPath,
            campaignId: item['campaignId']?.toString(),
            scheduleId: scheduleId,
          ));
        }
      }
    }

    if (allContents.isEmpty) {
      await _activateMarketingFallback();
      return;
    }

    await IsarDatabaseManager.updatePlaylist(allContents);
    AssetDownloadManager().syncAssets();

    await _ensureAuthenticatedSocket(secureStorage);

    setState(() {
      _layout = layout;
      _playlistVersion++;
      _isLoading = false;
      _error = null;
    });
  }

  void _simulateReboot() {
    setState(() {
      _isRebooting = true;
      _isLoading = true;
      _error = null;
    });

    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() {
          _isRebooting = false;
        });
        _fetchContent();
      }
    });
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    PlaylistUpdateNotifier.notifier.removeListener(_onPlaylistUpdated);
    RealtimeService().dispose();
    super.dispose();
  }

  void _toggleHUD() {
    setState(() {
      _showHUD = !_showHUD;
    });
  }

  @override
  Widget build(BuildContext context) {
    return KeyboardListener(
      focusNode: FocusNode(),
      autofocus: true,
      onKeyEvent: (event) {
        if (event is KeyDownEvent) {
          if (event.logicalKey == LogicalKeyboardKey.keyD) {
            _toggleHUD();
          } else if (event.logicalKey == LogicalKeyboardKey.escape && widget.showBackButton) {
            Navigator.of(context).pop();
          }
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            _isLoading
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const CircularProgressIndicator(color: Colors.cyanAccent),
                        if (_isRebooting) ...[
                          const SizedBox(height: 24),
                          const Text(
                            'SYSTEM REBOOTING...',
                            style: TextStyle(
                              color: Colors.redAccent,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 2.0,
                            ),
                          ),
                        ]
                      ],
                    ),
                  )
                : _layout == null
                    ? SystemMarketingVideoPlayer(isMuted: widget.isMuted)
                    : MultiZonePresenter(
                        key: ValueKey(_playlistVersion), 
                        layout: _layout!,
                        isMuted: widget.isMuted,
                      ),
            if (widget.showBackButton)
              Positioned(
                top: 16,
                left: 16,
                child: PointerInterceptor(
                  child: SafeArea(
                    child: Container(
                      decoration: BoxDecoration(
                        color: const Color(0xCC000000),
                        borderRadius: BorderRadius.circular(30),
                        border: Border.all(color: Colors.white24, width: 1.5),
                        boxShadow: const [
                          BoxShadow(color: Colors.black87, blurRadius: 10, spreadRadius: 1),
                        ],
                      ),
                      child: IconButton(
                        icon: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
                        tooltip: 'Exit Fullscreen',
                        padding: const EdgeInsets.all(12),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ),
                  ),
                ),
              ),
            if (_showHUD)
              BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
                child: Container(
                  color: Colors.black45,
                  child: DiagnosticsHUD(onClose: _toggleHUD),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
