import 'package:flutter_test/flutter_test.dart';
import 'package:adscreen_revenue/core/services/orientation_service.dart';
import 'package:adscreen_revenue/core/services/system_marketing_videos.dart';

void main() {
  group('SystemMarketingVideos', () {
    test('uses versioned Cloudinary delivery URLs for landscape and portrait', () {
      expect(
        SystemMarketingVideos.landscapeUrl,
        'https://res.cloudinary.com/glade-infotech/video/upload/v1797491886/SS_Landscape.mp4',
      );
      expect(
        SystemMarketingVideos.portraitUrl,
        'https://res.cloudinary.com/glade-infotech/video/upload/v1797491872/SS_Portrait.mp4',
      );
    });

    test('selects portrait URL and filename for portrait orientation', () {
      expect(
        SystemMarketingVideos.urlForOrientation(OrientationService.portrait),
        SystemMarketingVideos.portraitUrl,
      );
      expect(
        SystemMarketingVideos.urlForOrientation(' PORTRAIT '),
        SystemMarketingVideos.portraitUrl,
      );
      expect(
        SystemMarketingVideos.fileNameForOrientation(
          OrientationService.portrait,
        ),
        'SS_Portrait.mp4',
      );
    });

    test('selects landscape COS URL and filename for landscape or missing orientation', () {
      expect(
        SystemMarketingVideos.urlForOrientation(OrientationService.landscape),
        SystemMarketingVideos.landscapeUrl,
      );
      expect(
        SystemMarketingVideos.urlForOrientation(null),
        SystemMarketingVideos.landscapeUrl,
      );
      expect(
        SystemMarketingVideos.urlForOrientation(''),
        SystemMarketingVideos.landscapeUrl,
      );
      expect(
        SystemMarketingVideos.urlForOrientation('unexpected'),
        SystemMarketingVideos.landscapeUrl,
      );
      expect(
        SystemMarketingVideos.fileNameForOrientation(
          OrientationService.landscape,
        ),
        'SS_Landscape.mp4',
      );
    });

    test('tracks both system marketing filenames cleanly', () {
      expect(
        SystemMarketingVideos.allFileNames,
        equals({'SS_Landscape.mp4', 'SS_Portrait.mp4'}),
      );
    });
  });
}
