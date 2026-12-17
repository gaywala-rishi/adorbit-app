import 'orientation_service.dart';

/// Remote Cloudinary locations and orientation mapping for system marketing fallback videos.
class SystemMarketingVideos {
  static const String _defaultLandscapeUrl =
      'https://res.cloudinary.com/glade-infotech/video/upload/v1797491886/SS_Landscape.mp4';
  static const String _defaultPortraitUrl =
      'https://res.cloudinary.com/glade-infotech/video/upload/v1797491872/SS_Portrait.mp4';

  static const String _configuredLandscapeUrl = String.fromEnvironment(
    'SYSTEM_LANDSCAPE_VIDEO_URL',
    defaultValue: _defaultLandscapeUrl,
  );
  static const String _configuredPortraitUrl = String.fromEnvironment(
    'SYSTEM_PORTRAIT_VIDEO_URL',
    defaultValue: _defaultPortraitUrl,
  );

  static String get landscapeUrl {
    final trimmed = _configuredLandscapeUrl.trim();
    return trimmed.isEmpty ? _defaultLandscapeUrl : trimmed;
  }

  static String get portraitUrl {
    final trimmed = _configuredPortraitUrl.trim();
    return trimmed.isEmpty ? _defaultPortraitUrl : trimmed;
  }

  static List<String> get allUrls => [landscapeUrl, portraitUrl];

  /// Returns the portrait fallback URL when [rawOrientation] normalizes to
  /// `portrait`, otherwise returns the landscape fallback URL.
  static String urlForOrientation(String? rawOrientation) {
    final normalized = OrientationService.normalize(rawOrientation);
    return normalized == OrientationService.portrait
        ? portraitUrl
        : landscapeUrl;
  }

  /// Extracts the cached filename for a given remote asset URL.
  static String fileNameForUrl(String url) {
    final parsed = Uri.tryParse(url);
    if (parsed != null && parsed.pathSegments.isNotEmpty) {
      final last = parsed.pathSegments.last;
      if (last.isNotEmpty) return last;
    }
    return url.split('/').last;
  }

  /// Returns the cached filename expected for [rawOrientation].
  static String fileNameForOrientation(String? rawOrientation) =>
      fileNameForUrl(urlForOrientation(rawOrientation));

  static Set<String> get allFileNames =>
      allUrls.map(fileNameForUrl).toSet();
}
