import 'dart:async';

import 'package:flutter/material.dart';

import '../main.dart';
import '../models/delivery_status.dart';
import '../models/delivery_view.dart';
import '../models/rider_availability.dart';
import '../services/location_service.dart';
import '../services/push_notification_service.dart';
import '../services/rider_service.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../utils/launchers.dart';
import '../widgets/app_ui.dart';
import 'delivery_details_screen.dart';
import 'extend_delivery_screen.dart';
import 'gps_tracking_screen.dart';
import 'login_screen.dart';
import 'notifications_screen.dart';
import 'settings_screen.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  static const String routeName = '/dashboard';

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

enum _DeliveryTab { active, history }

class _DashboardScreenState extends State<DashboardScreen> {
  final _locationService = LocationService();
  final _supabaseService = SupabaseService();
  final _pushService = PushNotificationService();

  String _riderName = '';
  String? _photoUrl;
  List<Map<String, dynamic>> _deliveries = [];
  DeliveryStats _stats = const DeliveryStats();
  bool _isLoading = true;
  bool _isRedirectingToLogin = false;
  RiderAvailability _availability = RiderAvailability.offline;
  bool _isSavingAvailability = false;
  bool _isTogglingTracking = false;
  _DeliveryTab _tab = _DeliveryTab.active;

  StreamSubscription<String>? _tokenRefreshSubscription;
  int _unreadNotifications = 0;
  Future<void> Function()? _unsubscribeDeliveries;
  Future<void> Function()? _unsubscribeNotifications;
  Timer? _realtimeDebounce;
  bool _didTryResumeTracking = false;

  @override
  void initState() {
    super.initState();
    _locationService.addListener(_onLocationChanged);
    _loadData();
    _registerForPush();
    _unsubscribeDeliveries = _supabaseService.subscribeToDeliveryChanges(
      _onRemoteChange,
    );
  }

  @override
  void dispose() {
    _locationService.removeListener(_onLocationChanged);
    _tokenRefreshSubscription?.cancel();
    _realtimeDebounce?.cancel();
    _unsubscribeDeliveries?.call();
    _unsubscribeNotifications?.call();
    super.dispose();
  }

  // Data ---------------------------------------------------------------------

  /// One assignment can touch a trip and several delivery rows at once, so a
  /// burst of realtime events becomes a single refetch.
  void _onRemoteChange() {
    _realtimeDebounce?.cancel();
    _realtimeDebounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _refreshDeliveries();
    });
  }

  Future<void> _registerForPush() async {
    try {
      final token = await _pushService.getFCMToken();
      if (token != null) await _supabaseService.saveDeviceToken(token);

      _tokenRefreshSubscription = _pushService.onTokenRefresh(
        _supabaseService.saveDeviceToken,
      );

      final currentUser = await _supabaseService.currentUserOrRestored();
      if (currentUser != null && mounted) {
        _unsubscribeNotifications = _supabaseService.subscribeToNotifications(
          currentUser.id,
          _loadUnreadCount,
        );
      }
    } catch (e) {
      debugPrint('Could not register for push notifications: $e');
    }

    // A notification that cold-started the app opens here, after the splash.
    final launchPayload = _pushService.takeLaunchPayload();
    if (launchPayload != null && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) openFromNotification(launchPayload);
      });
    }
  }

  Future<void> _loadUnreadCount() async {
    try {
      final count = await _supabaseService.unreadNotificationCount();
      if (mounted) setState(() => _unreadNotifications = count);
    } catch (e) {
      debugPrint('Could not load unread notifications: $e');
    }
  }

  Future<void> _loadData() async {
    try {
      final currentUser = await _supabaseService.currentUserOrRestored();
      if (!mounted) return;
      if (currentUser == null) {
        _redirectToLogin();
        return;
      }

      unawaited(_resumeTrackingIfNeeded());

      final profile = await RiderService().getRiderByUid(currentUser.id);
      final deliveries = await _supabaseService.getAssignedDeliveries();
      unawaited(_loadUnreadCount());
      if (!mounted) return;

      setState(() {
        _riderName = _profileValue(profile, const ['Name', 'full_name']) ?? '';
        _photoUrl = _profileValue(profile, const [
          'Profile_Photo_Url',
          'profile_photo_url',
        ]);
        _availability = _supabaseService.availabilityFromProfile(profile);
        _applyDeliveries(deliveries);
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      showAppSnack(context, "Couldn't load your deliveries: $e", error: true);
    }
  }

  Future<void> _refreshDeliveries() async {
    try {
      final deliveries = await _supabaseService.getAssignedDeliveries();
      unawaited(_loadUnreadCount());
      if (!mounted) return;
      setState(() => _applyDeliveries(deliveries));
    } catch (e) {
      debugPrint('Could not refresh deliveries: $e');
    }
  }

  void _applyDeliveries(List<Map<String, dynamic>> deliveries) {
    _deliveries = deliveries;
    _stats = DeliveryStats.fromDeliveries(deliveries);
  }

  /// Tracking was on when the app last closed, or the OS killed the app while
  /// it ran: turn it back on so customers keep seeing the rider.
  Future<void> _resumeTrackingIfNeeded() async {
    if (_didTryResumeTracking) return;
    _didTryResumeTracking = true;

    final error = await _locationService.resumeIfNeeded();
    if (error == null || !mounted) return;
    showAppSnack(
      context,
      'Live location is paused: $error',
      error: true,
      action: SnackBarAction(
        label: 'Settings',
        onPressed: _locationService.openAppSettings,
      ),
    );
  }

  // Actions ------------------------------------------------------------------

  Future<void> _setAvailability(RiderAvailability selected) async {
    if (_isSavingAvailability || selected == _availability) return;

    final previous = _availability;
    // Optimistic: flips right away and reverts if the write fails.
    setState(() {
      _availability = selected;
      _isSavingAvailability = true;
    });

    try {
      final currentUser = await _supabaseService.currentUserOrRestored();
      if (!mounted) return;
      if (currentUser == null) {
        _redirectToLogin();
        return;
      }
      await _supabaseService.updateRiderAvailability(
        riderId: currentUser.id,
        availability: selected,
      );
      if (!mounted) return;
      showAppSnack(context, "You're now ${selected.label.toLowerCase()}");
    } catch (e) {
      if (!mounted) return;
      setState(() => _availability = previous);
      showAppSnack(
        context,
        e.toString().replaceFirst('Exception: ', ''),
        error: true,
      );
    } finally {
      if (mounted) setState(() => _isSavingAvailability = false);
    }
  }

  Future<void> _toggleTracking(bool turnOn) async {
    if (_isTogglingTracking) return;
    setState(() => _isTogglingTracking = true);

    if (turnOn) {
      final error = await _locationService.startTracking(
        activeDeliveryId: DeliveryView(_currentJob ?? const {}).id,
      );
      if (mounted && error != null) {
        showAppSnack(
          context,
          error,
          error: true,
          action: SnackBarAction(
            label: 'Settings',
            onPressed: _locationService.openAppSettings,
          ),
        );
      }
    } else {
      await _locationService.stopTracking();
    }

    if (mounted) setState(() => _isTogglingTracking = false);
  }

  void _redirectToLogin() {
    if (_isRedirectingToLogin) return;
    _isRedirectingToLogin = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.pushNamedAndRemoveUntil(
        context,
        LoginScreen.routeName,
        (_) => false,
      );
    });
  }

  void _onLocationChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _openNotifications() async {
    await Navigator.pushNamed(context, NotificationsScreen.routeName);
    if (mounted) await _loadUnreadCount();
  }

  Future<void> _openSettings() async {
    final changed = await Navigator.pushNamed(
      context,
      SettingsScreen.routeName,
    );
    if (mounted && changed == true) await _loadData();
  }

  Future<void> _openDeliveryDetails(Map<String, dynamic> delivery) async {
    await Navigator.pushNamed(
      context,
      DeliveryDetailsScreen.routeName,
      arguments: delivery,
    );
    if (mounted) await _refreshDeliveries();
  }

  Future<void> _openMap([Map<String, dynamic>? delivery]) async {
    await Navigator.pushNamed(
      context,
      GpsTrackingScreen.routeName,
      arguments: delivery == null ? null : {'delivery': delivery},
    );
    if (mounted) await _refreshDeliveries();
  }

  // Derived ------------------------------------------------------------------

  /// The delivery the rider is working on right now, if any.
  Map<String, dynamic>? get _currentJob {
    for (final delivery in _deliveries) {
      final stage = DeliveryView(delivery).stage;
      if (stage == DeliveryStage.accepted ||
          stage == DeliveryStage.pickedUp ||
          stage == DeliveryStage.inTransit) {
        return delivery;
      }
    }
    return null;
  }

  List<Map<String, dynamic>> get _tabDeliveries {
    final current = _currentJob;
    final list = _deliveries.where((d) {
      final open = DeliveryView(d).stage.isOpen;
      return _tab == _DeliveryTab.active ? open : !open;
    }).toList();
    // The current job already has its own card above the list.
    if (_tab == _DeliveryTab.active && current != null) {
      list.removeWhere((d) => identical(d, current));
    }
    return list;
  }

  int get _historyCount =>
      _deliveries.where((d) => !DeliveryView(d).stage.isOpen).length;

  String? _profileValue(Map<String, dynamic>? profile, List<String> keys) {
    if (profile == null) return null;
    for (final key in keys) {
      final value = profile[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    return null;
  }

  // UI -----------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final currentJob = _currentJob;
    final tabDeliveries = _tabDeliveries;

    return Scaffold(
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          final added = await Navigator.pushNamed(
            context,
            ExtendDeliveryScreen.routeName,
          );
          if (added == true && mounted) await _refreshDeliveries();
        },
        tooltip: 'New delivery',
        child: const Icon(Icons.add_rounded, size: 28),
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _loadData,
          color: AppColors.brand,
          backgroundColor: AppColors.surface,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                sliver: SliverList.list(
                  children: [
                    _Header(
                      name: _riderName,
                      photoUrl: _photoUrl,
                      unread: _unreadNotifications,
                      onNotifications: _openNotifications,
                      onSettings: _openSettings,
                    ),
                    const SizedBox(height: 20),
                    _AvailabilitySelector(
                      value: _availability,
                      isSaving: _isSavingAvailability,
                      onChanged: _setAvailability,
                    ),
                    const SizedBox(height: 12),
                    _TrackingCard(
                      isTracking: _locationService.isTracking,
                      isBusy: _isTogglingTracking,
                      onToggle: _toggleTracking,
                      onOpenMap: () => _openMap(currentJob),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: StatTile(
                            label: 'To pick up',
                            value: _stats.toPickUp,
                            icon: Icons.inventory_2_outlined,
                            color: AppColors.info,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: StatTile(
                            label: 'On the way',
                            value: _stats.onTheWay,
                            icon: Icons.local_shipping_outlined,
                            color: AppColors.brand,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: StatTile(
                            label: 'Delivered',
                            value: _stats.delivered,
                            icon: Icons.task_alt_rounded,
                            color: AppColors.success,
                          ),
                        ),
                      ],
                    ),
                    if (currentJob != null) ...[
                      const SizedBox(height: 24),
                      const SectionLabel('Current job'),
                      _CurrentJobCard(
                        delivery: currentJob,
                        onOpen: () => _openDeliveryDetails(currentJob),
                        onMap: () => _openMap(currentJob),
                      ),
                    ],
                    const SizedBox(height: 24),
                    _TabSwitcher(
                      tab: _tab,
                      activeCount: _stats.active,
                      historyCount: _historyCount,
                      onChanged: (tab) => setState(() => _tab = tab),
                    ),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
              if (_isLoading)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (tabDeliveries.isEmpty)
                SliverToBoxAdapter(
                  child: _tab == _DeliveryTab.active
                      ? EmptyState(
                          icon: Icons.inbox_outlined,
                          title: currentJob == null
                              ? 'No deliveries yet'
                              : 'Nothing else queued',
                          message: _availability.acceptsNewDeliveries
                              ? 'New jobs appear here the moment they are assigned.'
                              : 'Go available to start receiving jobs.',
                        )
                      : const EmptyState(
                          icon: Icons.history_rounded,
                          title: 'No past deliveries',
                        ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  sliver: SliverList.separated(
                    itemCount: tabDeliveries.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (_, index) {
                      final delivery = tabDeliveries[index];
                      return DeliveryCard(
                        delivery: delivery,
                        onTap: () => _openDeliveryDetails(delivery),
                      );
                    },
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 96)),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  final String name;
  final String? photoUrl;
  final int unread;
  final VoidCallback onNotifications;
  final VoidCallback onSettings;

  const _Header({
    required this.name,
    required this.photoUrl,
    required this.unread,
    required this.onNotifications,
    required this.onSettings,
  });

  String get _greeting {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    final firstName = name.trim().split(RegExp(r'\s+')).first;

    return Row(
      children: [
        GestureDetector(
          onTap: onSettings,
          child: AppAvatar(name: name, imageUrl: photoUrl, size: 48),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _greeting,
                style: const TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                firstName.isEmpty ? 'Rider' : firstName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                ),
              ),
            ],
          ),
        ),
        _HeaderButton(
          icon: Icons.notifications_none_rounded,
          tooltip: 'Notifications',
          badge: unread,
          onTap: onNotifications,
        ),
        const SizedBox(width: 8),
        _HeaderButton(
          icon: Icons.settings_outlined,
          tooltip: 'Settings',
          onTap: onSettings,
        ),
      ],
    );
  }
}

class _HeaderButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final int badge;

  const _HeaderButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.badge = 0,
  });

  @override
  Widget build(BuildContext context) {
    return Badge(
      isLabelVisible: badge > 0,
      label: Text(badge > 99 ? '99+' : '$badge'),
      backgroundColor: AppColors.brand,
      textColor: Colors.white,
      offset: const Offset(-2, 2),
      child: IconButton(
        onPressed: onTap,
        tooltip: tooltip,
        style: IconButton.styleFrom(
          backgroundColor: AppColors.surface,
          fixedSize: const Size(46, 46),
          side: const BorderSide(color: AppColors.border),
        ),
        icon: Icon(icon, size: 22),
      ),
    );
  }
}

/// Three-way switch: one tap changes the rider's work state.
class _AvailabilitySelector extends StatelessWidget {
  final RiderAvailability value;
  final bool isSaving;
  final ValueChanged<RiderAvailability> onChanged;

  const _AvailabilitySelector({
    required this.value,
    required this.isSaving,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          for (final option in RiderAvailability.values)
            Expanded(child: _segment(option)),
        ],
      ),
    );
  }

  Widget _segment(RiderAvailability option) {
    final selected = option == value;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: selected
            ? option.color.withValues(alpha: 0.16)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: isSaving ? null : () => onChanged(option),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (selected && isSaving)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: option.color,
                    ),
                  )
                else
                  Icon(
                    option.icon,
                    size: 17,
                    color: selected ? option.color : AppColors.textFaint,
                  ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    option.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? AppColors.text : AppColors.textMuted,
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackingCard extends StatelessWidget {
  final bool isTracking;
  final bool isBusy;
  final ValueChanged<bool> onToggle;
  final VoidCallback onOpenMap;

  const _TrackingCard({
    required this.isTracking,
    required this.isBusy,
    required this.onToggle,
    required this.onOpenMap,
  });

  @override
  Widget build(BuildContext context) {
    final color = isTracking ? AppColors.success : AppColors.textMuted;

    return AppCard(
      onTap: onOpenMap,
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      borderColor: isTracking
          ? AppColors.success.withValues(alpha: 0.35)
          : AppColors.border,
      child: Row(
        children: [
          _PulseDot(active: isTracking, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Live location',
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  isTracking ? 'Customers can see you' : 'Off',
                  style: TextStyle(
                    color: color,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: onOpenMap,
            tooltip: 'Open map',
            icon: const Icon(Icons.map_outlined),
          ),
          if (isBusy)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
            )
          else
            Switch(value: isTracking, onChanged: onToggle),
        ],
      ),
    );
  }
}

/// Status dot that gently pulses while location is being shared.
class _PulseDot extends StatefulWidget {
  final bool active;
  final Color color;

  const _PulseDot({required this.active, required this.color});

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void initState() {
    super.initState();
    if (widget.active) _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant _PulseDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.active && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 40,
      height: 40,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, _) {
          final t = _controller.value;
          return Stack(
            alignment: Alignment.center,
            children: [
              if (widget.active)
                Container(
                  width: 16 + 24 * t,
                  height: 16 + 24 * t,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color.withValues(alpha: 0.35 * (1 - t)),
                  ),
                ),
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.color.withValues(alpha: 0.12),
                ),
                child: Icon(
                  widget.active
                      ? Icons.my_location_rounded
                      : Icons.location_disabled_rounded,
                  color: widget.color,
                  size: 20,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Highlighted card for the job in progress, with its next stop.
class _CurrentJobCard extends StatelessWidget {
  final Map<String, dynamic> delivery;
  final VoidCallback onOpen;
  final VoidCallback onMap;

  const _CurrentJobCard({
    required this.delivery,
    required this.onOpen,
    required this.onMap,
  });

  @override
  Widget build(BuildContext context) {
    final view = DeliveryView(delivery);
    final headingToPickup = view.isHeadingToPickup;

    return AppCard(
      onTap: onOpen,
      padding: const EdgeInsets.all(18),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [AppColors.brand.withValues(alpha: 0.22), AppColors.surface],
      ),
      borderColor: AppColors.brand.withValues(alpha: 0.4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  view.reference,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              StatusBadge(status: view.rawStatus),
            ],
          ),
          const SizedBox(height: 12),
          StageProgress(step: view.stepNumber),
          const SizedBox(height: 16),
          Text(
            headingToPickup ? 'NEXT: PICK UP' : 'NEXT: DELIVER TO',
            style: TextStyle(
              color: headingToPickup ? AppColors.info : AppColors.brandLight,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            view.nextStopAddress ?? 'Address not provided',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: AppColors.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
          if (!headingToPickup && view.recipientName != null) ...[
            const SizedBox(height: 4),
            Text(
              view.recipientName!,
              style: const TextStyle(color: AppColors.textMuted, fontSize: 13),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => navigateTo(
                    context,
                    point: view.nextStopPoint,
                    address: view.nextStopAddress,
                  ),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  icon: const Icon(Icons.navigation_rounded, size: 20),
                  label: const Text('Navigate'),
                ),
              ),
              const SizedBox(width: 10),
              IconButton(
                onPressed: onMap,
                tooltip: 'Live map',
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.surfaceHighest,
                  fixedSize: const Size(48, 48),
                ),
                icon: const Icon(Icons.map_outlined),
              ),
              const SizedBox(width: 10),
              IconButton(
                onPressed: onOpen,
                tooltip: 'Details',
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.surfaceHighest,
                  fixedSize: const Size(48, 48),
                ),
                icon: const Icon(Icons.arrow_forward_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TabSwitcher extends StatelessWidget {
  final _DeliveryTab tab;
  final int activeCount;
  final int historyCount;
  final ValueChanged<_DeliveryTab> onChanged;

  const _TabSwitcher({
    required this.tab,
    required this.activeCount,
    required this.historyCount,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _chip('Active', activeCount, _DeliveryTab.active),
        const SizedBox(width: 8),
        _chip('History', historyCount, _DeliveryTab.history),
      ],
    );
  }

  Widget _chip(String label, int count, _DeliveryTab value) {
    final selected = tab == value;
    return Material(
      color: selected ? AppColors.text : AppColors.surface,
      shape: StadiumBorder(
        side: BorderSide(color: selected ? AppColors.text : AppColors.border),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () => onChanged(value),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Text(
            '$label  $count',
            style: TextStyle(
              color: selected ? AppColors.background : AppColors.textMuted,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}

/// A delivery in a list: reference, status, route, recipient and price.
class DeliveryCard extends StatelessWidget {
  final Map<String, dynamic> delivery;
  final VoidCallback onTap;

  const DeliveryCard({super.key, required this.delivery, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final view = DeliveryView(delivery);
    final footer = [?view.recipientName, ?view.priceText].join('  ·  ');

    return AppCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconBubble(
                icon: view.stage.icon,
                color: view.stage.color,
                size: 36,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  view.reference,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              StatusBadge(status: view.rawStatus, compact: true),
            ],
          ),
          const SizedBox(height: 14),
          RouteStops(
            pickup: view.pickupAddress,
            dropoff: view.dropAddress,
            dense: true,
          ),
          if (footer.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Divider(),
            const SizedBox(height: 10),
            Row(
              children: [
                const Icon(
                  Icons.person_outline_rounded,
                  size: 16,
                  color: AppColors.textFaint,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    footer,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
