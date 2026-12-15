import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'player_screen.dart';
import '../widgets/diagnostics_hud.dart';
import '../../core/services/device_info_service.dart';

class ControlConsoleScreen extends StatefulWidget {
  const ControlConsoleScreen({super.key});

  @override
  State<ControlConsoleScreen> createState() => _ControlConsoleScreenState();
}

class _ControlConsoleScreenState extends State<ControlConsoleScreen> {
  final _deviceInfo = DeviceInfoService();
  Timer? _vitalsTimer;
  Map<String, dynamic>? _vitals;
  bool _isFullscreen = false;
  bool _isMuted = false;
  final GlobalKey _playerKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _startVitalsLoop();
  }

  void _startVitalsLoop() {
    _vitalsTimer = Timer.periodic(const Duration(seconds: 2), (timer) async {
      final vitals = await _deviceInfo.getVitals();
      if (mounted) {
        setState(() {
          _vitals = vitals;
        });
      }
    });
  }

  @override
  void dispose() {
    _vitalsTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isPortrait = size.height > size.width;

    return KeyboardListener(
      focusNode: FocusNode(),
      autofocus: true,
      onKeyEvent: (event) {
        if (event is KeyDownEvent) {
          if (event.logicalKey == LogicalKeyboardKey.escape && _isFullscreen) {
            setState(() {
              _isFullscreen = false;
            });
          }
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            _isFullscreen
                ? Positioned.fill(
                    child: PlayerScreen(
                      key: _playerKey,
                      isMuted: _isMuted,
                    ),
                  )
                : isPortrait
                    ? Column(
                        children: [
                          Expanded(
                            flex: 5,
                            child: _buildPlayoutPortPanel(isPortrait: true),
                          ),
                          Expanded(
                            flex: 5,
                            child: DiagnosticsHUD(
                              onClose: () {},
                              isEmbedded: true,
                            ),
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            flex: 5,
                            child: _buildPlayoutPortPanel(isPortrait: false),
                          ),
                          Expanded(
                            flex: 5,
                            child: DiagnosticsHUD(
                              onClose: () {}, // Refresh logic or no-op when embedded
                              isEmbedded: true,
                            ),
                          ),
                        ],
                      ),
            if (_isFullscreen) ...[
              Positioned(
                bottom: 24,
                left: 24,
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
                        onPressed: () {
                          setState(() {
                            _isFullscreen = false;
                          });
                        },
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                bottom: 24,
                right: 24,
                child: PointerInterceptor(
                  child: SafeArea(
                    child: Container(
                      decoration: BoxDecoration(
                        color: const Color(0xCC000000),
                        borderRadius: BorderRadius.circular(30),
                        border: Border.all(
                          color: _isMuted
                              ? Colors.redAccent.withValues(alpha: 0.8)
                              : Colors.greenAccent.withValues(alpha: 0.8),
                          width: 1.5,
                        ),
                        boxShadow: const [
                          BoxShadow(color: Colors.black87, blurRadius: 10, spreadRadius: 1),
                        ],
                      ),
                      child: IconButton(
                        icon: Icon(
                          _isMuted ? Icons.volume_off : Icons.volume_up,
                          color: _isMuted ? Colors.redAccent : Colors.greenAccent,
                          size: 22,
                        ),
                        tooltip: _isMuted ? 'Unmute Audio' : 'Mute Audio',
                        padding: const EdgeInsets.all(12),
                        onPressed: () {
                          setState(() {
                            _isMuted = !_isMuted;
                          });
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPlayoutPortPanel({required bool isPortrait}) {
    return Container(
      padding: EdgeInsets.all(isPortrait ? 16 : 24),
      decoration: BoxDecoration(
        border: isPortrait
            ? const Border(bottom: BorderSide(color: Colors.white10))
            : const Border(right: BorderSide(color: Colors.white10)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'AdOrbit Playout Port',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: isPortrait ? 17 : 20,
                        fontWeight: FontWeight.bold,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const Text(
                      'Simulated Android TV physical display output',
                      style: TextStyle(color: Colors.grey, fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: () {
                  setState(() {
                    _isMuted = !_isMuted;
                  });
                },
                tooltip: _isMuted ? 'Unmute Audio' : 'Mute Audio',
                style: IconButton.styleFrom(
                  backgroundColor: _isMuted
                      ? Colors.red.withValues(alpha: 0.2)
                      : Colors.green.withValues(alpha: 0.2),
                  side: BorderSide(
                    color: _isMuted
                        ? Colors.redAccent.withValues(alpha: 0.4)
                        : Colors.greenAccent.withValues(alpha: 0.4),
                  ),
                  padding: const EdgeInsets.all(8),
                ),
                icon: Icon(
                  _isMuted ? Icons.volume_off : Icons.volume_up,
                  color: _isMuted ? Colors.redAccent : Colors.greenAccent,
                  size: 18,
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                onPressed: () {
                  setState(() {
                    _isFullscreen = true;
                  });
                },
                icon: const Icon(Icons.play_arrow, size: 16),
                label: const Text('TV Fullscreen', style: TextStyle(fontSize: 12)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blueAccent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
              ),
            ],
          ),
          SizedBox(height: isPortrait ? 12 : 40),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF020810),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white10),
              ),
              clipBehavior: Clip.antiAlias,
              child: PlayerScreen(
                key: _playerKey,
                isMuted: _isMuted,
              ),
            ),
          ),
          SizedBox(height: isPortrait ? 12 : 20),
          _buildFooterMiniStats(),
        ],
      ),
    );
  }

  Widget _buildFooterMiniStats() {
    final double cpu = _vitals?['cpu_load'] ?? 0.05;
    final double ram = _vitals?['ram_usage'] ?? 0.45;
    final double temp = _vitals?['temperature'] ?? 36.0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(color: Colors.pinkAccent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'FALLBACK OFFLINE PLAYBACK ACTIVE', 
              style: TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.bold),
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ),
          const SizedBox(width: 12),
          _footerStat('CPU', '${(cpu * 100).toStringAsFixed(1)}%', Colors.blueAccent),
          const SizedBox(width: 12),
          _footerStat('RAM', '${(ram * 100).toStringAsFixed(1)}%', Colors.greenAccent),
          const SizedBox(width: 12),
          _footerStat('TEMP', '${temp.toStringAsFixed(1)}°C', Colors.pinkAccent),
        ],
      ),
    );
  }

  Widget _footerStat(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(label, style: const TextStyle(color: Colors.white38, fontSize: 8)),
        Text(value, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.bold)),
      ],
    );
  }
}
