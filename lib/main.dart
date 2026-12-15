import 'package:flutter/material.dart';
import 'presentation/screens/splash_screen.dart';
import 'presentation/widgets/orientation_fallback_wrapper.dart';
import 'core/services/background_service_manager.dart';
import 'core/services/orientation_service.dart';
import 'data/local/isar_database_manager.dart';

final RouteObserver<PageRoute> routeObserver = RouteObserver<PageRoute>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Local Database
  await IsarDatabaseManager.init();

  // Apply persisted screen orientation (defaults to landscape when absent)
  await OrientationService.initFromStorage();

  // Initialize Background Service
  await BackgroundServiceManager.initializeService();
  
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AdOrbit Player',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        primarySwatch: Colors.blue,
        useMaterial3: true,
      ),
      builder: (context, child) => OrientationFallbackWrapper(
        child: child ?? const SizedBox.shrink(),
      ),
      navigatorObservers: [routeObserver],
      home: const SplashScreen(),
    );
  }
}
