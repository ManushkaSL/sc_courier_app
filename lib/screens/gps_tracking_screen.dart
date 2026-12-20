import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/delivery_status.dart';
import '../models/delivery_view.dart';
import '../services/location_service.dart';
import '../services/routing_service.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../utils/launchers.dart';
import '../widgets/app_ui.dart';

const _defaultCenter = LatLng(6.9271, 79.8612);

class GpsTrackingScreen extends StatefulWidget {
  const GpsTrackingScreen({super.key});

  static const String routeName = '/gps_tracking';

  @override
  State<GpsTrackingScreen> createState() => _GpsTrackingScreenState();
}

class _GpsTrackingScreenState extends State<GpsTrackingScreen> {
  final _locationService = LocationService();
  final _supabaseService = SupabaseService();
  final _routingService = RoutingService();
  final _mapController = MapController();

  List<Map<String, dynamic>> _deliveries = [];
  Map<String, dynamic>? _selected;
  RouteResult? _route;
  LatLng? _lastRouteOrigin;
  LatLng? _lastRouteTarget;
  bool _isRouting = false;
  bool _isLoading = true;
  bool _isTrackingBusy = false;
  bool _isUpdatingStatus = false;
  bool _mapReady = false;
  bool _followRider = true;

  /// Addresses already sent to the geocoder, so a failed lookup is not
  /// retried on every GPS fix (the public geocoder blocks clients that do).
  final _geocodeAttempted = <String>{};

  @override
  void initState() {
    super.initState();
    _locationService.addListener(_onLocationChanged);
    _loadDeliveries();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_selected != null) return;
    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is Map && args['delivery'] is Map) {
      _selected = Map<String, dynamic>.from(args['delivery'] as Map);
    }
  }

  @override
  void dispose() {
    _locationService.removeListener(_onLocationChanged);
    _mapController.dispose();
    super.dispose();
  }

  // Data ---------------------------------------------------------------------

  Future<void> _loadDeliveries() async {
    try {
      final deliveries = await _supabaseService.getAssignedDeliveries();
      if (!mounted) return;
      final open = deliveries.where((d) => DeliveryView(d).stage.isOpen);

      setState(() {
        _deliveries = open.toList();
        _isLoading = false;
        final selectedId = DeliveryView(_selected ?? const {}).id;
        // Prefer the fresh copy of the delivery we were opened with.
        final fresh = _deliveries.where(
          (d) => DeliveryView(d).id == selectedId,
        );
        if (fresh.isNotEmpty) {
          _selected = fresh.first;
        } else if (_selected == null && _deliveries.isNotEmpty) {
          _selected = _deliveries.firstWhere(
            (d) => DeliveryView(d).stage != DeliveryStage.assigned,
            orElse: () => _deliveries.first,
          );
        }
      });
      _fitView();
      _updateRoute();
    } catch (error) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      showAppSnack(context, "Couldn't load deliveries: $error", error: true);
    }
  }

  void _onLocationChanged() {
    if (!mounted) return;
    setState(() {});
    if (_followRider) _fitView();
    _updateRoute();
  }

  LatLng? get _riderPoint {
    final position = _locationService.currentPosition;
    if (position == null) return null;
    return LatLng(position.latitude, position.longitude);
  }

  DeliveryView? get _view =>
      _selected == null ? null : DeliveryView(_selected!);

  LatLng? get _target => _view?.nextStopPoint;

  /// Road route from the rider to the next stop; refreshed after the rider
  /// has moved a little, not on every GPS fix.
  Future<void> _updateRoute() async {
    final view = _view;
    if (view == null) return;

    var target = view.nextStopPoint;
    if (target == null) {
      target = await _geocodeNextStop(view);
      if (target == null) return;
    }

    final rider = _riderPoint;
    if (rider == null || _isRouting) return;

    final sameTarget = _lastRouteTarget == target;
    final movedLittle =
        _lastRouteOrigin != null &&
        const Distance().as(LengthUnit.Meter, _lastRouteOrigin!, rider) < 35;
    if (_route != null && sameTarget && movedLittle) return;

    _isRouting = true;
    try {
      final route = await _routingService.getRoute(
        start: rider,
        destination: target,
      );
      if (!mounted) return;
      setState(() {
        _route = route;
        _lastRouteOrigin = rider;
        _lastRouteTarget = target;
      });
    } finally {
      _isRouting = false;
    }
  }

  /// Older deliveries only have an address; look it up once.
  Future<LatLng?> _geocodeNextStop(DeliveryView view) async {
    final address = view.nextStopAddress;
    if (address == null || !_geocodeAttempted.add(address)) return null;

    final point = await _routingService.geocodeAddress(address);
    if (point == null || !mounted || _selected == null) return null;

    final pickup = view.isHeadingToPickup;
    setState(() {
      _selected![pickup ? 'pickup_latitude' : 'delivery_latitude'] =
          point.latitude;
      _selected![pickup ? 'pickup_longitude' : 'delivery_longitude'] =
          point.longitude;
    });
    _fitView();
    return point;
  }

  // Actions ------------------------------------------------------------------

  void _select(Map<String, dynamic> delivery) {
    setState(() {
      _selected = delivery;
      _route = null;
      _lastRouteTarget = null;
      _followRider = true;
    });
    if (_locationService.isTracking) {
      _locationService.setActiveDelivery(DeliveryView(delivery).id);
    }
    _fitView();
    _updateRoute();
  }

  Future<void> _toggleTracking() async {
    if (_isTrackingBusy) return;
    setState(() => _isTrackingBusy = true);

    if (_locationService.isTracking) {
      await _locationService.stopTracking();
    } else {
      final error = await _locationService.startTracking(
        activeDeliveryId: _view?.id,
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
    }
    if (mounted) setState(() => _isTrackingBusy = false);
  }

  Future<void> _runAction(DeliveryAction action) async {
    final view = _view;
    final id = view?.id;
    if (view == null || id == null || _isUpdatingStatus) return;

    if (action.confirm) {
      final confirmed = await confirmAction(
        context,
        title: 'Mark as delivered?',
        message: 'Only do this after handing the parcel to the recipient.',
        confirmLabel: 'Delivered',
      );
      if (!confirmed) return;
    }

    setState(() => _isUpdatingStatus = true);
    try {
      await _supabaseService.updateDeliveryStatus(id, action.status);
      if (!mounted) return;

      setState(() {
        _selected?['status'] = action.status;
        _route = null;
        _lastRouteTarget = null;
      });

      if (action.status == 'accepted' && !_locationService.isTracking) {
        await _locationService.startTracking(activeDeliveryId: id);
      }

      if (action.status == 'completed') {
        await _finishDelivery(id);
      } else {
        if (mounted) {
          showAppSnack(
            context,
            'Marked as ${DeliveryStage.fromStatus(action.status).label.toLowerCase()}',
          );
        }
        _fitView();
        _updateRoute();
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

  /// Moves on to the next open job. Live location is only switched off when
  /// nothing is left, so other customers keep seeing the rider.
  Future<void> _finishDelivery(String id) async {
    final remaining = _deliveries
        .where((d) => DeliveryView(d).id != id)
        .where((d) => DeliveryView(d).stage.isOpen)
        .toList();

    if (remaining.isEmpty) {
      await _locationService.stopTracking();
    } else {
      _locationService.setActiveDelivery(DeliveryView(remaining.first).id);
    }
    if (!mounted) return;

    setState(() {
      _deliveries = remaining;
      _selected = remaining.isEmpty ? null : remaining.first;
      _route = null;
      _lastRouteTarget = null;
    });
    showAppSnack(
      context,
      remaining.isEmpty
          ? 'Delivered! All jobs done.'
          : 'Delivered! ${remaining.length} more to go.',
    );
    _fitView();
    _updateRoute();
  }

  // Map ----------------------------------------------------------------------

  void _fitView() {
    if (!_mapReady) return;
    final points = [?_riderPoint, ?_target];
    if (points.isEmpty) {
      final view = _view;
      final any = [?view?.pickupPoint, ?view?.dropPoint];
      if (any.isNotEmpty) _mapController.move(any.first, 14);
      return;
    }
    if (points.length == 1) {
      _mapController.move(points.first, 15.5);
      return;
    }
    _mapController.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(points),
        padding: const EdgeInsets.fromLTRB(60, 140, 60, 340),
        maxZoom: 16.5,
      ),
    );
  }

  void _recenter() {
    setState(() => _followRider = true);
    _fitView();
  }

  // UI -----------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final rider = _riderPoint;
    final view = _view;
    final heading = _locationService.currentPosition?.heading ?? 0;

    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: rider ?? view?.nextStopPoint ?? _defaultCenter,
              initialZoom: 14,
              onMapReady: () {
                _mapReady = true;
                _fitView();
              },
              onPositionChanged: (_, hasGesture) {
                if (hasGesture && _followRider) {
                  setState(() => _followRider = false);
                }
              },
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.example.sc_courier',
              ),
              if (_route != null && _route!.points.length > 1)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: _route!.points,
                      strokeWidth: 9,
                      color: Colors.black.withValues(alpha: 0.35),
                    ),
                    Polyline(
                      points: _route!.points,
                      strokeWidth: 6,
                      color: AppColors.brand,
                    ),
                  ],
                )
              else if (rider != null && _target != null)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: [rider, _target!],
                      strokeWidth: 4,
                      color: AppColors.brand.withValues(alpha: 0.8),
                      pattern: StrokePattern.dashed(segments: const [10, 10]),
                    ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  for (final delivery in _deliveries)
                    if (!identical(delivery, _selected))
                      ..._stopMarkers(DeliveryView(delivery), faded: true),
                  if (view != null) ..._stopMarkers(view),
                  if (rider != null)
                    Marker(
                      point: rider,
                      width: 56,
                      height: 56,
                      child: _RiderMarker(heading: heading),
                    ),
                ],
              ),
              const RichAttributionWidget(
                alignment: AttributionAlignment.bottomLeft,
                attributions: [TextSourceAttribution('OpenStreetMap')],
              ),
            ],
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                children: [
                  _MapButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: 'Back',
                    onTap: () => Navigator.maybePop(context),
                  ),
                  const Spacer(),
                  _TrackingPill(
                    isTracking: _locationService.isTracking,
                    isBusy: _isTrackingBusy,
                    onTap: _toggleTracking,
                  ),
                ],
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 16, bottom: 12),
                    child: _MapButton(
                      icon: _followRider
                          ? Icons.my_location_rounded
                          : Icons.location_searching_rounded,
                      tooltip: 'Re-centre',
                      highlighted: _followRider,
                      onTap: _recenter,
                    ),
                  ),
                  _BottomPanel(
                    isLoading: _isLoading,
                    deliveries: _deliveries,
                    selected: _selected,
                    route: _route,
                    isBusy: _isUpdatingStatus,
                    isTracking: _locationService.isTracking,
                    onSelect: _select,
                    onAction: _runAction,
                    onStartTracking: _toggleTracking,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Marker> _stopMarkers(DeliveryView view, {bool faded = false}) {
    final heading = view.isHeadingToPickup;
    return [
      if (view.pickupPoint != null)
        Marker(
          point: view.pickupPoint!,
          width: faded ? 30 : 44,
          height: faded ? 30 : 44,
          child: _StopMarker(
            icon: Icons.inventory_2_rounded,
            color: AppColors.info,
            faded: faded || !heading,
          ),
        ),
      if (view.dropPoint != null)
        Marker(
          point: view.dropPoint!,
          width: faded ? 30 : 44,
          height: faded ? 30 : 44,
          child: _StopMarker(
            icon: Icons.flag_rounded,
            color: AppColors.brand,
            faded: faded || heading,
          ),
        ),
    ];
  }
}

class _MapButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool highlighted;

  const _MapButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      shape: const CircleBorder(side: BorderSide(color: AppColors.border)),
      elevation: 4,
      shadowColor: Colors.black54,
      child: IconButton(
        onPressed: onTap,
        tooltip: tooltip,
        iconSize: 22,
        padding: const EdgeInsets.all(12),
        color: highlighted ? AppColors.brand : AppColors.text,
        icon: Icon(icon),
      ),
    );
  }
}

class _TrackingPill extends StatelessWidget {
  final bool isTracking;
  final bool isBusy;
  final VoidCallback onTap;

  const _TrackingPill({
    required this.isTracking,
    required this.isBusy,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = isTracking ? AppColors.success : AppColors.textMuted;
    return Material(
      color: AppColors.surface,
      elevation: 4,
      shadowColor: Colors.black54,
      shape: StadiumBorder(
        side: BorderSide(
          color: isTracking
              ? AppColors.success.withValues(alpha: 0.5)
              : AppColors.border,
        ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: isBusy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 16, 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isBusy)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Icon(
                  isTracking
                      ? Icons.sensors_rounded
                      : Icons.sensors_off_rounded,
                  size: 18,
                  color: color,
                ),
              const SizedBox(width: 8),
              Text(
                isTracking ? 'Sharing location' : 'Location off',
                style: TextStyle(
                  color: isTracking ? AppColors.text : AppColors.textMuted,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BottomPanel extends StatelessWidget {
  final bool isLoading;
  final List<Map<String, dynamic>> deliveries;
  final Map<String, dynamic>? selected;
  final RouteResult? route;
  final bool isBusy;
  final bool isTracking;
  final ValueChanged<Map<String, dynamic>> onSelect;
  final ValueChanged<DeliveryAction> onAction;
  final VoidCallback onStartTracking;

  const _BottomPanel({
    required this.isLoading,
    required this.deliveries,
    required this.selected,
    required this.route,
    required this.isBusy,
    required this.isTracking,
    required this.onSelect,
    required this.onAction,
    required this.onStartTracking,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: Border.all(color: AppColors.border),
        boxShadow: const [
          BoxShadow(
            color: Colors.black54,
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 250),
        alignment: Alignment.bottomCenter,
        child: _content(context),
      ),
    );
  }

  Widget _content(BuildContext context) {
    if (isLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final selected = this.selected;
    if (selected == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'No active deliveries',
            style: TextStyle(
              color: AppColors.text,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Your route appears here once a job is assigned.',
            style: TextStyle(color: AppColors.textMuted, fontSize: 14),
          ),
          if (!isTracking) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onStartTracking,
              icon: const Icon(Icons.sensors_rounded),
              label: const Text('Share my location'),
            ),
          ],
        ],
      );
    }

    final view = DeliveryView(selected);
    final action = view.nextAction;
    final heading = view.isHeadingToPickup;
    final accent = heading ? AppColors.info : AppColors.brand;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (deliveries.length > 1) ...[
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: deliveries.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final d = deliveries[i];
                final isSelected =
                    DeliveryView(d).id == DeliveryView(selected).id;
                return ChoiceChip(
                  label: Text(DeliveryView(d).reference),
                  selected: isSelected,
                  onSelected: (_) => onSelect(d),
                  showCheckmark: false,
                  selectedColor: AppColors.brand.withValues(alpha: 0.2),
                  backgroundColor: AppColors.surfaceHigh,
                  side: BorderSide(
                    color: isSelected ? AppColors.brand : Colors.transparent,
                  ),
                  labelStyle: TextStyle(
                    color: isSelected ? AppColors.text : AppColors.textMuted,
                    fontWeight: FontWeight.w700,
                  ),
                  shape: const StadiumBorder(),
                );
              },
            ),
          ),
          const SizedBox(height: 14),
        ],
        Row(
          children: [
            IconBubble(
              icon: heading ? Icons.inventory_2_rounded : Icons.flag_rounded,
              color: accent,
              size: 44,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    heading ? 'PICK UP' : 'DELIVER TO',
                    style: TextStyle(
                      color: accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    view.nextStopAddress ?? 'Address not provided',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.text,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            _Metric(
              icon: Icons.schedule_rounded,
              value: route?.formattedDuration ?? '—',
            ),
            const SizedBox(width: 8),
            _Metric(
              icon: Icons.route_rounded,
              value: route?.formattedDistance ?? '—',
            ),
            const Spacer(),
            StatusBadge(status: view.rawStatus, compact: true),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            IconButton(
              onPressed: () => navigateTo(
                context,
                point: view.nextStopPoint,
                address: view.nextStopAddress,
              ),
              tooltip: 'Navigate in Maps',
              style: IconButton.styleFrom(
                backgroundColor: AppColors.surfaceHighest,
                fixedSize: const Size(54, 54),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
              icon: const Icon(Icons.navigation_rounded),
            ),
            const SizedBox(width: 10),
            if (action != null)
              Expanded(
                child: FilledButton.icon(
                  onPressed: isBusy ? null : () => onAction(action),
                  style: action.status == 'completed'
                      ? FilledButton.styleFrom(
                          backgroundColor: AppColors.success,
                          foregroundColor: Colors.black,
                        )
                      : null,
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
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  final IconData icon;
  final String value;

  const _Metric({required this.icon, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(40),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: AppColors.textMuted),
          const SizedBox(width: 6),
          Text(
            value,
            style: const TextStyle(
              color: AppColors.text,
              fontSize: 13,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

/// The rider: an arrow pointing where they are heading.
class _RiderMarker extends StatelessWidget {
  final double heading;

  const _RiderMarker({required this.heading});

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: AppColors.brand.withValues(alpha: 0.18),
          ),
        ),
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: AppColors.brand,
            border: Border.all(color: Colors.white, width: 3),
            boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 8)],
          ),
          child: Transform.rotate(
            angle: heading * 3.1415926535 / 180,
            child: const Icon(
              Icons.navigation_rounded,
              color: Colors.white,
              size: 16,
            ),
          ),
        ),
      ],
    );
  }
}

class _StopMarker extends StatelessWidget {
  final IconData icon;
  final Color color;
  final bool faded;

  const _StopMarker({
    required this.icon,
    required this.color,
    this.faded = false,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: faded ? 0.55 : 1,
      child: Container(
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 8)],
        ),
        child: FittedBox(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(icon, color: Colors.white),
          ),
        ),
      ),
    );
  }
}
