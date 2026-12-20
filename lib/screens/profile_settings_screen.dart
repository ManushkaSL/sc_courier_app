import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../services/rider_service.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../utils/validators.dart';
import '../widgets/app_ui.dart';
import 'register_screen.dart' show VehicleTypePicker;

class ProfileSettingsScreen extends StatefulWidget {
  const ProfileSettingsScreen({super.key});

  static const String routeName = '/profile_settings';

  @override
  State<ProfileSettingsScreen> createState() => _ProfileSettingsScreenState();
}

class _ProfileSettingsScreenState extends State<ProfileSettingsScreen> {
  final _riderService = RiderService();
  final _supabaseService = SupabaseService();
  final _profileFormKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _branchController = TextEditingController();
  final _nicController = TextEditingController();
  final _addressController = TextEditingController();
  final _emergencyController = TextEditingController();
  final _vehicleNumberController = TextEditingController();
  final _licenseController = TextEditingController();
  final _picker = ImagePicker();

  String? _vehicleType;
  String? _profilePhotoUrl;
  String? _loadedProfileUserId;
  String? _loadedProfileEmail;
  String? _loadedProfileNic;
  Uint8List? _selectedPhotoBytes;
  String? _selectedPhotoName;
  bool _profilePhotoUploadSkipped = false;
  bool _isProfileLoading = true;
  bool _isProfileSaving = false;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _branchController.dispose();
    _nicController.dispose();
    _addressController.dispose();
    _emergencyController.dispose();
    _vehicleNumberController.dispose();
    _licenseController.dispose();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    try {
      final user = await _supabaseService.currentUserOrRestored();
      final profile = user == null
          ? await _supabaseService.getCurrentRiderProfile()
          : await _riderService.getRiderByUid(user.id);
      if (!mounted) return;
      setState(() {
        _nameController.text = _profileValue(profile, ['Name', 'full_name']);
        _phoneController.text = _profileValue(profile, [
          'Phone_Number',
          'phone_number',
        ]);
        _branchController.text = _profileValue(profile, ['Branch', 'branch']);
        _nicController.text = _profileValue(profile, ['NIC', 'nic_number']);
        _loadedProfileUserId = _profileValue(profile, [
          'user_id',
          'id',
          'firebase_uid',
        ]);
        _loadedProfileEmail = _profileValue(profile, ['email', 'Email']);
        _loadedProfileNic = _nicController.text;
        _addressController.text = _profileValue(profile, [
          'Address',
          'home_address',
        ]);
        _emergencyController.text = _profileValue(profile, [
          'Emergency_Contact',
          'emergency_contact',
        ]);
        _vehicleType = _profileValue(profile, ['Vehicle_Type', 'vehicle_type']);
        if (_vehicleType != 'Bike' &&
            _vehicleType != 'Three Wheeler' &&
            _vehicleType != 'Van') {
          _vehicleType = null;
        }
        _vehicleNumberController.text = _profileValue(profile, [
          'Vehicle_Number',
          'Vehicle_No',
          'vehicle_number',
        ]);
        _licenseController.text = _profileValue(profile, [
          'Driver_Licence_No',
          'driving_license',
        ]);
        _profilePhotoUrl = _profileValue(profile, [
          'Profile_Photo_Url',
          'profile_photo_url',
        ]);
        _isProfileLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProfileLoading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not load profile: $e')));
    }
  }

  String _profileValue(Map<String, dynamic>? profile, List<String> keys) {
    if (profile == null) return '';
    for (final key in keys) {
      final value = profile[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    return '';
  }

  Future<void> _pickProfilePhoto() async {
    final photo = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 78,
      maxWidth: 1200,
    );
    if (photo == null) return;
    final bytes = await photo.readAsBytes();
    if (!mounted) return;
    setState(() {
      _selectedPhotoBytes = bytes;
      _selectedPhotoName = photo.name;
    });
  }

  Future<String?> _uploadSelectedPhoto(String riderId) async {
    final bytes = _selectedPhotoBytes;
    if (bytes == null) return _profilePhotoUrl;

    final safeName = (_selectedPhotoName ?? 'profile.jpg').replaceAll(
      RegExp(r'[^A-Za-z0-9._-]'),
      '_',
    );
    try {
      return await _supabaseService.uploadRiderProfilePhoto(
        riderId: riderId,
        fileBytes: bytes,
        fileName: safeName,
      );
    } catch (error) {
      if (!_isMissingStorageBucket(error)) rethrow;
      _profilePhotoUploadSkipped = true;
      return _profilePhotoUrl;
    }
  }

  bool _isMissingStorageBucket(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('bucket not found') ||
        message.contains('storageexception') && message.contains('404');
  }

  Future<void> _saveProfile() async {
    final formState = _profileFormKey.currentState;
    if (_isProfileSaving) return;
    if (formState == null || !formState.validate()) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please complete the highlighted fields.'),
        ),
      );
      return;
    }

    final user = _supabaseService.currentUser;
    if (user == null) return;

    setState(() => _isProfileSaving = true);
    _profilePhotoUploadSkipped = false;

    try {
      final photoUrl = await _uploadSelectedPhoto(user.id);
      final now = DateTime.now().toUtc().toIso8601String();
      final updatedProfile = <String, dynamic>{
        'id': user.id,
        'user_id': user.id,
        'firebase_uid': user.id,
        if (user.email != null && user.email!.trim().isNotEmpty)
          'email': user.email!.trim(),
        if (_loadedProfileUserId != null &&
            _loadedProfileUserId!.trim().isNotEmpty)
          'original_user_id': _loadedProfileUserId!.trim(),
        if (_loadedProfileEmail != null &&
            _loadedProfileEmail!.trim().isNotEmpty)
          'original_email': _loadedProfileEmail!.trim(),
        if (_loadedProfileNic != null && _loadedProfileNic!.trim().isNotEmpty)
          'original_NIC': _loadedProfileNic!.trim(),
        'full_name': _nameController.text.trim(),
        'Name': _nameController.text.trim(),
        'phone_number': _phoneController.text.trim(),
        'Phone_Number': _phoneController.text.trim(),
        'branch': _branchController.text.trim(),
        'Branch': _branchController.text.trim(),
        'nic_number': _nicController.text.trim(),
        'NIC': _nicController.text.trim(),
        'home_address': _addressController.text.trim(),
        'Address': _addressController.text.trim(),
        'emergency_contact': _emergencyController.text.trim(),
        'Emergency_Contact': _emergencyController.text.trim(),
        'vehicle_type': _vehicleType,
        'Vehicle_Type': _vehicleType,
        'Vehicle_Number': _vehicleNumberController.text.trim(),
        'vehicle_number': _vehicleNumberController.text.trim(),
        'Vehicle_No': _vehicleNumberController.text.trim(),
        'driving_license': _licenseController.text.trim(),
        'Driver_Licence_No': _licenseController.text.trim(),
        if (photoUrl != null && photoUrl.trim().isNotEmpty) ...{
          'profile_photo_url': photoUrl.trim(),
          'Profile_Photo_Url': photoUrl.trim(),
        },
        'profile_completed_at': now,
        'updated_at': now,
      };

      await _riderService.updateRiderProfile(
        riderId: user.id,
        data: updatedProfile,
      );

      // The save drops any column the rider table lacks, so a new photo is
      // only reported as saved once it reads back from the database.
      String? photoProblem;
      if (_profilePhotoUploadSkipped) {
        photoProblem =
            'Profile saved, but the photo was not uploaded: the '
            '"rider-assets" storage bucket is missing in Supabase.';
      } else if (_selectedPhotoBytes != null && photoUrl != null) {
        final saved = await _supabaseService.getUserProfile(user.id);
        final storedUrl = _profileValue(saved, const [
          'Profile_Photo_Url',
          'profile_photo_url',
        ]);
        if (storedUrl != photoUrl.trim()) {
          photoProblem =
              'Profile saved, but the photo was not stored: the rider table '
              'has no Profile_Photo_Url column.';
        }
      }

      if (!mounted) return;
      Navigator.pop(context, {
        'profileSaved': true,
        'photoProblem': ?photoProblem,
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProfileSaving = false);
      showAppSnack(context, 'Could not save profile: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: 'Back',
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text('Edit profile'),
      ),
      body: _isProfileLoading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: _profileFormKey,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                children: [
                  Center(
                    child: GestureDetector(
                      onTap: _pickProfilePhoto,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          AppAvatar(
                            name: _nameController.text,
                            imageUrl: _profilePhotoUrl,
                            imageBytes: _selectedPhotoBytes,
                            size: 104,
                          ),
                          Positioned(
                            right: -2,
                            bottom: -2,
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: AppColors.brand,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: AppColors.background,
                                  width: 3,
                                ),
                              ),
                              child: const Icon(
                                Icons.photo_camera_rounded,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Center(
                    child: TextButton(
                      onPressed: _pickProfilePhoto,
                      child: const Text('Change photo'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('Personal'),
                  AppTextField(
                    controller: _nameController,
                    label: 'Full name',
                    icon: Icons.person_outline_rounded,
                    textCapitalization: TextCapitalization.words,
                    validator: Validators.validateName,
                  ),
                  AppTextField(
                    controller: _phoneController,
                    label: 'Phone number',
                    icon: Icons.phone_outlined,
                    keyboardType: TextInputType.phone,
                    validator: Validators.validatePhoneNumber,
                  ),
                  AppTextField(
                    controller: _emergencyController,
                    label: 'Emergency contact',
                    icon: Icons.contact_emergency_outlined,
                    keyboardType: TextInputType.phone,
                    validator: Validators.validatePhoneNumber,
                  ),
                  AppTextField(
                    controller: _addressController,
                    label: 'Home address',
                    icon: Icons.home_outlined,
                    minLines: 2,
                    maxLines: 3,
                    textCapitalization: TextCapitalization.words,
                    validator: (v) =>
                        Validators.validateRequired(v, 'Home address'),
                  ),
                  const SizedBox(height: 12),
                  const SectionLabel('Work'),
                  AppTextField(
                    controller: _nicController,
                    label: 'NIC number',
                    icon: Icons.badge_outlined,
                    validator: Validators.validateNIC,
                  ),
                  AppTextField(
                    controller: _branchController,
                    label: 'Branch',
                    icon: Icons.store_mall_directory_outlined,
                    textCapitalization: TextCapitalization.words,
                    validator: (v) => Validators.validateRequired(v, 'Branch'),
                  ),
                  const SizedBox(height: 12),
                  const SectionLabel('Vehicle'),
                  VehicleTypePicker(
                    value: _vehicleType,
                    onChanged: (v) => setState(() => _vehicleType = v),
                  ),
                  const SizedBox(height: 16),
                  AppTextField(
                    controller: _vehicleNumberController,
                    label: 'Vehicle number',
                    icon: Icons.pin_outlined,
                    textCapitalization: TextCapitalization.characters,
                    validator: Validators.validateVehicleNumber,
                  ),
                  AppTextField(
                    controller: _licenseController,
                    label: 'Driving licence number',
                    icon: Icons.credit_card_outlined,
                    textInputAction: TextInputAction.done,
                    textCapitalization: TextCapitalization.characters,
                    validator: (v) => Validators.validateRequired(
                      v,
                      'Driving licence number',
                    ),
                  ),
                ],
              ),
            ),
      bottomNavigationBar: _isProfileLoading
          ? null
          : Container(
              decoration: const BoxDecoration(
                color: AppColors.background,
                border: Border(top: BorderSide(color: AppColors.border)),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                  child: FilledButton(
                    onPressed: _isProfileSaving ? null : _saveProfile,
                    child: _isProfileSaving
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.6,
                              color: Colors.white,
                            ),
                          )
                        : const Text('Save changes'),
                  ),
                ),
              ),
            ),
    );
  }
}
