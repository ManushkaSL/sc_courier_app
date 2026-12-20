import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/delivery_status.dart';
import '../models/delivery_view.dart';
import '../services/location_service.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../utils/launchers.dart';
import '../widgets/app_ui.dart';
import 'gps_tracking_screen.dart';

class DeliveryDetailsScreen extends StatefulWidget {
  const DeliveryDetailsScreen({super.key});

  static const String routeName = '/delivery_details';

  @override
  State<DeliveryDetailsScreen> createState() => _DeliveryDetailsScreenState();
}

class _DeliveryDetailsScreenState extends State<DeliveryDetailsScreen> {
  final _supabaseService = SupabaseService();

  Map<String, dynamic>? _delivery;
  bool _didLoadArguments = false;
  bool _isRefreshing = false;
  bool _isUpdatingStatus = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didLoadArguments) return;
    _didLoadArguments = true;

    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is Map) {
      _delivery = Map<String, dynamic>.from(args);
      _refreshDelivery();
    }
  }

  String? get _id => _delivery == null ? null : DeliveryView(_delivery!).id;

  Future<void> _refreshDelivery() async {
    final id = _id;
    if (id == null) return;

    setState(() => _isRefreshing = true);
    try {
      final latest = await _supabaseService.getDeliveryById(id);
      if (mounted && latest != null) setState(() => _delivery = latest);
    } catch (error) {
      if (mounted) {
        showAppSnack(context, "Couldn't refresh: $error", error: true);
      }
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  Future<void> _runAction(DeliveryAction action) async {
    if (action.confirm) {
      final confirmed = await confirmAction(
        context,
        title: 'Mark as delivered?',
        message: 'Only do this after handing the parcel to the recipient.',
        confirmLabel: 'Delivered',
      );
      if (!confirmed) return;
    }
    await _updateStatus(action.status);
  }

  Future<void> _updateStatus(String status) async {
    final id = _id;
    if (id == null || _isUpdatingStatus) return;

    setState(() => _isUpdatingStatus = true);
    try {
      await _supabaseService.updateDeliveryStatus(id, status);
      if (!mounted) return;
      setState(() => _delivery = {...?_delivery, 'status': status});

      // Accepting starts live location; finishing this job stops it. A failed
      // start is reported, or the rider believes customers can see them.
      final locationService = LocationService();
      String? trackingError;
      if (status == 'accepted') {
        trackingError = await locationService.startTracking(
          activeDeliveryId: id,
        );
      } else if (status == 'completed' || status == 'cancelled') {
        await _handOffTracking(id);
      }
      if (!mounted) return;

      final stage = DeliveryStage.fromStatus(status);
      if (trackingError != null) {
        showAppSnack(
          context,
          '${stage.label} · live location did not start: $trackingError',
          error: true,
          action: SnackBarAction(
            label: 'Settings',
            onPressed: locationService.openAppSettings,
          ),
        );
      } else {
        showAppSnack(context, 'Marked as ${stage.label.toLowerCase()}');
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          error.toString().replaceFirst('Exception: ', ''),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _isUpdatingStatus = false);
    }
  }

  /// Live location keeps running while any other job is still open, and moves
  /// to that job; it stops only when this was the last one.
  Future<void> _handOffTracking(String finishedId) async {
    final locationService = LocationService();
    if (!locationService.isTracking) return;
    try {
      final remaining = (await _supabaseService.getAssignedDeliveries())
          .map(DeliveryView.new)
          .where((v) => v.id != finishedId && v.stage.isOpen)
          .toList();
      if (remaining.isEmpty) {
        await locationService.stopTracking();
      } else if (locationService.activeDeliveryId == finishedId) {
        locationService.setActiveDelivery(remaining.first.id);
      }
    } catch (_) {
      // Unknown whether other jobs remain: keep sharing rather than go dark.
    }
  }

  /// Gives the job back to dispatch so it can be reassigned. The customer's
  /// order is not cancelled.
  Future<void> _releaseDelivery({required bool isNew}) async {
    final id = _id;
    if (id == null || _isUpdatingStatus) return;

    final confirmed = await confirmAction(
      context,
      title: isNew ? 'Decline this delivery?' : 'Hand this delivery back?',
      message: isNew
          ? 'It goes back to dispatch for another rider.'
          : 'Dispatch will give it to another rider. Only do this if you '
                'cannot finish it.',
      confirmLabel: isNew ? 'Decline' : 'Hand back',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    setState(() => _isUpdatingStatus = true);
    try {
      await _supabaseService.releaseDelivery(id);
      await _handOffTracking(id);
      if (!mounted) return;
      showAppSnack(
        context,
        isNew ? 'Delivery declined' : 'Delivery handed back to dispatch',
      );
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _isUpdatingStatus = false);
      showAppSnack(
        context,
        error.toString().replaceFirst('Exception: ', ''),
        error: true,
      );
    }
  }

  void _openMap() {
    Navigator.pushNamed(
      context,
      GpsTrackingScreen.routeName,
      arguments: {'delivery': _delivery},
    );
  }

  @override
  Widget build(BuildContext context) {
    final delivery = _delivery;
    if (delivery == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(
          child: EmptyState(
            icon: Icons.search_off_rounded,
            title: 'Delivery not found',
          ),
        ),
      );
    }

    final view = DeliveryView(delivery);
    final stage = view.stage;

    return Scaffold(
      appBar: AppBar(
        title: Text(view.reference),
        actions: [
          IconButton(
            onPressed: _isRefreshing ? null : _refreshDelivery,
            tooltip: 'Refresh',
            icon: _isRefreshing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.4),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
          if (stage.isOpen && stage != DeliveryStage.assigned)
            PopupMenuButton<String>(
              tooltip: 'More',
              icon: const Icon(Icons.more_vert_rounded),
              onSelected: (_) => _releaseDelivery(isNew: false),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'cancel',
                  child: Row(
                    children: [
                      Icon(
                        Icons.undo_rounded,
                        color: AppColors.danger,
                        size: 20,
                      ),
                      SizedBox(width: 10),
                      Text('Hand back to dispatch'),
                    ],
                  ),
                ),
              ],
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshDelivery,
        color: AppColors.brand,
        backgroundColor: AppColors.surface,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            _ProgressCard(view: view),
            const SizedBox(height: 14),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RouteStops(
                    pickup: view.pickupAddress,
                    dropoff: view.dropAddress,
                    highlightDropoff: !view.isHeadingToPickup,
                    onNavigatePickup:
                        view.pickupAddress == null && view.pickupPoint == null
                        ? null
                        : () => navigateTo(
                            context,
                            point: view.pickupPoint,
                            address: view.pickupAddress,
                          ),
                    onNavigateDropoff:
                        view.dropAddress == null && view.dropPoint == null
                        ? null
                        : () => navigateTo(
                            context,
                            point: view.dropPoint,
                            address: view.dropAddress,
                          ),
                  ),
                  if (view.pickupPoint != null || view.dropPoint != null) ...[
                    const SizedBox(height: 16),
                    _RoutePreview(view: view, onTap: _openMap),
                  ] else ...[
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      onPressed: _openMap,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                      ),
                      icon: const Icon(Icons.map_outlined, size: 20),
                      label: const Text('Open live map'),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 24),
            const SectionLabel('People'),
            AppCard(
              child: Column(
                children: [
                  ContactRow(
                    role: 'Recipient',
                    name: view.recipientName,
                    phone: view.recipientPhone,
                    color: AppColors.brand,
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Divider(),
                  ),
                  ContactRow(
                    role: 'Sender',
                    name: view.senderName,
                    phone: view.senderPhone,
                    color: AppColors.info,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            const SectionLabel('Parcel'),
            _ParcelFacts(view: view),
            const SizedBox(height: 24),
            const SectionLabel('Timeline'),
            AppCard(
              child: Column(
                children: [
                  _TimeRow(
                    icon: Icons.event_rounded,
                    label: 'Scheduled',
                    value: view.scheduledAt,
                  ),
                  _TimeRow(
                    icon: Icons.add_circle_outline_rounded,
                    label: 'Created',
                    value: view.createdAt,
                  ),
                  _TimeRow(
                    icon: Icons.update_rounded,
                    label: 'Last update',
                    value: view.updatedAt,
                    isLast: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: _ActionBar(
        view: view,
        isBusy: _isUpdatingStatus,
        onAction: _runAction,
        onDecline: () => _releaseDelivery(isNew: true),
        onOpenMap: _openMap,
      ),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  final DeliveryView view;

  const _ProgressCard({required this.view});

  @override
  Widget build(BuildContext context) {
    final stage = view.stage;
    final cancelled = stage == DeliveryStage.cancelled;

    return AppCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconBubble(icon: stage.icon, color: stage.color, size: 46),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      stage.label,
                      style: const TextStyle(
                        color: AppColors.text,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      cancelled
                          ? 'This delivery was cancelled'
                          : view.stepNumber == 0
                          ? 'Waiting for you to accept'
                          : 'Step ${view.stepNumber} of 4',
                      style: const TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (!cancelled) ...[
            const SizedBox(height: 18),
            StageProgress(
              step: view.stepNumber,
              color: stage == DeliveryStage.completed
                  ? AppColors.success
                  : AppColors.brand,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < DeliveryView.stepLabels.length; i++)
                  Expanded(
                    child: Text(
                      DeliveryView.stepLabels[i],
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: i < view.stepNumber
                            ? AppColors.text
                            : AppColors.textFaint,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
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

class _ParcelFacts extends StatelessWidget {
  final DeliveryView view;

  const _ParcelFacts({required this.view});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          child: FactCell(
            icon: Icons.inventory_2_outlined,
            label: 'Package',
            value: view.packageDescription,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: FactCell(
                icon: Icons.scale_outlined,
                label: 'Weight',
                value: view.weightText,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FactCell(
                icon: Icons.straighten_rounded,
                label: 'Distance',
                value: view.distanceText,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: FactCell(
            icon: Icons.payments_outlined,
            label: 'Price',
            value: view.priceText,
          ),
        ),
      ],
    );
  }
}

class _TimeRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final DateTime? value;
  final bool isLast;

  const _TimeRow({
    required this.icon,
    required this.label,
    required this.value,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 14),
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppColors.textFaint),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                color: AppColors.textMuted,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Text(
            formatDateTime(value),
            style: TextStyle(
              color: value == null ? AppColors.textFaint : AppColors.text,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

/// Pinned bottom bar holding the one action that moves the job forward.
class _ActionBar extends StatelessWidget {
  final DeliveryView view;
  final bool isBusy;
  final ValueChanged<DeliveryAction> onAction;
  final VoidCallback onDecline;
  final VoidCallback onOpenMap;

  const _ActionBar({
    required this.view,
    required this.isBusy,
    required this.onAction,
    required this.onDecline,
    required this.onOpenMap,
  });

  @override
  Widget build(BuildContext context) {
    final stage = view.stage;
    final action = view.nextAction;

    Widget content;
    if (stage == DeliveryStage.completed) {
      content = const InlineBanner(
        message: 'Delivered. Nice work!',
        color: AppColors.success,
        icon: Icons.verified_rounded,
      );
    } else if (stage == DeliveryStage.cancelled) {
      content = const InlineBanner(
        message: 'This delivery was cancelled.',
        icon: Icons.cancel_outlined,
      );
    } else if (action == null) {
      return const SizedBox.shrink();
    } else {
      final primary = FilledButton.icon(
        onPressed: isBusy ? null : () => onAction(action),
        style: FilledButton.styleFrom(
          backgroundColor: stage == DeliveryStage.inTransit
              ? AppColors.success
              : AppColors.brand,
          foregroundColor: stage == DeliveryStage.inTransit
              ? Colors.black
              : Colors.white,
        ),
        icon: isBusy
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: Colors.white,
                ),
              )
            : Icon(action.icon),
        label: Text(action.label),
      );

      content = Row(
        children: [
          if (stage == DeliveryStage.assigned)
            OutlinedButton(
              onPressed: isBusy ? null : onDecline,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(110, 54),
                foregroundColor: AppColors.danger,
                side: BorderSide(
                  color: AppColors.danger.withValues(alpha: 0.5),
                ),
              ),
              child: const Text('Decline'),
            )
          else
            IconButton(
              onPressed: onOpenMap,
              tooltip: 'Live map',
              style: IconButton.styleFrom(
                backgroundColor: AppColors.surfaceHighest,
                fixedSize: const Size(54, 54),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
              icon: const Icon(Icons.map_outlined),
            ),
          const SizedBox(width: 10),
          Expanded(child: primary),
        ],
      );
    }

    return Container(
      decoration: const BoxDecoration(
        color: AppColors.background,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: content,
        ),
      ),
    );
  }
}

class _RoutePreview extends StatelessWidget {
  final DeliveryView view;
  final VoidCallback onTap;

  const _RoutePreview({required this.view, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final pickup = view.pickupPoint;
    final drop = view.dropPoint;
    final points = [?pickup, ?drop];

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: SizedBox(
        height: 170,
        child: Stack(
          children: [
            FlutterMap(
              options: MapOptions(
                initialCenter: points.first,
                initialZoom: 13,
                initialCameraFit: points.length > 1
                    ? CameraFit.bounds(
                        bounds: LatLngBounds.fromPoints(points),
                        padding: const EdgeInsets.all(36),
                      )
                    : null,
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.none,
                ),
                onTap: (_, _) => onTap(),
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.sc_courier',
                ),
                if (pickup != null && drop != null)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: [pickup, drop],
                        strokeWidth: 4,
                        color: AppColors.brand,
                        pattern: StrokePattern.dashed(segments: const [10, 8]),
                      ),
                    ],
                  ),
                MarkerLayer(
                  markers: [
                    if (pickup != null) _marker(pickup, AppColors.info),
                    if (drop != null) _marker(drop, AppColors.brand),
                  ],
                ),
              ],
            ),
            Positioned(
              right: 10,
              bottom: 10,
              child: FilledButton.icon(
                onPressed: onTap,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  backgroundColor: AppColors.background.withValues(alpha: 0.9),
                  foregroundColor: AppColors.text,
                ),
                icon: const Icon(Icons.open_in_full_rounded, size: 16),
                label: const Text('Live map', style: TextStyle(fontSize: 13)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Marker _marker(LatLng point, Color color) {
    return Marker(
      point: point,
      width: 26,
      height: 26,
      child: Container(
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 6)],
        ),
      ),
    );
  }
}
