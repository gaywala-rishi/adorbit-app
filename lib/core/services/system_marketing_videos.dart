import 'orientation_service.dart';

/// Remote COS locations and orientation mapping for system marketing fallback videos.
class SystemMarketingVideos {
  static const String cosRegion = String.fromEnvironment(
    'COS_REGION',
    defaultValue: 'ap-hongkong',
  );
  static const String cosBucket = String.fromEnvironment(
    'COS_BUCKET',
    defaultValue: 'itouch-csms-1257816844',
  );
  static const String cosUploadFolder = String.fromEnvironment(
    'COS_UPLOAD_FOLDER',
    defaultValue: 'Test',
  );

  static String get _assetBaseUrl {
    final trimmedFolder = cosUploadFolder.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final prefix = trimmedFolder.isEmpty ? '' : '$trimmedFolder/';
    return 'https://$cosBucket.cos.$cosRegion.myqcloud.com/${prefix}Asset';
  }

  static String get landscapeUrl => '$_assetBaseUrl/SS_Landscape.mp4';
  static String get portraitUrl => '$_assetBaseUrl/SS_Portrait.mp4';

  static List<String> get allUrls => [landscapeUrl, portraitUrl];

  /// Returns the portrait fallback URL when [rawOrientation] normalizes to
  /// `portrait`, otherwise returns the landscape fallback URL.
  static String urlForOrientation(String? rawOrientation) {
    final normalized = OrientationService.normalize(rawOrientation);
    return normalized == OrientationService.portrait
        ? portraitUrl
        : landscapeUrl;
  }

  /// Extracts the cached filename for a given COS asset URL.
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
