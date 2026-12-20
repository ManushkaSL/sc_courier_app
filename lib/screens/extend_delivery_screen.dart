import 'package:flutter/material.dart';

import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../utils/validators.dart';
import '../widgets/app_ui.dart';

class ExtendDeliveryScreen extends StatefulWidget {
  const ExtendDeliveryScreen({super.key});

  static const String routeName = '/extend_delivery';

  @override
  State<ExtendDeliveryScreen> createState() => _ExtendDeliveryScreenState();
}

class _ExtendDeliveryScreenState extends State<ExtendDeliveryScreen> {
  static const double _pricePerKm = 50.0;

  final _formKey = GlobalKey<FormState>();
  final _pickupController = TextEditingController();
  final _dropController = TextEditingController();
  final _recipientNameController = TextEditingController();
  final _recipientPhoneController = TextEditingController();
  final _packageController = TextEditingController();
  final _distanceController = TextEditingController();
  final _supabaseService = SupabaseService();

  bool _isSubmitting = false;

  double? get _distanceKm {
    final value = double.tryParse(_distanceController.text.trim());
    return value != null && value > 0 ? value : null;
  }

  double get _totalPrice => (_distanceKm ?? 0) * _pricePerKm;

  @override
  void initState() {
    super.initState();
    _distanceController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _pickupController.dispose();
    _dropController.dispose();
    _recipientNameController.dispose();
    _recipientPhoneController.dispose();
    _packageController.dispose();
    _distanceController.dispose();
    super.dispose();
  }

  String _formatPrice(double value) => 'LKR ${value.toStringAsFixed(2)}';

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final confirmed = await confirmAction(
      context,
      title: 'Add this delivery?',
      message:
          '${_pickupController.text.trim()}  →  ${_dropController.text.trim()}\n'
          '${_distanceKm!.toStringAsFixed(1)} km · ${_formatPrice(_totalPrice)}',
      confirmLabel: 'Add delivery',
    );
    if (!confirmed || !mounted) return;

    setState(() => _isSubmitting = true);
    try {
      final package = _packageController.text.trim();
      final phone = _recipientPhoneController.text.trim();
      await _supabaseService.createDelivery(
        pickupAddress: _pickupController.text.trim(),
        deliveryAddress: _dropController.text.trim(),
        distance: _distanceKm!,
        price: _totalPrice,
        packageDescription: package.isEmpty ? null : package,
        recipientName: _recipientNameController.text.trim(),
        recipientPhone: phone.isEmpty ? null : phone,
      );
      if (!mounted) return;
      showAppSnack(context, 'Delivery added');
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      showAppSnack(context, 'Could not add delivery: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('New delivery')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            const SectionLabel('Route'),
            AppTextField(
              controller: _pickupController,
              label: 'Pickup address',
              icon: Icons.radio_button_checked_rounded,
              textCapitalization: TextCapitalization.words,
              validator: (v) =>
                  Validators.validateRequired(v, 'Pickup address'),
            ),
            AppTextField(
              controller: _dropController,
              label: 'Drop-off address',
              icon: Icons.location_on_outlined,
              textCapitalization: TextCapitalization.words,
              validator: (v) =>
                  Validators.validateRequired(v, 'Drop-off address'),
            ),
            AppTextField(
              controller: _distanceController,
              label: 'Distance (km)',
              icon: Icons.straighten_rounded,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              validator: (v) {
                final value = double.tryParse((v ?? '').trim());
                if (value == null || value <= 0) {
                  return 'Enter the distance in km';
                }
                return null;
              },
            ),
            const SizedBox(height: 10),
            const SectionLabel('Recipient'),
            AppTextField(
              controller: _recipientNameController,
              label: 'Recipient name',
              icon: Icons.person_outline_rounded,
              textCapitalization: TextCapitalization.words,
              validator: Validators.validateName,
            ),
            AppTextField(
              controller: _recipientPhoneController,
              label: 'Recipient phone (optional)',
              icon: Icons.phone_outlined,
              keyboardType: TextInputType.phone,
              validator: (v) => (v ?? '').trim().isEmpty
                  ? null
                  : Validators.validatePhoneNumber(v),
            ),
            AppTextField(
              controller: _packageController,
              label: 'Parcel description (optional)',
              icon: Icons.inventory_2_outlined,
              textInputAction: TextInputAction.done,
              textCapitalization: TextCapitalization.sentences,
            ),
            const SizedBox(height: 10),
            _PriceCard(
              distanceKm: _distanceKm,
              pricePerKm: _pricePerKm,
              total: _formatPrice(_totalPrice),
            ),
          ],
        ),
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppColors.background,
          border: Border(top: BorderSide(color: AppColors.border)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            child: FilledButton.icon(
              onPressed: _isSubmitting ? null : _submit,
              icon: _isSubmitting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.add_rounded),
              label: Text(_isSubmitting ? 'Adding…' : 'Add delivery'),
            ),
          ),
        ),
      ),
    );
  }
}

class _PriceCard extends StatelessWidget {
  final double? distanceKm;
  final double pricePerKm;
  final String total;

  const _PriceCard({
    required this.distanceKm,
    required this.pricePerKm,
    required this.total,
  });

  @override
  Widget build(BuildContext context) {
    return AppCard(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          AppColors.brand.withValues(alpha: 0.22),
          AppColors.brandDeep.withValues(alpha: 0.08),
        ],
      ),
      borderColor: AppColors.brand.withValues(alpha: 0.35),
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Delivery fee',
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: Text(
                    total,
                    key: ValueKey(total),
                    style: const TextStyle(
                      color: AppColors.text,
                      fontSize: 28,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _Pill('LKR ${pricePerKm.toStringAsFixed(0)} / km'),
              const SizedBox(height: 8),
              _Pill(
                distanceKm == null
                    ? '— km'
                    : '${distanceKm!.toStringAsFixed(1)} km',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String text;

  const _Pill(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.background.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: AppColors.brandLight,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
