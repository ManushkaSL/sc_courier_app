import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens the dialer with [phone] filled in.
Future<void> callPhone(BuildContext context, String phone) =>
    _launch(context, Uri(scheme: 'tel', path: _digits(phone)), 'phone app');

/// Opens a new SMS to [phone].
Future<void> messagePhone(BuildContext context, String phone) =>
    _launch(context, Uri(scheme: 'sms', path: _digits(phone)), 'messages app');

/// Turn-by-turn directions in the rider's maps app: to coordinates when we
/// have them, otherwise to the address text.
Future<void> navigateTo(
  BuildContext context, {
  LatLng? point,
  String? address,
}) {
  final destination = point != null
      ? '${point.latitude},${point.longitude}'
      : address?.trim();
  if (destination == null || destination.isEmpty) {
    _snack(context, 'No destination to navigate to.');
    return Future.value();
  }

  final uri = Uri.https('www.google.com', '/maps/dir/', {
    'api': '1',
    'destination': destination,
    'travelmode': 'driving',
  });
  return _launch(context, uri, 'maps app');
}

Future<void> _launch(BuildContext context, Uri uri, String appName) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Could not open the $appName.')),
      );
    }
  } catch (_) {
    messenger?.showSnackBar(
      SnackBar(content: Text('Could not open the $appName.')),
    );
  }
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(message)));
}

String _digits(String phone) => phone.replaceAll(RegExp(r'[^0-9+]'), '');
