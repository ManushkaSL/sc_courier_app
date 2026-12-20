import 'dart:async';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'rider_service.dart';
import 'supabase_service.dart';

class LocationService extends ChangeNotifier {
  // Singleton
  static final LocationService _instance = LocationService._internal();
  factory LocationService() => _instance;
  LocationService._internal();

  // Tracking survives an app restart: these record that the rider had it on,
  // so the dashboard can turn it back on after the OS kills the app.
  static const _prefTrackingEnabled = 'location_tracking_enabled';
  static const _prefTrackingRiderId = 'location_tracking_rider_id';
  static const _prefActiveDeliveryId = 'location_tracking_delivery_id';

  bool _isTracking = false;
  Position? _currentPosition;
  String _statusMessage = 'GPS tracking is off';
  StreamSubscription<Position>? _positionStream;
  String? _trackingRiderId;
  String? _activeDeliveryId;
  Future<String?>? _startInFlight;
  final _supabaseService = SupabaseService();

  bool get isTracking => _isTracking;
  Position? get currentPosition => _currentPosition;
  String get statusMessage => _statusMessage;
  String? get activeDeliveryId => _activeDeliveryId;

  void setActiveDelivery(String? deliveryId) {
    _activeDeliveryId = deliveryId;
    notifyListeners();
    if (_isTracking) unawaited(_persistTrackingState());
  }

  /// Returns null if permission is granted, otherwise a reason string.
  Future<String?> _ensurePermission() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      return 'Location services are disabled on this device.';
    }

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        return 'Location permission denied.';
      }
    }
    if (permission == LocationPermission.deniedForever) {
      return 'Location permission permanently denied. Enable it in device settings.';
    }
    return null;
  }

  /// Starts GPS tracking. Returns an error message on failure, null on success.
  ///
  /// Safe to call while tracking is already running: it only updates the
  /// active delivery instead of opening a second GPS stream.
  Future<String?> startTracking({String? activeDeliveryId}) {
    if (activeDeliveryId != null) {
      _activeDeliveryId = activeDeliveryId;
    }

    if (_isTracking && _positionStream != null) {
      notifyListeners();
      unawaited(_persistTrackingState());
      return Future.value(null);
    }

    // Accept, the GPS screen and resume-on-launch can all ask at once; they
    // share one start so only one stream is ever opened.
    return _startInFlight ??= _startTracking().whenComplete(() {
      _startInFlight = null;
    });
  }

  Future<String?> _startTracking() async {
    final riderId = _supabaseService.currentUser?.id;
    if (riderId == null) {
      _statusMessage = 'Sign in before starting GPS tracking.';
      notifyListeners();
      return _statusMessage;
    }

    final error = await _ensurePermission();
    if (error != null) {
      _statusMessage = error;
      notifyListeners();
      return error;
    }

    _isTracking = true;
    _trackingRiderId = riderId;
    _statusMessage = 'Getting current location...';
    notifyListeners();

    const initialSettings = LocationSettings(
      accuracy: LocationAccuracy.high,
      timeLimit: Duration(seconds: 18),
    );

    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: initialSettings,
      );
      await _handlePosition(position);
    } on TimeoutException {
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown == null) {
        await _resetTrackingState();
        _statusMessage =
            'Could not get GPS location. Move near a window and try again.';
        notifyListeners();
        return _statusMessage;
      }
      await _handlePosition(lastKnown);
      _statusMessage =
          'Using last known location. Waiting for live GPS update...';
      notifyListeners();
    } catch (e) {
      await _resetTrackingState();
      _statusMessage = 'Location error: $e';
      notifyListeners();
      return _statusMessage;
    }

    // The rider stopped tracking while the first fix was still coming in.
    if (!_isTracking) return null;

    try {
      _positionStream =
          Geolocator.getPositionStream(
            locationSettings: _streamSettings(),
          ).listen(
            (position) async => _handlePosition(position),
            onError: _handleStreamError,
          );
    } catch (e) {
      await _resetTrackingState();
      _statusMessage = 'Location error: $e';
      notifyListeners();
      return _statusMessage;
    }

    await _persistTrackingState();
    return null;
  }

  /// Settings for the continuous stream.
  ///
  /// A plain [LocationSettings] stops delivering updates soon after the screen
  /// locks, which freezes the rider on the customer's map. On Android the
  /// stream runs inside a foreground service (the ongoing notification is what
  /// the OS requires for that); on iOS background updates are enabled, which
  /// needs the `location` entry in UIBackgroundModes.
  LocationSettings _streamSettings() {
    const distanceFilter = 10;

    if (kIsWeb) {
      return const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilter,
      );
    }

    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: distanceFilter,
          intervalDuration: const Duration(seconds: 5),
          foregroundNotificationConfig: const ForegroundNotificationConfig(
            notificationTitle: 'Sharing your live location',
            notificationText:
                'Customers can follow their parcel while you are on a delivery.',
            notificationChannelName: 'Live delivery tracking',
            notificationIcon: AndroidResource(name: 'ic_notification'),
            enableWakeLock: true,
            setOngoing: true,
            color: Color(0xFFF97316),
          ),
        );
      case TargetPlatform.iOS:
        return AppleSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: distanceFilter,
          activityType: ActivityType.automotiveNavigation,
          pauseLocationUpdatesAutomatically: false,
          allowBackgroundLocationUpdates: true,
          showBackgroundLocationIndicator: true,
        );
      default:
        return const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: distanceFilter,
        );
    }
  }

  /// The stream died (for example location was switched off). The saved
  /// "tracking on" flag is kept, so the next launch tries again.
  Future<void> _handleStreamError(Object error) async {
    await _resetTrackingState();
    _statusMessage = 'Location error: $error';
    notifyListeners();
  }

  /// Turns tracking back on if it was running when the app last closed.
  ///
  /// Returns an error message when tracking should be running but could not
  /// start, so the caller can tell the rider. Returns null when tracking was
  /// resumed or was never on.
  Future<String?> resumeIfNeeded() async {
    if (_isTracking) return null;

    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_prefTrackingEnabled) != true) return null;

    final riderId = _supabaseService.currentUser?.id;
    final savedRiderId = prefs.getString(_prefTrackingRiderId);
    if (riderId == null || savedRiderId != riderId) {
      // Saved by a different rider on this phone: never resume their session.
      await _clearPersistedState();
      return null;
    }

    return startTracking(
      activeDeliveryId: prefs.getString(_prefActiveDeliveryId),
    );
  }

  Future<void> stopTracking() async {
    final riderId = _trackingRiderId ?? _supabaseService.currentUser?.id;
    await _resetTrackingState();
    await _clearPersistedState();
    notifyListeners();

    if (riderId != null) {
      try {
        await RiderService().markRiderLocationOffline(riderId);
      } catch (e) {
        _statusMessage = 'GPS tracking is off. Offline sync failed: $e';
        notifyListeners();
      }
    }
  }

  Future<void> _resetTrackingState() async {
    await _positionStream?.cancel();
    _positionStream = null;
    _isTracking = false;
    _trackingRiderId = null;
    _activeDeliveryId = null;
    _currentPosition = null;
    _statusMessage = 'GPS tracking is off';
  }

  Future<void> _persistTrackingState() async {
    final riderId = _trackingRiderId;
    if (riderId == null) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefTrackingEnabled, true);
    await prefs.setString(_prefTrackingRiderId, riderId);
    final deliveryId = _activeDeliveryId;
    if (deliveryId == null) {
      await prefs.remove(_prefActiveDeliveryId);
    } else {
      await prefs.setString(_prefActiveDeliveryId, deliveryId);
    }
  }

  Future<void> _clearPersistedState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefTrackingEnabled);
    await prefs.remove(_prefTrackingRiderId);
    await prefs.remove(_prefActiveDeliveryId);
  }

  Future<void> _handlePosition(Position position) async {
    _currentPosition = position;
    _statusMessage =
        '${position.latitude.toStringAsFixed(5)}, '
        '${position.longitude.toStringAsFixed(5)}';
    notifyListeners();
    await _publishPosition(position);
  }

  Future<void> _publishPosition(Position position) async {
    final riderId = _trackingRiderId;
    if (riderId == null) return;

    try {
      await RiderService().updateRiderLiveLocation(
        riderId: riderId,
        latitude: position.latitude,
        longitude: position.longitude,
        accuracy: position.accuracy,
        speed: position.speed,
        heading: position.heading,
      );
    } catch (e) {
      _statusMessage = 'Location saved locally. Sync failed: $e';
      notifyListeners();
    }
  }

  /// Opens the device app-settings page for manual permission grant.
  Future<void> openAppSettings() => Geolocator.openAppSettings();

  /// Opens the device location-settings page.
  Future<void> openLocationSettings() => Geolocator.openLocationSettings();
}
