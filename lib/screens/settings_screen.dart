import 'package:flutter/material.dart';

import '../services/location_service.dart';
import '../services/push_notification_service.dart';
import '../services/rider_service.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_ui.dart';
import 'login_screen.dart';
import 'profile_settings_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  static const String routeName = '/settings';

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _locationService = LocationService();
  final _supabaseService = SupabaseService();

  bool _profileChanged = false;
  bool _isLoggingOut = false;
  String? _name;
  String? _photoUrl;
  String? _vehicle;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    try {
      final user = await _supabaseService.currentUserOrRestored();
      if (user == null) return;
      final profile = await RiderService().getRiderByUid(user.id);
      if (!mounted || profile == null) return;

      String? read(List<String> keys) {
        for (final key in keys) {
          final value = profile[key];
          if (value is String && value.trim().isNotEmpty) return value.trim();
        }
        return null;
      }

      setState(() {
        _name = read(const ['Name', 'full_name']);
        _photoUrl = read(const ['Profile_Photo_Url', 'profile_photo_url']);
        _vehicle = [
          ?read(const ['Vehicle_Type', 'vehicle_type']),
          ?read(const ['Vehicle_Number', 'Vehicle_No', 'vehicle_number']),
        ].join(' · ');
      });
    } catch (_) {
      // The header falls back to the login email.
    }
  }

  Future<void> _openProfile() async {
    final result = await Navigator.pushNamed(
      context,
      ProfileSettingsScreen.routeName,
    );
    if (!mounted || result == null) return;

    _profileChanged = true;
    final photoProblem = result is Map ? result['photoProblem'] : null;
    if (photoProblem is String) {
      showAppSnack(context, photoProblem, error: true);
    } else {
      showAppSnack(context, 'Profile saved');
    }
    await _loadProfile();
  }

  Future<void> _logout() async {
    final confirmed = await confirmAction(
      context,
      title: 'Log out?',
      message: 'Live location sharing stops when you log out.',
      confirmLabel: 'Log out',
      destructive: true,
    );
    if (!confirmed) return;

    setState(() => _isLoggingOut = true);

    // Always, not only while tracking: it also clears the saved "resume
    // tracking" flag and marks the rider offline for customers.
    await _locationService.stopTracking();

    // Unregister the phone before signing out: afterwards the delete is
    // blocked by row level security, and the next rider to sign in here
    // would receive the previous rider's assignments.
    final pushService = PushNotificationService();
    final token = await pushService.getFCMToken();
    if (token != null) {
      try {
        await _supabaseService.removeDeviceToken(token);
      } catch (_) {
        // Signing out matters more than tidying the token table.
      }
    }
    await pushService.deleteToken();
    await _supabaseService.signOut();

    if (!mounted) return;
    Navigator.pushNamedAndRemoveUntil(
      context,
      LoginScreen.routeName,
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final email = _supabaseService.currentUser?.email;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _profileChanged);
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            tooltip: 'Back',
            onPressed: () => Navigator.pop(context, _profileChanged),
          ),
          title: const Text('Settings'),
        ),
        body: BusyOverlay(
          isLoading: _isLoggingOut,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              AppCard(
                onTap: _openProfile,
                padding: const EdgeInsets.all(18),
                child: Row(
                  children: [
                    AppAvatar(name: _name, imageUrl: _photoUrl, size: 60),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _name ?? 'Your profile',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.text,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (email != null)
                            Text(
                              email,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.textMuted,
                                fontSize: 13,
                              ),
                            ),
                          if (_vehicle != null && _vehicle!.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              _vehicle!,
                              style: const TextStyle(
                                color: AppColors.brandLight,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.textFaint,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
              const SectionLabel('Location'),
              _SettingsGroup(
                children: [
                  _SettingsRow(
                    icon: Icons.location_on_outlined,
                    color: AppColors.success,
                    title: 'Location permission',
                    onTap: _locationService.openAppSettings,
                  ),
                  _SettingsRow(
                    icon: Icons.gps_fixed_rounded,
                    color: AppColors.info,
                    title: 'Device GPS',
                    onTap: _locationService.openLocationSettings,
                  ),
                ],
              ),
              const SizedBox(height: 28),
              const SectionLabel('Account'),
              _SettingsGroup(
                children: [
                  _SettingsRow(
                    icon: Icons.person_outline_rounded,
                    color: AppColors.brand,
                    title: 'Edit profile',
                    onTap: _openProfile,
                  ),
                  _SettingsRow(
                    icon: Icons.logout_rounded,
                    color: AppColors.danger,
                    title: 'Log out',
                    destructive: true,
                    onTap: _logout,
                  ),
                ],
              ),
              const SizedBox(height: 32),
              const Center(
                child: Text(
                  'SC Courier Rider',
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  final List<Widget> children;

  const _SettingsGroup({required this.children});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const Divider(indent: 64),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final VoidCallback onTap;
  final bool destructive;

  const _SettingsRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.onTap,
    this.destructive = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        child: Row(
          children: [
            IconBubble(icon: icon, color: color, size: 38),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: destructive ? AppColors.danger : AppColors.text,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (!destructive)
              const Icon(
                Icons.chevron_right_rounded,
                color: AppColors.textFaint,
              ),
          ],
        ),
      ),
    );
  }
}
