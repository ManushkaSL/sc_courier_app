import 'dart:async';

import 'package:flutter/material.dart';
import 'screens/splash_screen.dart';
import 'screens/login_screen.dart';
import 'screens/register_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/profile_settings_screen.dart';
import 'screens/extend_delivery_screen.dart';
import 'screens/gps_tracking_screen.dart';
import 'screens/delivery_details_screen.dart';
import 'screens/notifications_screen.dart';
import 'services/supabase_service.dart';
import 'services/push_notification_service.dart';
import 'theme/app_theme.dart';
import 'widgets/app_ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await SupabaseService().initialize();
    await PushNotificationService().initialize();
    runApp(const MyApp());
  } catch (error, stackTrace) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'app startup',
      ),
    );
    runApp(StartupErrorApp(error: error));
  }
}

class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({super.key, required this.error});

  final Object error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: EmptyState(
              icon: Icons.cloud_off_rounded,
              title: "Couldn't start the app",
              message:
                  '$error\n\nCheck your connection and open the app again.',
            ),
          ),
        ),
      ),
    );
  }
}

/// Lets a tapped notification navigate without a BuildContext.
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  StreamSubscription<Map<String, dynamic>>? _notificationTapSubscription;

  @override
  void initState() {
    super.initState();
    // Taps that arrive while the app is running. A tap that cold-started the
    // app is handled by the dashboard instead, so it does not race the splash
    // screen's own navigation.
    _notificationTapSubscription = PushNotificationService().onNotificationTap
        .listen(openFromNotification);
  }

  @override
  void dispose() {
    _notificationTapSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      title: 'SC Courier Rider',
      theme: AppTheme.dark,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.dark,
      initialRoute: SplashScreen.routeName,
      routes: {
        SplashScreen.routeName: (context) => const SplashScreen(),
        LoginScreen.routeName: (context) => const LoginScreen(),
        RegisterScreen.routeName: (context) => const RegisterScreen(),
        DashboardScreen.routeName: (context) => const DashboardScreen(),
        SettingsScreen.routeName: (context) => const SettingsScreen(),
        ProfileSettingsScreen.routeName: (context) =>
            const ProfileSettingsScreen(),
        ExtendDeliveryScreen.routeName: (context) =>
            const ExtendDeliveryScreen(),
        GpsTrackingScreen.routeName: (context) => const GpsTrackingScreen(),
        DeliveryDetailsScreen.routeName: (context) =>
            const DeliveryDetailsScreen(),
        NotificationsScreen.routeName: (context) => const NotificationsScreen(),
      },
    );
  }
}

/// Opens whatever a notification points at: the delivery if it names one,
/// otherwise the inbox.
void openFromNotification(Map<String, dynamic> data) {
  final navigator = navigatorKey.currentState;
  if (navigator == null) return;

  final deliveryId = data['delivery_id']?.toString().trim();
  if (deliveryId != null && deliveryId.isNotEmpty) {
    navigator.pushNamed(
      DeliveryDetailsScreen.routeName,
      arguments: {'id': deliveryId},
    );
    return;
  }

  navigator.pushNamed(NotificationsScreen.routeName);
}
