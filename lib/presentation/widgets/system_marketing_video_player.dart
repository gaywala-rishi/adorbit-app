import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import '../../core/services/orientation_service.dart';
import '../../core/services/system_marketing_videos.dart';
import '../../data/remote/asset_download_manager.dart';
import 'media_blur_transition.dart';

/// Loops the orientation-matched system marketing video full-screen whenever
/// no campaign content is scheduled on the screen.
///
/// Prefers the locally cached file in `Downloads/adorbit_assets/` and falls
/// back to streaming the COS URL while triggering background offline caching.
class SystemMarketingVideoPlayer extends StatefulWidget {
  final bool isMuted;

  const SystemMarketingVideoPlayer({
    super.key,
    this.isMuted = false,
  });

  @override
  State<SystemMarketingVideoPlayer> createState() =>
      _SystemMarketingVideoPlayerState();
}

class _SystemMarketingVideoPlayerState extends State<SystemMarketingVideoPlayer>
    with SingleTickerProviderStateMixin {
  VideoPlayerController? _controller;
  String? _activeOrientation;
  String? _activeSourceKey;
  bool _playingFromNetwork = false;
  bool _hasPresentedOnce = false;
  int _loadGeneration = 0;
  bool _hasError = false;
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
    OrientationService.orientationNotifier.addListener(_onStateChanged);
    AssetDownloadManager.systemAssetsVersion.addListener(_onStateChanged);
    _loadForOrientation(OrientationService.currentOrientation);
  }

  @override
  void didUpdateWidget(covariant SystemMarketingVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isMuted != widget.isMuted) {
      _controller?.setVolume(widget.isMuted ? 0 : 1.0);
    }
  }

  void _onStateChanged() {
    if (!mounted) return;
    _loadForOrientation(OrientationService.currentOrientation);
  }

  Future<void> _loadForOrientation(String rawOrientation) async {
    final orientation = OrientationService.normalize(rawOrientation);
    final cachedFile =
        await AssetDownloadManager.getCachedSystemVideoFile(orientation);
    if (!mounted) return;

    final remoteUrl = SystemMarketingVideos.urlForOrientation(orientation);
    final targetSourceKey =
        cachedFile != null ? 'file:${cachedFile.path}' : 'net:$remoteUrl';

    // Already playing cleanly for this orientation: keep looping seamlessly.
    if (_activeOrientation == orientation &&
        _controller != null &&
        !_hasError &&
        (_activeSourceKey == targetSourceKey || _playingFromNetwork)) {
      return;
    }

    if (cachedFile == null) {
      AssetDownloadManager().syncSystemAssets();
    }

    _activeOrientation = orientation;
    _activeSourceKey = targetSourceKey;
    _playingFromNetwork = cachedFile == null;
    final generation = ++_loadGeneration;

    if (_hasPresentedOnce && _transitionController.value < 1.0) {
      if (_controller != null && _controller!.value.isPlaying) {
        await _controller!.pause();
      }
      if (mounted && generation == _loadGeneration) {
        await _transitionController.forward();
      }
    }

    if (!mounted || generation != _loadGeneration) return;

    final previousController = _controller;
    _controller = null;
    if (mounted) {
      setState(() {
        _hasError = false;
      });
    }
    await previousController?.dispose();

    if (!mounted || generation != _loadGeneration) return;

    final viewType = Platform.isAndroid
        ? VideoViewType.platformView
        : VideoViewType.textureView;
    final nextController = cachedFile != null
        ? VideoPlayerController.file(cachedFile, viewType: viewType)
        : VideoPlayerController.networkUrl(
            Uri.parse(remoteUrl),
            viewType: viewType,
          );

    try {
      await nextController.initialize();
      if (!mounted || generation != _loadGeneration) {
        await nextController.dispose();
        return;
      }
      await nextController.setLooping(true);
      await nextController.setVolume(widget.isMuted ? 0 : 1.0);
      await nextController.play();
      if (!mounted || generation != _loadGeneration) {
        await nextController.dispose();
        return;
      }
      setState(() {
        _controller = nextController;
        _hasPresentedOnce = true;
        _hasError = false;
      });
      unawaited(_transitionController.reverse());
    } catch (e) {
      debugPrint(
        '[SystemMarketingVideoPlayer] Failed to load "$targetSourceKey": $e',
      );
      await nextController.dispose();
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _hasError = true;
        });
      }
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    OrientationService.orientationNotifier.removeListener(_onStateChanged);
    AssetDownloadManager.systemAssetsVersion.removeListener(_onStateChanged);
    _controller?.dispose();
    _controller = null;
    _transitionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller != null && controller.value.isInitialized) {
      return Container(
        color: Colors.black,
        child: MediaBlurTransition(
          progress: _blurAnimation,
          child: SizedBox.expand(
            child: FittedBox(
              fit: BoxFit.contain,
              alignment: Alignment.center,
              child: SizedBox(
                width: controller.value.size.width,
                height: controller.value.size.height,
                child: VideoPlayer(controller),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      color: Colors.black,
      child: (_hasError || _hasPresentedOnce)
          ? const SizedBox.shrink()
          : const Center(
              child: CircularProgressIndicator(color: Colors.cyanAccent),
            ),
    );
  }
}
