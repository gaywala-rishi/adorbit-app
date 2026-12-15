import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../../core/services/playing_content_notifier.dart';
import '../../core/services/realtime_service.dart';
import '../../core/services/video_playback_policy.dart';
import '../../data/local/isar_database_manager.dart';
import '../../data/local/metrics_buffer_manager.dart';
import '../../domain/models/playlist_content.dart';
import '../../domain/models/content_play_log.dart';
import '../../main.dart';
import 'media_blur_transition.dart';

class ZonePlayerFrame extends StatefulWidget {
  final String regionId;
  final bool isMuted;
  const ZonePlayerFrame({
    super.key, 
    required this.regionId,
    this.isMuted = false,
  });

  @override
  State<ZonePlayerFrame> createState() => _ZonePlayerFrameState();
}

class _ZonePlayerFrameState extends State<ZonePlayerFrame>
    with RouteAware, WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final Object _trackerOwner = Object();
  List<PlaylistContent> _playlist = [];
  int _currentIndex = 0;
  VideoPlayerController? _videoController;
  YoutubePlayerController? _youtubeController;
  StreamSubscription? _youtubeSubscription;
  Timer? _imageTimer;
  Timer? _videoFallbackTimer;
  DateTime? _videoPlayStartedAt;
  bool _sawVideoPlaying = false;
  int _activeExpectedDurationSeconds = 0;
  bool _isLoading = true;
  bool _hasPresentedOnce = false;
  bool _isTransitioning = false;
  int _transitionGeneration = 0;
  late final AnimationController _transitionController;
  late final Animation<double> _blurAnimation;

  @override
  void initState() {
    super.initState();
    _transitionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      reverseDuration: const Duration(milliseconds: 340),
      value: 1.0,
    );
    _blurAnimation = CurvedAnimation(
      parent: _transitionController,
      curve: Curves.easeInCubic,
      reverseCurve: Curves.easeOutCubic,
    );
    WidgetsBinding.instance.addObserver(this);
    _loadPlaylist();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    routeObserver.subscribe(this, ModalRoute.of(context) as PageRoute);
  }

  @override
  void didUpdateWidget(covariant ZonePlayerFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isMuted != widget.isMuted) {
      if (_videoController != null && _videoController!.value.isInitialized) {
        _videoController!.setVolume(widget.isMuted ? 0 : 1.0);
      }
      if (_youtubeController != null) {
        if (widget.isMuted) {
          _youtubeController!.mute();
        } else {
          _youtubeController!.unMute();
        }
      }
    }
  }

  @override
  void didPopNext() {
    // Called when the top route has been popped off, and the current route shows up.
    if (_playlist.isNotEmpty && _playlist[_currentIndex].type == 'youtube_url') {
      debugPrint('[ZonePlayerFrame] Resuming YouTube on navigation back in ${widget.regionId}');
      _youtubeController?.playVideo();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_playlist.isNotEmpty && _playlist[_currentIndex].type == 'youtube_url') {
        debugPrint('[ZonePlayerFrame] Resuming YouTube on app resume in ${widget.regionId}');
        _youtubeController?.playVideo();
      }
    }
  }

  Future<void> _loadPlaylist() async {
    final contents = await IsarDatabaseManager.getPlaylistForRegion(widget.regionId);
    final allInDb = await IsarDatabaseManager.getAllContents();
    debugPrint('[ZonePlayerFrame] Region "${widget.regionId}" loaded ${contents.length} items. All items in Isar DB: ${allInDb.map((c) => "ContentID: ${c.contentId}, RegionID: ${c.regionId}").toList()}');
    if (mounted) {
      setState(() {
        _playlist = contents;
        _isLoading = false;
        if (_playlist.isNotEmpty) {
          _playCurrent();
        } else {
          PlayingContentNotifier.clearForRegion(
            regionId: widget.regionId,
            owner: _trackerOwner,
          );
        }
      });
    }
  }

  Future<void> _playCurrent() async {
    if (_playlist.isEmpty) return;
    
    final content = _playlist[_currentIndex];
    final nextContent = _playlist[(_currentIndex + 1) % _playlist.length];
    PlayingContentNotifier.setPlaying(
      regionId: widget.regionId,
      content: content,
      owner: _trackerOwner,
    );
    RealtimeService().emitPlaybackState(
      regionId: widget.regionId,
      contentId: content.contentId,
      campaignId: content.campaignId,
      scheduleId: content.scheduleId,
      nextContentId: nextContent.contentId,
      nextCampaignId: nextContent.campaignId,
      durationSeconds: content.durationSeconds,
      playlistIndex: _currentIndex,
    );
    
    if (content.type == 'video') {
      await _playVideo(content);
    } else if (content.type == 'youtube_url') {
      await _playYoutube(content);
    } else {
      _playImage(content);
    }
  }

  Future<void> _playVideo(PlaylistContent content) async {
    _videoController?.removeListener(_videoListener);
    _videoController?.dispose();
    _videoController = null;
    _videoFallbackTimer?.cancel();
    _videoFallbackTimer = null;
    _videoPlayStartedAt = null;
    _sawVideoPlaying = false;
    _activeExpectedDurationSeconds = content.durationSeconds;
    
    // Prefer local file if downloaded; use PlatformView on Android so hardware decoder cropRect is honored
    final viewType = Platform.isAndroid
        ? VideoViewType.platformView
        : VideoViewType.textureView;
    if (content.isDownloaded && content.localPath != null) {
      _videoController = VideoPlayerController.file(
        File(content.localPath!),
        viewType: viewType,
      );
    } else {
      _videoController = VideoPlayerController.networkUrl(
        Uri.parse(content.url),
        viewType: viewType,
      );
    }

    try {
      await _videoController!.initialize();
      if (!mounted || _videoController == null) return;

      final reportedDuration = _videoController!.value.duration;
      final hasReliableDuration =
          VideoPlaybackPolicy.isReportedDurationReliable(
        reportedDuration,
        content.durationSeconds,
      );
      _videoPlayStartedAt = DateTime.now();

      if (!hasReliableDuration) {
        final fallbackTimeout =
            VideoPlaybackPolicy.fallbackDurationForUnreliableMetadata(
          content.durationSeconds,
        );
        debugPrint(
          '[ZonePlayerFrame] Unreliable video duration ($reportedDuration) for '
          '${content.contentId} in ${widget.regionId}; using end-state + '
          '${fallbackTimeout.inSeconds}s fallback.',
        );
        _videoFallbackTimer = Timer(fallbackTimeout, () {
          if (!mounted) return;
          _videoController?.removeListener(_videoListener);
          _next();
        });
      }

      _videoController!.setVolume(widget.isMuted ? 0 : 1.0);
      _hasPresentedOnce = true;
      setState(() {});
      await _videoController!.play();
      if (!mounted || _videoController == null) return;
      _videoController!.addListener(_videoListener);
      unawaited(_transitionController.reverse());
    } catch (e) {
      debugPrint('Video Error in ${widget.regionId}: $e');
      if (!mounted) return;
      if (_playlist.length <= 1) {
        _videoFallbackTimer?.cancel();
        _videoFallbackTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) {
            _next(completed: false, errorMessage: e.toString());
          }
        });
      } else {
        _next(completed: false, errorMessage: e.toString());
      }
    }
  }

  void _videoListener() {
    final controller = _videoController;
    if (controller == null) return;
    final value = controller.value;

    if (value.hasError) {
      debugPrint(
        '[ZonePlayerFrame] Playback error in ${widget.regionId}: ${value.errorDescription}',
      );
      controller.removeListener(_videoListener);
      _next(completed: false, errorMessage: value.errorDescription);
      return;
    }

    if (value.isPlaying && !value.isBuffering) {
      _sawVideoPlaying = true;
    }

    final elapsed = _videoPlayStartedAt != null
        ? DateTime.now().difference(_videoPlayStartedAt!)
        : Duration.zero;

    if (VideoPlaybackPolicy.shouldAdvanceOnUpdate(
      reportedDuration: value.duration,
      reportedPosition: value.position,
      isPlaying: value.isPlaying,
      isBuffering: value.isBuffering,
      sawPlaybackActive: _sawVideoPlaying,
      elapsedSincePlayStart: elapsed,
      expectedDurationSeconds: _activeExpectedDurationSeconds,
    )) {
      controller.removeListener(_videoListener);
      _next();
    }
  }

  Future<void> _playYoutube(PlaylistContent content) async {
    _youtubeSubscription?.cancel();
    _youtubeSubscription = null;
    _youtubeController?.close();
    _youtubeController = null;

    final videoId = YoutubePlayerController.convertUrlToId(content.url);
    if (videoId == null) {
      debugPrint('Invalid YouTube URL: ${content.url}');
      _next();
      return;
    }

    _youtubeController = YoutubePlayerController.fromVideoId(
      videoId: videoId,
      autoPlay: true,
      params: YoutubePlayerParams(
        showControls: false,
        showFullscreenButton: false,
        playsInline: true,
        mute: widget.isMuted,
        pointerEvents: PointerEvents.none,
        strictRelatedVideos: true,
        showVideoAnnotations: false,
      ),
    );

    // Force exit fullscreen if it somehow gets triggered (fail-safe)
    _youtubeController!.setFullScreenListener((isFullScreen) {
      if (isFullScreen) {
        _youtubeController!.exitFullScreen();
      }
    });

    _youtubeSubscription = _youtubeController!.listen((value) {
      if (value.playerState == PlayerState.ended) {
        _youtubeSubscription?.cancel();
        _next();
      }
    });

    await _youtubeController!.init();

    if (mounted) {
      _hasPresentedOnce = true;
      setState(() {});
      unawaited(_transitionController.reverse());
    }
  }

  Future<void> _playImage(PlaylistContent content) async {
    try {
      final ImageProvider provider =
          (content.isDownloaded && content.localPath != null)
              ? FileImage(File(content.localPath!))
              : CachedNetworkImageProvider(content.url);
      await precacheImage(provider, context).timeout(const Duration(seconds: 3));
    } catch (_) {}
    if (!mounted) return;
    _imageTimer?.cancel();
    _imageTimer = Timer(Duration(seconds: content.durationSeconds), () {
      _next();
    });
    _hasPresentedOnce = true;
    setState(() {});
    unawaited(_transitionController.reverse());
  }

  Future<void> _next({bool completed = true, String? errorMessage}) async {
    if (_playlist.isEmpty || _isTransitioning) return;
    _isTransitioning = true;
    final generation = ++_transitionGeneration;

    // Detach triggers cleanly before blurring out so current frame stays stable.
    _videoController?.removeListener(_videoListener);
    _videoFallbackTimer?.cancel();
    _videoFallbackTimer = null;
    _youtubeSubscription?.cancel();
    _youtubeSubscription = null;
    _imageTimer?.cancel();
    _imageTimer = null;

    // Log the play
    final playedContent = _playlist[_currentIndex];
    IsarDatabaseManager.logPlay(ContentPlayLog(
      contentId: playedContent.contentId,
      campaignId: playedContent.campaignId ?? '',
      scheduleId: playedContent.scheduleId ?? '',
      layoutRegionId: widget.regionId,
      playedAt: DateTime.now(),
      durationSeconds: playedContent.durationSeconds,
      completed: completed,
      errorMessage: errorMessage,
    ));
    // Auto-flush metrics buffer asynchronously
    MetricsBufferManager().syncMetrics();

    try {
      if (_hasPresentedOnce && _transitionController.value < 1.0) {
        if (_videoController != null && _videoController!.value.isPlaying) {
          await _videoController!.pause();
        }
        if (mounted && generation == _transitionGeneration) {
          await _transitionController.forward();
        }
      }

      if (!mounted || generation != _transitionGeneration) return;

      await _videoController?.dispose();
      _videoController = null;
      await _youtubeController?.close();
      _youtubeController = null;

      if (!mounted || generation != _transitionGeneration) return;

      setState(() {
        _currentIndex = (_currentIndex + 1) % _playlist.length;
      });
    } finally {
      _isTransitioning = false;
    }

    if (!mounted || generation != _transitionGeneration) return;
    await _playCurrent();
  }

  @override
  void dispose() {
    _transitionGeneration++;
    PlayingContentNotifier.clearForRegion(
      regionId: widget.regionId,
      owner: _trackerOwner,
    );
    routeObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _videoController?.removeListener(_videoListener);
    _videoController?.dispose();
    _videoFallbackTimer?.cancel();
    _youtubeSubscription?.cancel();
    _youtubeController?.close();
    _imageTimer?.cancel();
    _transitionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    
    if (_playlist.isEmpty) {
      return Container(
        color: Colors.black26,
        child: const Center(child: Icon(Icons.broken_image, color: Colors.white24)),
      );
    }

    final content = _playlist[_currentIndex];
    final Widget initialFallback = _hasPresentedOnce
        ? const SizedBox.shrink()
        : const Center(child: CircularProgressIndicator());

    Widget playerWidget;
    if (content.type == 'video') {
      playerWidget = _videoController != null && _videoController!.value.isInitialized
          ? SizedBox.expand(
              child: FittedBox(
                fit: BoxFit.contain,
                alignment: Alignment.center,
                child: SizedBox(
                  width: _videoController!.value.size.width,
                  height: _videoController!.value.size.height,
                  child: VideoPlayer(_videoController!),
                ),
              ),
            )
          : initialFallback;
    } else if (content.type == 'youtube_url') {
      playerWidget = _youtubeController != null
          ? IgnorePointer(
              child: SizedBox.expand(
                child: FittedBox(
                  fit: BoxFit.contain,
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: 1600,
                    height: 900,
                    child: WebViewWidget(
                      key: ValueKey(content.contentId),
                      controller: _youtubeController!.webViewController,
                    ),
                  ),
                ),
              ),
            )
          : initialFallback;
    } else {
      playerWidget = content.isDownloaded && content.localPath != null
          ? Image.file(
              File(content.localPath!),
              fit: BoxFit.contain,
              alignment: Alignment.center,
              width: double.infinity,
              height: double.infinity,
            )
          : CachedNetworkImage(
              imageUrl: content.url,
              fit: BoxFit.contain,
              alignment: Alignment.center,
              width: double.infinity,
              height: double.infinity,
              fadeInDuration: Duration.zero,
              placeholder: (context, url) => initialFallback,
            );
    }

    return Container(
      color: Colors.black,
      child: _hasPresentedOnce
          ? MediaBlurTransition(
              progress: _blurAnimation,
              child: playerWidget,
            )
          : playerWidget,
    );
  }
}
