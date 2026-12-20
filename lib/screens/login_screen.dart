import 'package:flutter/material.dart';
import 'package:lottie/lottie.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../utils/validators.dart';
import '../widgets/app_ui.dart';
import 'dashboard_screen.dart';
import 'register_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  static const String routeName = '/login';

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  bool _isLoading = false;
  bool _obscurePassword = true;
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _supabaseService = SupabaseService();
  final _formKey = GlobalKey<FormState>();
  String? _errorMessage;
  bool _showResendConfirmation = false;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _handleLogin() async {
    if (_isLoading) return;

    setState(() {
      _errorMessage = null;
      _showResendConfirmation = false;
    });

    if (!_formKey.currentState!.validate()) {
      return;
    }

    setState(() => _isLoading = true);

    final email = _emailController.text.trim();

    try {
      await _supabaseService.signIn(
        email: email,
        password: _passwordController.text,
      );
    } catch (e) {
      final resolved = await _resolveLoginError(e, email);

      if (!mounted) return;
      setState(() {
        _errorMessage = resolved.message;
        _showResendConfirmation = resolved.offerResend;
        _isLoading = false;
      });
      return;
    }

    if (!mounted) return;
    Navigator.pushNamedAndRemoveUntil(
      context,
      DashboardScreen.routeName,
      (_) => false,
    );
  }

  /// Supabase returns a generic `invalid_credentials` error both for a wrong
  /// password and (on projects with email confirmation on) for an account that
  /// was created but never confirmed, so check the rider record before deciding
  /// which message to show.
  Future<_LoginError> _resolveLoginError(Object error, String email) async {
    if (error is AuthException) {
      final code = error.code ?? '';
      final message = error.message.toLowerCase();

      if (code == 'email_not_confirmed' ||
          message.contains('email not confirmed')) {
        return const _LoginError(
          'Your email address is not confirmed yet. Open the confirmation link '
          'we emailed you, then log in again.',
          offerResend: true,
        );
      }

      if (code == 'over_request_rate_limit' ||
          code == 'over_email_send_rate_limit' ||
          message.contains('rate limit')) {
        return const _LoginError(
          'Too many login attempts. Please wait a few minutes and try again.',
        );
      }

      if (code == 'invalid_credentials' ||
          message.contains('invalid login credentials') ||
          message.contains('invalid credentials')) {
        final hasRiderRecord = await _supabaseService.riderExistsForEmail(
          email,
        );
        if (hasRiderRecord) {
          return const _LoginError(
            'This account exists but is not confirmed yet, so login is blocked. '
            'Confirm your email address, then log in again.',
            offerResend: true,
          );
        }
        return const _LoginError(
          'Invalid email or password. Please try again.',
        );
      }

      return _LoginError(error.message);
    }

    final raw = error.toString().replaceAll('Exception: ', '');
    if (raw.contains('rate limit')) {
      return const _LoginError(
        'Too many login attempts. Please wait a few minutes and try again.',
      );
    }
    return _LoginError(raw);
  }

  Future<void> _handleForgotPassword() async {
    final email = _emailController.text.trim();
    if (email.isEmpty) {
      setState(() => _errorMessage = 'Enter your email address first.');
      return;
    }

    setState(() => _isLoading = true);
    try {
      await _supabaseService.sendPasswordReset(email);
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Password reset link sent to $email.')),
      );
    } catch (e) {
      if (!mounted) return;
      final message = e is AuthException
          ? e.message
          : e.toString().replaceAll('Exception: ', '');
      setState(() {
        _isLoading = false;
        _errorMessage = 'Could not send the reset email: $message';
      });
    }
  }

  Future<void> _handleResendConfirmation() async {
    final email = _emailController.text.trim();
    if (email.isEmpty) {
      setState(() => _errorMessage = 'Enter your email address first.');
      return;
    }

    setState(() => _isLoading = true);
    try {
      await _supabaseService.resendConfirmationEmail(email);
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = null;
        _showResendConfirmation = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Confirmation email sent to $email.')),
      );
    } catch (e) {
      if (!mounted) return;
      final message = e is AuthException
          ? e.message
          : e.toString().replaceAll('Exception: ', '');
      setState(() {
        _isLoading = false;
        _errorMessage = 'Could not resend the confirmation email: $message';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _errorMessage;

    return Scaffold(
      body: BusyOverlay(
        isLoading: _isLoading,
        child: Stack(
          children: [
            const _BrandGlow(),
            SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: Form(
                      key: _formKey,
                      child: AutofillGroup(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Image.asset(
                                  'assets/logo.png',
                                  width: 36,
                                  height: 36,
                                ),
                                const SizedBox(width: 10),
                                const Text(
                                  'SC Courier',
                                  style: TextStyle(
                                    color: AppColors.text,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                            Lottie.asset(
                              'assets/Courier.json',
                              height: 190,
                              fit: BoxFit.contain,
                            ),
                            Text(
                              'Welcome back',
                              style: Theme.of(context).textTheme.headlineMedium,
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Sign in to start delivering.',
                              style: TextStyle(
                                color: AppColors.textMuted,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(height: 28),
                            if (error != null) ...[
                              InlineBanner(
                                message: error,
                                action: _showResendConfirmation
                                    ? TextButton(
                                        onPressed: _isLoading
                                            ? null
                                            : _handleResendConfirmation,
                                        child: const Text('Resend email'),
                                      )
                                    : null,
                              ),
                              const SizedBox(height: 16),
                            ],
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
                              textInputAction: TextInputAction.done,
                              autofillHints: const [AutofillHints.password],
                              validator: Validators.validatePassword,
                              onSubmitted: (_) => _handleLogin(),
                              suffix: IconButton(
                                onPressed: () => setState(
                                  () => _obscurePassword = !_obscurePassword,
                                ),
                                tooltip: _obscurePassword
                                    ? 'Show password'
                                    : 'Hide password',
                                icon: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                              ),
                            ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: _isLoading
                                    ? null
                                    : _handleForgotPassword,
                                child: const Text('Forgot password?'),
                              ),
                            ),
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: _isLoading ? null : _handleLogin,
                              child: const Text('Sign in'),
                            ),
                            const SizedBox(height: 24),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Text(
                                  'New rider?',
                                  style: TextStyle(color: AppColors.textMuted),
                                ),
                                TextButton(
                                  onPressed: _isLoading
                                      ? null
                                      : () => Navigator.pushNamed(
                                          context,
                                          RegisterScreen.routeName,
                                        ),
                                  child: const Text('Create an account'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Soft orange glow behind the auth screens.
class _BrandGlow extends StatelessWidget {
  const _BrandGlow();

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: -160,
      right: -120,
      child: IgnorePointer(
        child: Container(
          width: 380,
          height: 380,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [
                AppColors.brand.withValues(alpha: 0.28),
                AppColors.brand.withValues(alpha: 0),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LoginError {
  final String message;
  final bool offerResend;

  const _LoginError(this.message, {this.offerResend = false});
}
