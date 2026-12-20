import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import 'delivery_status.dart';

/// The next thing a rider does with a delivery, as one button.
class DeliveryAction {
  /// Status key written to the database.
  final String status;
  final String label;
  final IconData icon;

  /// Asks for confirmation first; used where a mistap is costly.
  final bool confirm;

  const DeliveryAction(
    this.status,
    this.label,
    this.icon, {
    this.confirm = false,
  });
}

/// Read-only view over a delivery row, whichever table it came from.
///
/// [SupabaseService] already maps both tables onto shared keys; this class is
/// the one place the screens read them, so every screen shows the same thing.
class DeliveryView {
  final Map<String, dynamic> data;

  const DeliveryView(this.data);

  String? get id => _text(const ['id']);

  /// What the rider and customer quote: ATR number, PD-12, or the delivery id.
  String get reference =>
      _text(const ['tracking_code', 'parcel_id', 'id']) ?? '—';

  String? get rawStatus => _text(const ['status']);
  DeliveryStage get stage => DeliveryStage.fromStatus(rawStatus);

  bool get isPersonal => data['is_personal_delivery'] == true;

  String? get pickupAddress => _text(const [
    'pickup_address',
    'pick_location',
    'pickLocation',
    'sender_address',
  ]);

  String? get dropAddress => _text(const [
    'delivery_address',
    'drop_address',
    'drop_location',
    'dropLocation',
    'dropoff_address',
  ]);

  LatLng? get pickupPoint => _point(
    const ['pickup_latitude', 'pickup_lat', 'pick_lat'],
    const ['pickup_longitude', 'pickup_lng', 'pick_lng'],
  );

  LatLng? get dropPoint => _point(
    const ['delivery_latitude', 'drop_lat', 'dropoff_lat', 'delivery_lat'],
    const ['delivery_longitude', 'drop_lng', 'dropoff_lng', 'delivery_lng'],
  );

  String? get recipientName =>
      _text(const ['recipient_name', 'receiver_name', 'customer_name']);
  String? get recipientPhone =>
      _text(const ['recipient_phone', 'receiver_phone', 'customer_phone']);
  String? get senderName => _text(const ['sender_name']);
  String? get senderPhone => _text(const ['sender_phone']);

  String? get packageDescription =>
      _text(const ['package_description', 'description', 'parcel_description']);

  String? get weightText {
    final value = _text(const ['weight', 'item_weight']);
    if (value == null) return null;
    final number = num.tryParse(value);
    if (number == null) return value;
    return '${_trim(number)} kg';
  }

  String? get distanceText {
    final value = _text(const ['distance', 'distance_km']);
    if (value == null) return null;
    final number = num.tryParse(value);
    if (number == null) return value;
    return '${_trim(number)} km';
  }

  String? get priceText {
    final value = _text(const ['price', 'amount', 'delivery_fee']);
    if (value == null) return null;
    final number = num.tryParse(value);
    if (number == null) return value;
    return 'LKR ${number.toStringAsFixed(2)}';
  }

  DateTime? get scheduledAt => _date(const ['scheduled_at']);
  DateTime? get createdAt =>
      _date(const ['created_at', 'createdAt', 'created_at_iso']);
  DateTime? get updatedAt => _date(const ['updated_at', 'updatedAt']);

  /// Where the rider is heading now: pickup until the parcel is collected.
  bool get isHeadingToPickup => stage.isBeforePickup;

  String? get nextStopAddress =>
      isHeadingToPickup ? pickupAddress : dropAddress;
  LatLng? get nextStopPoint => isHeadingToPickup ? pickupPoint : dropPoint;

  /// The single forward step from the current stage. Null once finished.
  DeliveryAction? get nextAction {
    switch (stage) {
      case DeliveryStage.assigned:
        return const DeliveryAction(
          'accepted',
          'Accept delivery',
          Icons.check_rounded,
        );
      case DeliveryStage.accepted:
        return const DeliveryAction(
          'picked_up',
          'Parcel picked up',
          Icons.inventory_2_rounded,
        );
      case DeliveryStage.pickedUp:
        return const DeliveryAction(
          'in_transit',
          'Start delivery trip',
          Icons.local_shipping_rounded,
        );
      case DeliveryStage.inTransit:
        return const DeliveryAction(
          'completed',
          'Mark as delivered',
          Icons.flag_rounded,
          confirm: true,
        );
      case DeliveryStage.completed:
      case DeliveryStage.cancelled:
        return null;
    }
  }

  /// 1-based position on the four-step track, 0 before acceptance.
  int get stepNumber {
    switch (stage) {
      case DeliveryStage.assigned:
        return 0;
      case DeliveryStage.accepted:
        return 1;
      case DeliveryStage.pickedUp:
        return 2;
      case DeliveryStage.inTransit:
        return 3;
      case DeliveryStage.completed:
        return 4;
      case DeliveryStage.cancelled:
        return 0;
    }
  }

  static const stepLabels = [
    'Accepted',
    'Picked up',
    'On the way',
    'Delivered',
  ];

  String? _text(List<String> keys) {
    for (final key in keys) {
      final value = data[key];
      if (value == null) continue;
      final text = value.toString().trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  double? _number(List<String> keys) {
    for (final key in keys) {
      final value = data[key];
      if (value is num) return value.toDouble();
      if (value is String) {
        final parsed = double.tryParse(value.trim());
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  LatLng? _point(List<String> latKeys, List<String> lngKeys) {
    final lat = _number(latKeys);
    final lng = _number(lngKeys);
    if (lat == null || lng == null) return null;
    if (lat == 0 && lng == 0) return null;
    return LatLng(lat, lng);
  }

  DateTime? _date(List<String> keys) {
    final value = _text(keys);
    if (value == null) return null;
    return DateTime.tryParse(value)?.toLocal();
  }

  static String _trim(num number) =>
      number.toStringAsFixed(number % 1 == 0 ? 0 : 1);
}

/// "Today, 14:05" / "Yesterday, 09:30" / "18 Nov, 05:11".
String formatDateTime(DateTime? value) {
  if (value == null) return '—';
  final local = value.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(local.year, local.month, local.day);
  final time =
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';

  final diff = today.difference(day).inDays;
  if (diff == 0) return 'Today, $time';
  if (diff == 1) return 'Yesterday, $time';
  if (diff == -1) return 'Tomorrow, $time';

  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final year = local.year == now.year ? '' : ' ${local.year}';
  return '${local.day} ${months[local.month - 1]}$year, $time';
}
