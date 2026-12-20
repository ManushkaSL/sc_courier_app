import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/rider_service.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../utils/validators.dart';
import '../widgets/app_ui.dart';
import 'dashboard_screen.dart';
import 'login_screen.dart';

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  static const String routeName = '/register';

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  final _supabaseService = SupabaseService();

  final _formKey = GlobalKey<FormState>();
  int _currentStep = 0;

  final TextEditingController _fullNameController = TextEditingController();
  final TextEditingController _phoneNumberController = TextEditingController();
  final TextEditingController _branchController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();

  final TextEditingController _nicNumberController = TextEditingController();
  final TextEditingController _homeAddressController = TextEditingController();
  final TextEditingController _emergencyContactController =
      TextEditingController();

  final TextEditingController _vehicleNumberController =
      TextEditingController();
  final TextEditingController _drivingLicenseController =
      TextEditingController();

  String? _vehicleType;

  @override
  void dispose() {
    _fullNameController.dispose();
    _phoneNumberController.dispose();
    _branchController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _nicNumberController.dispose();
    _homeAddressController.dispose();
    _emergencyContactController.dispose();
    _vehicleNumberController.dispose();
    _drivingLicenseController.dispose();
    super.dispose();
  }

  bool _validateCurrentStep() {
    final formState = _formKey.currentState;
    if (formState == null) return false;
    if (!formState.validate()) return false;

    if (_currentStep == 2 && _vehicleType == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select vehicle type.')),
      );
      return false;
    }

    return true;
  }

  void _nextStep() {
    if (!_validateCurrentStep()) return;
    if (_currentStep < 2) {
      setState(() => _currentStep += 1);
    }
  }

  void _backStep() {
    if (_currentStep > 0) {
      setState(() => _currentStep -= 1);
    }
  }

  void _handleRegister() async {
    if (!_validateCurrentStep()) return;
    if (_isLoading) return;
    setState(() => _isLoading = true);

    User? createdUser;
    var needsEmailConfirmation = false;

    try {
      final cred = await _supabaseService
          .signUp(
            email: _emailController.text.trim(),
            password: _passwordController.text,
          )
          .timeout(const Duration(seconds: 30));

      needsEmailConfirmation = _supabaseService.signUpNeedsEmailConfirmation(
        cred,
      );
      final userId = cred.user?.id;
      if (userId == null) {
        throw Exception('Could not create Supabase user.');
      }
      createdUser = cred.user;

      final nic = _nicNumberController.text.trim();
      final frontUrl = null;
      final backUrl = null;

      final riderPayload = <String, dynamic>{
        'id': userId,
        'user_id': userId,
        'firebase_uid': userId,
        'full_name': _fullNameController.text.trim(),
        'NIC': nic,
        'nic_number': nic,
        'Name': _fullNameController.text.trim(),
        'phone_number': _phoneNumberController.text.trim(),
        'Phone_Number': _phoneNumberController.text.trim(),
        'branch': _branchController.text.trim(),
        'Branch': _branchController.text.trim(),
        'email': _emailController.text.trim(),
        'Email': _emailController.text.trim(),
        'NIC_Front_Image': frontUrl,
        'nic_front_image': frontUrl,
        'NIC_Back_Image': backUrl,
        'nic_back_image': backUrl,
        'home_address': _homeAddressController.text.trim(),
        'Address': _homeAddressController.text.trim(),
        'emergency_contact': _emergencyContactController.text.trim(),
        'Emergency_Contact': _emergencyContactController.text.trim(),
        'vehicle_type': _vehicleType,
        'Vehicle_Type': _vehicleType,
        'vehicle_number': _vehicleNumberController.text.trim(),
        'Vehicle_No': _vehicleNumberController.text.trim(),
        'driving_license': _drivingLicenseController.text.trim(),
        'Driver_Licence_No': _drivingLicenseController.text.trim(),
        'created_at_iso': DateTime.now().toUtc().toIso8601String(),
      };

      await RiderService().saveRider(riderPayload);
    } catch (e) {
      final authUser = _supabaseService.currentUser;
      if (createdUser != null && authUser?.id == createdUser.id) {
        try {
          await _supabaseService.deleteCurrentUser();
        } catch (_) {}
      }

      if (mounted) {
        setState(() => _isLoading = false);

        final errorMessage = _registrationErrorMessage(e);

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(errorMessage),
            backgroundColor: Colors.redAccent,
            duration: const Duration(seconds: 5),
          ),
        );
      }
      return;
    }

    // Kept outside the try/catch: a framework assertion raised by the Navigator
    // must surface, not be reported as a registration failure.
    if (!mounted) return;

    if (needsEmailConfirmation) {
      // Sign-up succeeded but the project requires email confirmation, so there
      // is no session: send the rider to login with a clear next step instead
      // of a dashboard that cannot load their data.
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Account created. Confirm your email (${_emailController.text.trim()}) '
            'using the link we sent, then log in.',
          ),
          duration: const Duration(seconds: 8),
        ),
      );
      Navigator.pushNamedAndRemoveUntil(
        context,
        LoginScreen.routeName,
        (_) => false,
      );
      return;
    }

    Navigator.pushNamedAndRemoveUntil(
      context,
      DashboardScreen.routeName,
      (_) => false,
    );
  }

  String _registrationErrorMessage(Object error) {
    if (error is TimeoutException || error.toString().contains('timed out')) {
      return 'Registration is taking too long. Please try again or check Supabase policies.';
    }

    if (error is AuthException) {
      final message = error.message.toLowerCase();
      if (message.contains('already')) {
        return 'This email is already registered. Try logging in or use a different email.';
      }
      if (message.contains('invalid email')) {
        return 'Invalid email format. Please check your email address.';
      }
      if (message.contains('password')) {
        return 'Password must be at least 6 characters.';
      }
      if (message.contains('rate') || message.contains('too many')) {
        return 'Too many registration attempts. Please wait a few minutes and try again.';
      }
      return error.message;
    }

    if (error is PostgrestException) {
      if (error.code == '42501' || error.message.contains('permission')) {
        return 'Supabase permission denied. Check table RLS policies and try again.';
      }
      return 'Supabase database error: ${error.message}';
    }

    final rawMessage = error.toString();
    if (rawMessage.contains('permission-denied') ||
        rawMessage.contains('unauthorized') ||
        rawMessage.contains('403')) {
      return 'Supabase permission denied. Check table/storage RLS policies and try again.';
    }

    return 'Registration failed: $rawMessage';
  }

  static const _steps = [
    (title: 'Your account', icon: Icons.person_outline_rounded),
    (title: 'About you', icon: Icons.badge_outlined),
    (title: 'Your vehicle', icon: Icons.two_wheeler_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final isLast = _currentStep == _steps.length - 1;

    return PopScope(
      canPop: _currentStep == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _backStep();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            tooltip: 'Back',
            onPressed: _currentStep == 0
                ? () => Navigator.maybePop(context)
                : _backStep,
          ),
          title: const Text('Create account'),
        ),
        body: BusyOverlay(
          isLoading: _isLoading,
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      StageProgress(
                        step: _currentStep + 1,
                        total: _steps.length,
                      ),
                      const SizedBox(height: 18),
                      Text(
                        'Step ${_currentStep + 1} of ${_steps.length}',
                        style: const TextStyle(
                          color: AppColors.brandLight,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _steps[_currentStep].title,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    child: ListView(
                      key: ValueKey(_currentStep),
                      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                      children: [_currentStepContent()],
                    ),
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                    child: FilledButton(
                      onPressed: _isLoading
                          ? null
                          : (isLast ? _handleRegister : _nextStep),
                      child: Text(isLast ? 'Create account' : 'Continue'),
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

  Widget _passwordToggle(bool obscured, VoidCallback onToggle) {
    return IconButton(
      onPressed: onToggle,
      tooltip: obscured ? 'Show password' : 'Hide password',
      icon: Icon(
        obscured ? Icons.visibility_outlined : Icons.visibility_off_outlined,
      ),
    );
  }

  Widget _currentStepContent() {
    switch (_currentStep) {
      case 0:
        return Column(
          children: [
            AppTextField(
              controller: _fullNameController,
              label: 'Full name',
              icon: Icons.person_outline_rounded,
              textCapitalization: TextCapitalization.words,
              autofillHints: const [AutofillHints.name],
              validator: Validators.validateName,
            ),
            AppTextField(
              controller: _phoneNumberController,
              label: 'Phone number',
              icon: Icons.phone_outlined,
              keyboardType: TextInputType.phone,
              autofillHints: const [AutofillHints.telephoneNumber],
              validator: Validators.validatePhoneNumber,
            ),
            AppTextField(
              controller: _branchController,
              label: 'Branch',
              icon: Icons.store_mall_directory_outlined,
              textCapitalization: TextCapitalization.words,
              validator: (v) => Validators.validateRequired(v, 'Branch'),
            ),
            AppTextField(
              controller: _emailController,
              label: 'Email',
              icon: Icons.alternate_email_rounded,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              validator: Validators.validateEmail,
            ),
            AppTextField(
              controller: _passwordController,
              label: 'Password',
              icon: Icons.lock_outline_rounded,
              obscureText: _obscurePassword,
              autofillHints: const [AutofillHints.newPassword],
              validator: Validators.validatePassword,
              suffix: _passwordToggle(
                _obscurePassword,
                () => setState(() => _obscurePassword = !_obscurePassword),
              ),
            ),
            AppTextField(
              controller: _confirmPasswordController,
              label: 'Confirm password',
              icon: Icons.lock_outline_rounded,
              obscureText: _obscureConfirmPassword,
              textInputAction: TextInputAction.done,
              validator: (v) =>
                  Validators.validatePasswordMatch(v, _passwordController.text),
              suffix: _passwordToggle(
                _obscureConfirmPassword,
                () => setState(
                  () => _obscureConfirmPassword = !_obscureConfirmPassword,
                ),
              ),
            ),
          ],
        );
      case 1:
        return Column(
          children: [
            AppTextField(
              controller: _nicNumberController,
              label: 'NIC number',
              icon: Icons.badge_outlined,
              validator: Validators.validateNIC,
            ),
            AppTextField(
              controller: _homeAddressController,
              label: 'Home address',
              icon: Icons.home_outlined,
              minLines: 2,
              maxLines: 3,
              keyboardType: TextInputType.streetAddress,
              textCapitalization: TextCapitalization.words,
              validator: (v) => Validators.validateRequired(v, 'Home address'),
            ),
            AppTextField(
              controller: _emergencyContactController,
              label: 'Emergency contact number',
              icon: Icons.contact_emergency_outlined,
              keyboardType: TextInputType.phone,
              textInputAction: TextInputAction.done,
              validator: Validators.validatePhoneNumber,
            ),
          ],
        );
      default:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            VehicleTypePicker(
              value: _vehicleType,
              onChanged: (v) => setState(() => _vehicleType = v),
            ),
            const SizedBox(height: 20),
            AppTextField(
              controller: _vehicleNumberController,
              label: 'Vehicle number',
              icon: Icons.pin_outlined,
              textCapitalization: TextCapitalization.characters,
              validator: Validators.validateVehicleNumber,
            ),
            AppTextField(
              controller: _drivingLicenseController,
              label: 'Driving licence number',
              icon: Icons.credit_card_outlined,
              textInputAction: TextInputAction.done,
              textCapitalization: TextCapitalization.characters,
              validator: (v) =>
                  Validators.validateRequired(v, 'Driving licence number'),
            ),
          ],
        );
    }
  }
}

/// Three big tappable cards instead of a dropdown.
class VehicleTypePicker extends StatelessWidget {
  final String? value;
  final ValueChanged<String> onChanged;

  const VehicleTypePicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  static const options = [
    (value: 'Bike', icon: Icons.two_wheeler_rounded),
    (value: 'Three Wheeler', icon: Icons.electric_rickshaw_rounded),
    (value: 'Van', icon: Icons.airport_shuttle_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(child: _option(options[i].value, options[i].icon)),
        ],
      ],
    );
  }

  Widget _option(String option, IconData icon) {
    final selected = value == option;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: selected
            ? AppColors.brand.withValues(alpha: 0.14)
            : AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: selected ? AppColors.brand : Colors.transparent,
          width: 1.6,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: () => onChanged(option),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 6),
            child: Column(
              children: [
                Icon(
                  icon,
                  size: 30,
                  color: selected ? AppColors.brand : AppColors.textMuted,
                ),
                const SizedBox(height: 8),
                Text(
                  option,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: selected ? AppColors.text : AppColors.textMuted,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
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
