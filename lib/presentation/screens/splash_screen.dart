import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'control_console_screen.dart';
import 'provisioning_screen.dart';
import '../../core/services/orientation_service.dart';
import '../../core/services/secure_storage_service.dart';
import '../../core/services/device_info_service.dart';
import '../../core/network/dio_client.dart';
import '../../data/local/isar_database_manager.dart';
import '../../domain/models/screen_config.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _orbitController;

  @override
  void initState() {
    super.initState();
    _orbitController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat();
    _navigateToNext();
  }

  @override
  void dispose() {
    _orbitController.dispose();
    super.dispose();
  }

  Future<void> _navigateToNext() async {
    await Future.delayed(const Duration(seconds: 3));
    
    if (!mounted) return;

    final secureStorage = SecureStorageService();
    final deviceInfo = DeviceInfoService();
    final dioClient = DioClient();

    bool isPaired = false;

    try {
      final serialNumber = await deviceInfo.getSerialNumber();
      final response = await dioClient.dio.post(
        '/android/screens/init',
        data: {'serialNumber': serialNumber},
      );

      if (response.statusCode == 200) {
        final Map<String, dynamic> responseData = response.data;
        final Map<String, dynamic> bodyData = responseData.containsKey('data') 
            ? (responseData['data'] as Map<String, dynamic>? ?? {}) 
            : responseData;

        final bool paired = bodyData['paired'] == true || 
            (bodyData.containsKey('screenToken') && bodyData['screenToken'] != null && bodyData['screenToken'].toString().isNotEmpty);

        if (paired) {
          final screenId = bodyData['screenId'].toString();
          final screenToken = bodyData['screenToken'].toString();
          await secureStorage.saveScreenCredentials(screenId, screenToken);
          final configMap = bodyData['config'];
          if (configMap is Map) {
            final batchSize =
                (configMap['metricsUploadBatchSize'] as num?)?.toInt() ?? 50;
            final heartbeatSec =
                (configMap['heartbeatIntervalSeconds'] as num?)?.toInt() ?? 60;
            await IsarDatabaseManager.saveConfig(
              ScreenConfig(
                screenId: screenId,
                screenToken: screenToken,
                heartbeatIntervalSeconds: heartbeatSec,
                metricsUploadBatchSize: batchSize.clamp(1, 500),
              ),
            );
          }
          final orientation = OrientationService.extractFromPayload(bodyData);
          await OrientationService.applyOrientation(orientation);
          isPaired = true;
        } else {
          await secureStorage.clearCredentials();
          await OrientationService.resetToDefault();
          isPaired = false;
        }
      } else {
        isPaired = await secureStorage.hasCredentials();
        await OrientationService.initFromStorage();
      }
    } catch (e) {
      debugPrint('Startup init screen check failed: $e. Falling back to local credentials.');
      isPaired = await secureStorage.hasCredentials();
      await OrientationService.initFromStorage();
    }

    if (!mounted) return;

    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => isPaired ? const ControlConsoleScreen() : const ProvisioningScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF040914),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 196,
              height: 196,
              child: AnimatedBuilder(
                animation: _orbitController,
                builder: (context, child) {
                  final t = _orbitController.value;
                  final pulse = 1.0 + 0.03 * math.sin(t * 2 * math.pi);
                  return Stack(
                    alignment: Alignment.center,
                    children: [
                      // Soft ambient glow behind the logo
                      Container(
                        width: 128,
                        height: 128,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFFFF6B00).withValues(alpha: 0.22),
                              blurRadius: 36,
                              spreadRadius: 6,
                            ),
                          ],
                        ),
                      ),
                      // App logo with gentle breathing pulse
                      Transform.scale(
                        scale: pulse,
                        child: child,
                      ),
                      // Tilted orbital ring sweep matching the AdOrbit logo
                      CustomPaint(
                        size: const Size(196, 196),
                        painter: _OrbitRingPainter(progress: t),
                      ),
                    ],
                  );
                },
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(28),
                  child: Image.asset(
                    'assets/icons/app_icon.webp',
                    width: 112,
                    height: 112,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 24),
            const Text(
              'AdOrbit',
              style: TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OrbitRingPainter extends CustomPainter {
  final double progress;

  _OrbitRingPainter({required this.progress});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final rx = size.width * 0.46;
    final ry = size.height * 0.22;
    const tiltRadians = -0.36; // Matches the tilted orange orbit in app_icon.webp

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(tiltRadians);

    final rect = Rect.fromCenter(
      center: Offset.zero,
      width: rx * 2,
      height: ry * 2,
    );

    // Subtle static orbit track
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..color = const Color(0xFFFF7A00).withValues(alpha: 0.16);
    canvas.drawOval(rect, trackPaint);

    // Animated sweeping arc
    final startAngle = progress * 2 * math.pi;
    const sweepAngle = math.pi * 0.85;
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round
      ..shader = const SweepGradient(
        colors: [
          Color(0x00FF5E00),
          Color(0xFFFF6B00),
          Color(0xFFFFB300),
        ],
      ).createShader(rect);

    canvas.drawArc(rect, startAngle, sweepAngle, false, arcPaint);

    // Orbiting glow dot at the leading tip of the arc
    final tipAngle = startAngle + sweepAngle;
    final tipX = rx * math.cos(tipAngle);
    final tipY = ry * math.sin(tipAngle);
    final tipGlow = Paint()
      ..color = const Color(0xFFFFB300).withValues(alpha: 0.45)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);
    final tipCore = Paint()..color = const Color(0xFFFFCC4D);

    canvas.drawCircle(Offset(tipX, tipY), 6.0, tipGlow);
    canvas.drawCircle(Offset(tipX, tipY), 3.0, tipCore);

    canvas.restore();
  }

  @override
  bool shouldRepaint(_OrbitRingPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
