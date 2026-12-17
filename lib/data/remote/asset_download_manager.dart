import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../local/isar_database_manager.dart';
import '../../domain/models/playlist_content.dart';
import '../../core/services/orientation_service.dart';
import '../../core/services/playlist_update_notifier.dart';
import '../../core/services/system_marketing_videos.dart';

class AssetDownloadManager {
  final Dio _dio = Dio();
  static const MethodChannel _storageChannel =
      MethodChannel('com.adorbit.app/storage');
  static const String _assetsFolderName = 'adorbit_assets';
  static bool _permissionChecked = false;
  static final ValueNotifier<int> systemAssetsVersion = ValueNotifier<int>(0);
  static bool _isSyncingSystemAssets = false;
  static final Set<String> _inFlightUrlDownloads = <String>{};
  
  // Semaphore-like control for concurrency
  int _activeDownloads = 0;
  static const int maxConcurrentDownloads = 2;

  static Future<bool> _isDirectoryWritable(Directory dir) async {
    try {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final probe = File(
        '${dir.path}${Platform.pathSeparator}.adorbit_write_probe',
      );
      await probe.writeAsString('ok', flush: true);
      if (await probe.exists()) {
        await probe.delete();
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<Directory> _getFallbackAssetsDirectory() async {
    final fallbackBase =
        (await getDownloadsDirectory()) ?? (await getApplicationSupportDirectory());
    final fallbackDir =
        Directory('${fallbackBase.path}${Platform.pathSeparator}$_assetsFolderName');
    if (await _isDirectoryWritable(fallbackDir)) {
      return fallbackDir;
    }
    final appSupport = await getApplicationSupportDirectory();
    final appSupportAssets =
        Directory('${appSupport.path}${Platform.pathSeparator}$_assetsFolderName');
    if (!await appSupportAssets.exists()) {
      await appSupportAssets.create(recursive: true);
    }
    return appSupportAssets;
  }

  /// Resolves the local directory where downloaded campaign media files are saved.
  ///
  /// On Android, prefers `Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)/adorbit_assets`
  /// when writable, and falls back to app-private storage if Scoped Storage blocks access
  /// (for example on fresh installs or reinstalls before all-files access is granted).
  static Future<Directory> getAssetsDirectory() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        if (!_permissionChecked) {
          _permissionChecked = true;
          await _storageChannel.invokeMethod<bool>('ensureStoragePermission');
        }
        final downloadsPath =
            await _storageChannel.invokeMethod<String>('getPublicDownloadsDirectory');
        if (downloadsPath != null && downloadsPath.isNotEmpty) {
          final publicAssetsDir =
              Directory('$downloadsPath${Platform.pathSeparator}$_assetsFolderName');
          if (await _isDirectoryWritable(publicAssetsDir)) {
            return publicAssetsDir;
          }
          debugPrint(
            '[AssetDownloadManager] Public downloads dir not writable ($publicAssetsDir); using app-private storage.',
          );
        }
      } on MissingPluginException catch (e) {
        debugPrint('[AssetDownloadManager] Storage channel unavailable, falling back: $e');
      } on PlatformException catch (e) {
        debugPrint('[AssetDownloadManager] Failed to resolve Android public downloads dir: $e');
      }
    }

    return _getFallbackAssetsDirectory();
  }

  static Future<List<Directory>> _getSearchDirectories() async {
    final primary = await getAssetsDirectory();
    final dirs = <Directory>[primary];
    try {
      final fallback = await _getFallbackAssetsDirectory();
      if (fallback.path != primary.path) {
        dirs.add(fallback);
      }
    } catch (_) {}
    return dirs;
  }

  static String _fileNameForUrl(String url, String fallbackId) {
    final parsedUri = Uri.tryParse(url);
    final rawName = (parsedUri != null && parsedUri.pathSegments.isNotEmpty)
        ? parsedUri.pathSegments.last
        : url.split('/').last;
    return rawName.isNotEmpty ? rawName : '$fallbackId.bin';
  }

  /// Returns the local cached file path for [url] if it already exists on disk.
  static Future<String?> getCachedFilePathForUrl(
    String url, {
    String fallbackId = 'asset',
  }) async {
    if (url.trim().isEmpty) return null;
    try {
      final fileName = _fileNameForUrl(url, fallbackId);
      for (final dir in await _getSearchDirectories()) {
        final savePath = '${dir.path}${Platform.pathSeparator}$fileName';
        final file = File(savePath);
        if (await file.exists() && await file.length() > 0) {
          return savePath;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Pre-caches future/dayparted offline manifest assets onto disk without
  /// adding inactive items to the active Isar playback list.
  Future<void> syncManifestMedia(List<PlaylistContent> manifestItems) async {
    for (final item in manifestItems) {
      if (item.type == 'youtube_url' || item.url.trim().isEmpty) continue;
      final existing = await getCachedFilePathForUrl(
        item.url,
        fallbackId: item.contentId,
      );
      if (existing != null || _inFlightUrlDownloads.contains(item.url)) {
        continue;
      }
      while (_activeDownloads >= maxConcurrentDownloads) {
        await Future.delayed(const Duration(seconds: 1));
      }
      _downloadUrlToDisk(item.url, item.contentId);
    }
  }

  Future<void> _downloadUrlToDisk(String url, String contentId) async {
    if (_inFlightUrlDownloads.contains(url)) return;
    _inFlightUrlDownloads.add(url);
    _activeDownloads++;
    try {
      final assetsDir = await getAssetsDirectory();
      if (!await assetsDir.exists()) {
        await assetsDir.create(recursive: true);
      }
      final fileName = _fileNameForUrl(url, contentId);
      final savePath = '${assetsDir.path}${Platform.pathSeparator}$fileName';
      final file = File(savePath);
      if (await file.exists() && await file.length() > 0) {
        return;
      }
      final tempPath = '$savePath.tmp';
      final tempFile = File(tempPath);
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
      await _dio.download(url, tempPath);
      if (await tempFile.exists() && await tempFile.length() > 0) {
        if (await file.exists()) await file.delete();
        await tempFile.rename(savePath);
        debugPrint('[AssetDownloadManager] Pre-cached upcoming media: $savePath');
      } else if (await tempFile.exists()) {
        await tempFile.delete();
      }
    } catch (e) {
      debugPrint('[AssetDownloadManager] Manifest media prefetch failed ($url): $e');
    } finally {
      _inFlightUrlDownloads.remove(url);
      _activeDownloads--;
    }
  }

  Future<void> syncAssets() async {
    syncSystemAssets();

    final contents = (await IsarDatabaseManager.getAllContents())
        .where((c) => !c.isDownloaded && c.type != 'youtube_url')
        .toList();
    
    for (var content in contents) {
      while (_activeDownloads >= maxConcurrentDownloads) {
        await Future.delayed(const Duration(seconds: 1));
      }
      _downloadAsset(content);
    }
  }

  /// Resolves the cached local file for the system marketing video matching [orientation],
  /// or returns `null` if it has not finished downloading yet.
  static Future<File?> getCachedSystemVideoFile(String? orientation) async {
    try {
      final fileName = SystemMarketingVideos.fileNameForOrientation(orientation);
      for (final dir in await _getSearchDirectories()) {
        final file = File('${dir.path}${Platform.pathSeparator}$fileName');
        if (await file.exists() && await file.length() > 0) {
          return file;
        }
      }
    } catch (e) {
      debugPrint('[AssetDownloadManager] Failed to check cached system video: $e');
    }
    return null;
  }

  /// Downloads and caches both landscape and portrait system marketing videos into
  /// the offline assets directory when absent (or when [forceRefresh] is true).
  Future<void> syncSystemAssets({bool forceRefresh = false}) async {
    if (_isSyncingSystemAssets) return;
    _isSyncingSystemAssets = true;
    try {
      final preferredUrl = SystemMarketingVideos.urlForOrientation(
        OrientationService.currentOrientation,
      );
      final orderedUrls = [
        preferredUrl,
        ...SystemMarketingVideos.allUrls.where((u) => u != preferredUrl),
      ];
      for (final url in orderedUrls) {
        await _downloadSystemAsset(url, forceRefresh: forceRefresh);
      }
    } finally {
      _isSyncingSystemAssets = false;
    }
  }

  Future<void> _downloadSystemAsset(
    String url, {
    required bool forceRefresh,
  }) async {
    File? tempFile;
    try {
      final assetsDir = await getAssetsDirectory();
      if (!await assetsDir.exists()) {
        await assetsDir.create(recursive: true);
      }

      final fileName = SystemMarketingVideos.fileNameForUrl(url);
      final savePath = '${assetsDir.path}${Platform.pathSeparator}$fileName';
      final file = File(savePath);
      if (!forceRefresh && await file.exists() && await file.length() > 0) {
        return;
      }

      final tempPath = '$savePath.tmp';
      tempFile = File(tempPath);
      if (await tempFile.exists()) {
        await tempFile.delete();
      }

      await _dio.download(url, tempPath);

      if (await tempFile.exists() && await tempFile.length() > 0) {
        if (await file.exists()) {
          await file.delete();
        }
        await tempFile.rename(savePath);
        systemAssetsVersion.value++;
        debugPrint('[AssetDownloadManager] Cached system video: $url -> $savePath');
      } else if (await tempFile.exists()) {
        await tempFile.delete();
      }
    } catch (e) {
      if (tempFile != null && await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      debugPrint('[AssetDownloadManager] System video download failed ($url): $e');
    }
  }

  Future<void> _downloadAsset(PlaylistContent content) async {
    _activeDownloads++;
    try {
      final assetsDir = await getAssetsDirectory();
      if (!await assetsDir.exists()) {
        await assetsDir.create(recursive: true);
      }

      final parsedUri = Uri.tryParse(content.url);
      final rawName = (parsedUri != null && parsedUri.pathSegments.isNotEmpty)
          ? parsedUri.pathSegments.last
          : content.url.split('/').last;
      final fileName = rawName.isNotEmpty ? rawName : '${content.contentId}.bin';
      final savePath = '${assetsDir.path}${Platform.pathSeparator}$fileName';

      await _dio.download(
        content.url,
        savePath,
      );

      final file = File(savePath);
      if (await file.exists() && await file.length() > 0) {
        content.localPath = savePath;
        content.isDownloaded = true;
        
        await IsarDatabaseManager.savePlaylistContent(content);
        PlaylistUpdateNotifier.notify();
        debugPrint('Downloaded: ${content.url} -> $savePath');
      }
    } catch (e) {
      debugPrint('Download failed for ${content.url}: $e');
    } finally {
      _activeDownloads--;
    }
  }

  Future<void> pruneOldAssets() async {
    final assetsDir = await getAssetsDirectory();
    if (!await assetsDir.exists()) return;

    final activeContents = await IsarDatabaseManager.getAllContents();
    final activePaths = activeContents.map((c) => c.localPath).toSet();
    final protectedNames = SystemMarketingVideos.allFileNames;

    await for (var entity in assetsDir.list()) {
      if (entity is File) {
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (!activePaths.contains(entity.path) && !protectedNames.contains(name)) {
          await entity.delete();
          debugPrint('Pruned stale asset: ${entity.path}');
        }
      }
    }
  }

  static Future<void> clearAllCachedAssets() async {
    try {
      for (final assetsDir in await _getSearchDirectories()) {
        if (await assetsDir.exists()) {
          await assetsDir.delete(recursive: true);
        }
      }
      debugPrint('[AssetDownloadManager] All cached assets deleted successfully.');
    } catch (e) {
      debugPrint('[AssetDownloadManager] Failed to clear cached assets: $e');
    }
  }
}
