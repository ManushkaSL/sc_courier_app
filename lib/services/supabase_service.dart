import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/app_notification.dart';
import '../models/delivery_status.dart';
import '../models/rider_availability.dart';
import 'pending_registration_service.dart';

class SupabaseService {
  static final SupabaseService _instance = SupabaseService._internal();

  factory SupabaseService() {
    return _instance;
  }

  SupabaseService._internal();

  static const _supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://lzoxjmevvjycclfwjtks.supabase.co',
  );
  static const _supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: 'sb_publishable_mQt-t-8nWjJ7Bya_EVdkaA_QhZr80qu',
  );
  static const _supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static const riderTable = String.fromEnvironment(
    'SUPABASE_RIDER_TABLE',
    defaultValue: 'rider',
  );
  static const _riderAssetsBucket = 'rider-assets';
  static const _lastAuthEmailKey = 'last_auth_email';

  SupabaseClient get _client => Supabase.instance.client;
  String get _supabaseKey => _supabasePublishableKey.isNotEmpty
      ? _supabasePublishableKey
      : _supabaseAnonKey;

  User? get currentUser => _client.auth.currentUser;

  bool get isAuthenticated => currentUser != null;

  Future<User?> currentUserOrRestored() async {
    final user = currentUser ?? _client.auth.currentSession?.user;
    if (user != null) return user;

    try {
      final authState = await _client.auth.onAuthStateChange.first.timeout(
        const Duration(seconds: 2),
      );
      return authState.session?.user ?? currentUser;
    } catch (_) {
      return currentUser;
    }
  }

  Future<void> initialize() async {
    if (_supabaseUrl.isEmpty || _supabaseKey.isEmpty) {
      throw Exception(
        'Missing Supabase config. Start Flutter with '
        '--dart-define=SUPABASE_URL=... '
        '--dart-define=SUPABASE_PUBLISHABLE_KEY=...',
      );
    }

    await Supabase.initialize(url: _supabaseUrl, publishableKey: _supabaseKey);
  }

  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    final response = await _client.auth.signInWithPassword(
      email: email,
      password: password,
    );
    await _cacheAuthEmail(email);
    return response;
  }

  Future<AuthResponse> signUp({
    required String email,
    required String password,
  }) async {
    final response = await _client.auth.signUp(
      email: email,
      password: password,
    );
    await _cacheAuthEmail(email);
    return response;
  }

  Future<void> signOut() => _client.auth.signOut();

  /// True when the project requires email confirmation and the account created
  /// by [signUp] is not usable for password sign-in yet.
  bool signUpNeedsEmailConfirmation(AuthResponse response) =>
      response.session == null && response.user?.emailConfirmedAt == null;

  Future<void> resendConfirmationEmail(String email) async {
    await _client.auth.resend(
      type: OtpType.signup,
      email: email.trim().toLowerCase(),
    );
  }

  Future<void> sendPasswordReset(String email) async {
    await _client.auth.resetPasswordForEmail(email.trim().toLowerCase());
  }

  /// Whether a rider row already exists for [email]. Used to tell a wrong
  /// password apart from an account that was registered but never confirmed.
  Future<bool> riderExistsForEmail(String email) async {
    final trimmed = email.trim().toLowerCase();
    if (trimmed.isEmpty) return false;
    try {
      final profile = await _selectRiderByCandidates([
        MapEntry('email', trimmed),
      ]);
      return profile != null;
    } catch (_) {
      return false;
    }
  }

  /// Deletes this login through the `delete_my_account` database function
  /// (docs/rider-app-fixes.sql), which also unlinks the rider row so the NIC
  /// can be registered again. Signs out either way.
  Future<void> deleteCurrentUser() async {
    try {
      await _client.rpc('delete_my_account');
    } on PostgrestException catch (error) {
      if (!_isMissingFunction(error)) rethrow;
      debugPrint('delete_my_account is not installed; only signing out.');
    } finally {
      await signOut();
    }
  }

  // Storage
  Future<String> uploadNicImage(Uint8List fileBytes, String fileName) async {
    final userId = currentUser?.id;
    if (userId == null) throw Exception('Sign in before uploading NIC images.');

    final safeFileName = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final path = 'NIC_images/$userId/$safeFileName';

    await _client.storage
        .from(_riderAssetsBucket)
        .uploadBinary(
          path,
          fileBytes,
          fileOptions: FileOptions(
            contentType: _contentTypeForFile(safeFileName),
            upsert: true,
          ),
        )
        .timeout(const Duration(seconds: 30));

    return _client.storage.from(_riderAssetsBucket).getPublicUrl(path);
  }

  Future<String> uploadRiderProfilePhoto({
    required String riderId,
    required Uint8List fileBytes,
    required String fileName,
  }) async {
    final safeFileName = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final path =
        'rider_profiles/$riderId/${DateTime.now().millisecondsSinceEpoch}_$safeFileName';

    await _client.storage
        .from(_riderAssetsBucket)
        .uploadBinary(
          path,
          fileBytes,
          fileOptions: FileOptions(
            contentType: _contentTypeForFile(safeFileName),
            upsert: true,
          ),
        );

    return _client.storage.from(_riderAssetsBucket).getPublicUrl(path);
  }

  // User Profile
  Future<Map<String, dynamic>?> getUserProfile(String userId) async {
    final email = currentUser?.email ?? await _cachedAuthEmail();
    final cachedProfile = await _cachedUserProfile(userId);
    final remoteProfile = await _selectRiderByCandidates(
      _riderLookupCandidates(userId, email: email),
    );
    if (remoteProfile != null) {
      await _cacheUserProfile(userId, remoteProfile);
      return remoteProfile;
    }

    return cachedProfile;
  }

  Future<Map<String, dynamic>?> getCurrentRiderProfile() async {
    final user = await currentUserOrRestored();
    final email = user?.email ?? await _cachedAuthEmail();
    final cacheId = user?.id ?? email;
    if (cacheId == null || cacheId.trim().isEmpty) return null;

    final remoteProfile = await _selectRiderByCandidates(
      _riderLookupCandidates(cacheId, email: email),
    );
    if (remoteProfile != null) {
      await _cacheUserProfile(cacheId, remoteProfile);
      if (user != null && cacheId != user.id) {
        await _cacheUserProfile(user.id, remoteProfile);
      }
      return remoteProfile;
    }

    return _cachedUserProfile(cacheId);
  }

  Future<void> completeRiderRegistration(PendingRegistrationData data) async {
    final existingProfile = await getUserProfile(data.userId);
    if (existingProfile != null) return;
    await updateRiderProfile(
      riderId: data.userId,
      data: _riderPayloadForSchema({
        'user_id': data.userId,
        'email': data.email,
        'Name': data.fullName,
        'Phone_Number': data.phoneNumber,
        'Branch': data.branch,
        'NIC': data.nicNumber,
        'Address': data.homeAddress,
        'Emergency_Contact': data.emergencyContact,
        'Vehicle_Type': data.vehicleType,
        'Vehicle_Number': data.vehicleNumber,
        'Driver_Licence_No': data.drivingLicense,
      }),
    );
  }

  Future<Map<String, dynamic>> createUserProfile({
    required String userId,
    required String fullName,
    required String email,
    String? phoneNumber,
    String? branch,
    String? nicNumber,
    String? homeAddress,
    String? emergencyContact,
    String? vehicleType,
    String? vehicleNumber,
    String? drivingLicense,
    String? nicFrontImageUrl,
    String? nicBackImageUrl,
  }) async {
    final profile = _riderPayloadForSchema({
      'id': userId,
      'user_id': userId,
      'firebase_uid': userId,
      'full_name': fullName,
      'Name': fullName,
      'email': email,
      'Email': email,
      'phone_number': phoneNumber,
      'Phone_Number': phoneNumber,
      'branch': branch,
      'Branch': branch,
      'nic_number': nicNumber,
      'NIC': nicNumber,
      'home_address': homeAddress,
      'Address': homeAddress,
      'emergency_contact': emergencyContact,
      'Emergency_Contact': emergencyContact,
      'vehicle_type': vehicleType,
      'Vehicle_Type': vehicleType,
      'vehicle_number': vehicleNumber,
      'Vehicle_No': vehicleNumber,
      'driving_license': drivingLicense,
      'Driver_Licence_No': drivingLicense,
      'nic_front_image': nicFrontImageUrl,
      'NIC_Front_Image': nicFrontImageUrl,
      'nic_back_image': nicBackImageUrl,
      'NIC_Back_Image': nicBackImageUrl,
    });

    await _updateRiderByCandidates(
      _riderLookupCandidates(userId, email: email),
      profile,
    );
    await _cacheUserProfile(userId, profile);
    return profile;
  }

  Future<void> saveRider(Map<String, dynamic> riderData) async {
    final userId =
        (riderData['id'] as String?) ??
        (riderData['user_id'] as String?) ??
        (riderData['firebase_uid'] as String?) ??
        currentUser?.id;
    if (userId == null || userId.trim().isEmpty) {
      throw Exception('Cannot save rider without a Supabase auth user id.');
    }

    final profile = _riderPayloadForSchema({
      ...riderData,
      'user_id': userId,
      'email':
          (riderData['email'] as String?) ??
          (riderData['Email'] as String?) ??
          currentUser?.email,
    });

    await _updateRiderByCandidates(
      _riderLookupCandidates(
        userId,
        email:
            (riderData['email'] as String?) ??
            (riderData['Email'] as String?) ??
            currentUser?.email,
      ),
      profile,
    );
    await _cacheUserProfile(userId, profile);
  }

  Future<Map<String, dynamic>?> getRiderByUid(String uid) =>
      getUserProfile(uid);

  Future<void> updateUserProfile(
    String userId,
    Map<String, dynamic> updates,
  ) async {
    final profile = _legacyRiderPayloadForTable({
      ...updates,
      'email':
          (updates['email'] as String?) ??
          (updates['original_email'] as String?) ??
          currentUser?.email,
    });
    final updateCandidates = _mergeRiderLookupCandidates(
      [
        _candidateFromValue('user_id', updates['original_user_id']),
        ..._riderLookupCandidates(
          userId,
          email:
              (updates['original_email'] as String?) ??
              (updates['email'] as String?) ??
              currentUser?.email,
        ),
        _candidateFromValue('NIC', updates['original_NIC']),
      ].whereType<MapEntry<String, String>>().toList(),
    );

    final updatedProfile = await _updateExistingRiderByCandidates(
      updateCandidates,
      profile,
    );
    // No fallback to "some other rider row": the old one picked the most
    // complete row it could read and overwrote it, which with an open rider
    // table meant writing this login's details over another rider's record.
    final savedProfile = updatedProfile;
    if (savedProfile == null) {
      throw Exception(_riderRowNotFoundMessage('your profile was not saved'));
    }
    await _cacheUserProfile(userId, savedProfile);
  }

  Future<void> updateRiderProfile({
    required String riderId,
    required Map<String, dynamic> data,
  }) async {
    final email = currentUser?.email;
    await updateUserProfile(riderId, {
      ...data,
      'user_id': riderId,
      if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
    });
  }

  /// Writes the rider's own work state to `rider.availability`.
  ///
  /// Kept separate from [updateRiderProfile] so it touches only the two
  /// availability columns; the profile payload mappers rewrite the whole
  /// identity block, which is not wanted for a one-tap status change.
  /// Column on the rider table holding the rider's own work state.
  static const availabilityColumn = 'availability_status';

  /// Optional companion column. Dropped from the write if the table does not
  /// have it, so availability still saves without it.
  static const _availabilityTimestampColumn = 'availability_updated_at';

  /// Where availability is read from, most specific first. The extra names are
  /// spellings the table has carried at different points.
  static const _availabilityReadColumns = [
    availabilityColumn,
    'availability',
    'Availability_Status',
    'Availability',
    'rider_status',
  ];

  Future<Map<String, dynamic>> updateRiderAvailability({
    required String riderId,
    required RiderAvailability availability,
  }) async {
    final candidates = _riderLookupCandidates(
      riderId,
      email: currentUser?.email ?? await _cachedAuthEmail(),
    );

    for (final candidate in candidates) {
      var payload = <String, dynamic>{
        availabilityColumn: availability.key,
        _availabilityTimestampColumn: DateTime.now().toUtc().toIso8601String(),
      };

      while (true) {
        try {
          final rows = await _client
              .from(riderTable)
              .update(payload)
              .whereRiderCandidate(candidate, claimantId: currentUser?.id)
              .select();

          final profile = _bestRiderProfile(rows);
          if (profile != null) {
            await _cacheUserProfile(riderId, profile);
            return profile;
          }
          // No row matched this lookup column; try the next candidate.
          break;
        } catch (error) {
          final missingColumn = _missingColumnFrom(error);

          if (missingColumn == availabilityColumn) {
            throw Exception(
              'The rider table has no "$availabilityColumn" column. '
              'Run docs/rider-availability.sql in the Supabase SQL editor.',
            );
          }

          if (missingColumn != null) {
            // Only the optional timestamp is left to drop; retry without it.
            final reduced = _withoutMissingColumn(payload, error);
            if (reduced != null && reduced.isNotEmpty) {
              payload = reduced;
              continue;
            }
          }

          if (_isMissingFilterColumn(error, candidate.key)) break;
          rethrow;
        }
      }
    }

    throw Exception(_riderRowNotFoundMessage('availability was not saved'));
  }

  /// Explains a missing rider row in terms of the two causes seen in practice
  /// and the script that fixes both.
  String _riderRowNotFoundMessage(String consequence) {
    final email = currentUser?.email ?? 'this login';
    return 'No rider record is linked to $email, so $consequence. Either the '
        'rider row has a different email and no user_id, or row level '
        'security hides it. Run docs/fix-rider-access.sql in the Supabase SQL '
        'editor.';
  }

  /// Availability currently stored for [profile], defaulting to offline.
  RiderAvailability availabilityFromProfile(Map<String, dynamic>? profile) {
    if (profile == null) return RiderAvailability.offline;
    for (final key in _availabilityReadColumns) {
      if (profile.containsKey(key) && profile[key] != null) {
        return RiderAvailability.fromKey(profile[key]);
      }
    }
    return RiderAvailability.offline;
  }

  // Realtime
  //
  // Assignment happens in the admin tool, so the rider's list has to react to
  // writes it did not make. Any change on trip/delivery re-runs the normal
  // authorized fetch rather than trusting the broadcast payload, which keeps
  // the trip -> delivery join in one place.

  /// Watches for delivery and trip changes. [onChange] can fire in bursts, so
  /// callers should debounce. Returns a function that cancels the subscription.
  Future<void> Function() subscribeToDeliveryChanges(void Function() onChange) {
    final channel = _client.channel(
      'rider-deliveries-${DateTime.now().millisecondsSinceEpoch}',
    );

    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: deliveryTable,
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: tripTable,
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: personalDeliveryTable,
          callback: (_) => onChange(),
        )
        .subscribe();

    return () => _client.removeChannel(channel);
  }

  /// Watches this rider's inbox so the unread badge moves without a refresh.
  Future<void> Function() subscribeToNotifications(
    String riderId,
    void Function() onChange,
  ) {
    final channel = _client.channel(
      'rider-notifications-${DateTime.now().millisecondsSinceEpoch}',
    );

    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: notificationTable,
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'rider_id',
            value: riderId,
          ),
          callback: (_) => onChange(),
        )
        .subscribe();

    return () => _client.removeChannel(channel);
  }

  // Push notifications
  //
  // The Edge Function resolves trip.rider_nic -> rider -> device_tokens, so a
  // token row carries both the auth id and the NIC.
  static const deviceTokenTable = 'device_tokens';
  static const notificationTable = 'notifications';

  /// Registers this phone for pushes. Safe to call on every launch: the row is
  /// keyed on the token, so a reinstall or token rotation replaces it.
  Future<void> saveDeviceToken(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) return;

    final user = await currentUserOrRestored();
    final riderId = user?.id;
    if (riderId == null) return;

    try {
      await _client.from(deviceTokenTable).upsert({
        'rider_id': riderId,
        'rider_nic': await _currentRiderNic(),
        'token': trimmed,
        'platform': 'android',
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, onConflict: 'token');
    } catch (error) {
      if (_isMissingTable(error, deviceTokenTable)) return;
      rethrow;
    }
  }

  /// Called on sign-out so the phone stops receiving the previous rider's work.
  Future<void> removeDeviceToken(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) return;

    try {
      await _client.from(deviceTokenTable).delete().eq('token', trimmed);
    } catch (error) {
      if (_isMissingTable(error, deviceTokenTable)) return;
      rethrow;
    }
  }

  Future<List<AppNotification>> getNotifications({int limit = 50}) async {
    final user = await currentUserOrRestored();
    final riderId = user?.id;
    if (riderId == null) return [];

    try {
      final List<dynamic> rows = await _client
          .from(notificationTable)
          .select()
          .eq('rider_id', riderId)
          .order('created_at', ascending: false)
          .limit(limit);

      return [
        for (final row in rows)
          if (row is Map)
            AppNotification.fromRow(Map<String, dynamic>.from(row)),
      ];
    } catch (error) {
      if (_isMissingTable(error, notificationTable)) return [];
      rethrow;
    }
  }

  Future<int> unreadNotificationCount() async {
    final user = await currentUserOrRestored();
    final riderId = user?.id;
    if (riderId == null) return 0;

    try {
      final rows = await _client
          .from(notificationTable)
          .select('id')
          .eq('rider_id', riderId)
          .isFilter('read_at', null);
      return rows.length;
    } catch (error) {
      if (_isMissingTable(error, notificationTable)) return 0;
      rethrow;
    }
  }

  Future<void> markNotificationRead(String notificationId) async {
    try {
      await _client
          .from(notificationTable)
          .update({'read_at': DateTime.now().toUtc().toIso8601String()})
          .eq('id', notificationId)
          .isFilter('read_at', null);
    } catch (error) {
      if (_isMissingTable(error, notificationTable)) return;
      rethrow;
    }
  }

  Future<void> markAllNotificationsRead() async {
    final user = await currentUserOrRestored();
    final riderId = user?.id;
    if (riderId == null) return;

    try {
      await _client
          .from(notificationTable)
          .update({'read_at': DateTime.now().toUtc().toIso8601String()})
          .eq('rider_id', riderId)
          .isFilter('read_at', null);
    } catch (error) {
      if (_isMissingTable(error, notificationTable)) return;
      rethrow;
    }
  }

  // Deliveries
  //
  // Assignment chain: rider."NIC" -> trip.rider_nic, then trip.trip_id ->
  // delivery.trip_id. Rows come back normalized onto the canonical keys the
  // screens read (id / status / pickup_address / delivery_address) with the
  // raw columns left in place alongside them.
  static const deliveryTable = 'delivery';
  static const tripTable = 'trip';
  static const personalDeliveryTable = 'personal_delivery';

  /// `personal_delivery.pd_id` and `delivery.del_id` are separate sequences
  /// that both start at 1, so a bare number does not say which row it means.
  /// Personal deliveries therefore carry this prefix in their app-side `id`
  /// (and in what the rider sees), and every lookup or update by id is routed
  /// to exactly one table. A bare id is always a `delivery.del_id`, which is
  /// also what push notifications send.
  static const personalDeliveryIdPrefix = 'PD-';

  static String personalDeliveryAppId(Object pdId) =>
      '$personalDeliveryIdPrefix$pdId';

  /// Splits an app-side delivery id into its table and primary-key value.
  static ({bool isPersonal, String key}) parseDeliveryId(String deliveryId) {
    final trimmed = deliveryId.trim();
    if (trimmed.toUpperCase().startsWith(personalDeliveryIdPrefix)) {
      return (
        isPersonal: true,
        key: trimmed.substring(personalDeliveryIdPrefix.length).trim(),
      );
    }
    return (isPersonal: false, key: trimmed);
  }

  Future<String?> _currentRiderNic() async {
    final user = await currentUserOrRestored();
    final uid = user?.id;
    if (uid == null || uid.trim().isEmpty) return null;

    final profile = await getUserProfile(uid);
    if (profile == null) return null;
    return _rowText(profile, const ['NIC', 'nic', 'nic_number']);
  }

  Future<List<Map<String, dynamic>>> getAssignedTrips() async {
    final nic = await _currentRiderNic();
    if (nic == null) return [];

    try {
      final List<dynamic> response = await _client
          .from(tripTable)
          .select()
          .eq('rider_nic', nic);
      return [
        for (final row in response)
          if (row is Map) Map<String, dynamic>.from(row),
      ];
    } catch (error) {
      if (_isMissingTable(error, tripTable)) return [];
      rethrow;
    }
  }

  /// Every delivery assigned to the signed-in rider.
  ///
  /// Queries both the modern `personal_delivery` table (assigned by staff/admin)
  /// and the legacy `delivery` table (via trips).
  Future<List<Map<String, dynamic>>> getAssignedDeliveries({
    String? status,
  }) async {
    final deliveries = <Map<String, dynamic>>[];
    final user = await currentUserOrRestored();
    final uid = user?.id;
    final nic = await _currentRiderNic();

    // 1. Fetch personal deliveries assigned to this rider
    if (uid != null || nic != null) {
      List<dynamic>? pdRows;
      try {
        var query = _client.from('personal_delivery').select();
        if (uid != null && nic != null) {
          query = query.or(
            'assigned_rider_user_id.eq.$uid,assigned_rider_nic.eq.$nic',
          );
        } else if (uid != null) {
          query = query.eq('assigned_rider_user_id', uid);
        } else if (nic != null) {
          query = query.eq('assigned_rider_nic', nic);
        }
        pdRows = await query;
      } catch (e) {
        // Fallback: if assigned_rider_user_id column is not in table, query by nic only
        if (nic != null) {
          try {
            pdRows = await _client
                .from('personal_delivery')
                .select()
                .eq('assigned_rider_nic', nic);
          } catch (e2) {
            debugPrint('Could not fetch personal_delivery by nic: $e2');
          }
        } else {
          debugPrint('Could not fetch personal_delivery: $e');
        }
      }

      if (pdRows != null) {
        for (final row in pdRows) {
          if (row is! Map) continue;
          final normalized = _normalizePersonalDelivery(
            Map<String, dynamic>.from(row),
          );
          if (status != null && normalized['status'] != status) continue;
          deliveries.add(normalized);
        }
      }
    }

    // 2. Fetch legacy deliveries via trips
    final trips = await getAssignedTrips();
    if (trips.isNotEmpty) {
      final tripsById = <String, Map<String, dynamic>>{};
      final tripIds = <dynamic>[];
      for (final trip in trips) {
        final id = trip['trip_id'];
        if (id == null) continue;
        tripsById[id.toString()] = trip;
        tripIds.add(id);
      }

      if (tripIds.isNotEmpty) {
        try {
          var query = _client
              .from(deliveryTable)
              .select()
              .inFilter('trip_id', tripIds);
          if (status != null) query = query.eq('delivery_status', status);
          final List<dynamic> response = await query;

          for (final row in response) {
            if (row is! Map) continue;
            final delivery = _normalizeDelivery(Map<String, dynamic>.from(row));
            final trip = tripsById[delivery['trip_id']?.toString()];
            if (trip != null) delivery['trip'] = trip;
            deliveries.add(delivery);
          }
        } catch (error) {
          if (!_isMissingTable(error, deliveryTable)) {
            debugPrint('Could not fetch legacy deliveryTable: $error');
          }
        }
      }
    }

    await _attachRelatedDetails(deliveries);
    deliveries.sort(_compareDeliveriesNewestFirst);
    return deliveries;
  }

  // Related details
  //
  // A delivery row holds little beyond addresses and a status. Who it is for,
  // who sent it, how far it goes and what it costs live in related tables:
  //
  //   delivery (source_type 'atr', source_id) -> atr -> department -> company
  //   personal_delivery.cust_email            -> customer
  //
  // Those rows are fetched in batches (one query per table, not per delivery)
  // and copied onto the keys the screens read. A value already on the
  // delivery is never overwritten. A lookup that fails, for example once row
  // level security hides a table from riders, leaves those fields empty
  // instead of failing the whole delivery list.

  static const _atrTable = 'atr';
  static const _customerTable = 'customer';
  static const _departmentTable = 'department';
  static const _companyTable = 'company';

  /// Never `customer.*`: that table also stores customer passwords.
  static const _customerColumns =
      'customer_id,cust_name,cust_email,cust_phoneno,cust_address';

  Future<void> _attachRelatedDetails(
    List<Map<String, dynamic>> deliveries,
  ) async {
    if (deliveries.isEmpty) return;
    await Future.wait([
      _attachAtrDetails([
        for (final d in deliveries)
          if (d['is_personal_delivery'] != true) d,
      ]),
      _attachCustomerDetails([
        for (final d in deliveries)
          if (d['is_personal_delivery'] == true) d,
      ]),
    ]);
  }

  Future<void> _attachAtrDetails(List<Map<String, dynamic>> deliveries) async {
    final atrIds = [
      for (final d in deliveries)
        if (d['source_type']?.toString().trim().toLowerCase() == 'atr')
          ?_rowText(d, const ['source_id']),
    ];
    final atrById = _indexRows(
      await _selectWhereIn(_atrTable, 'atr_id', atrIds),
      'atr_id',
    );
    if (atrById.isEmpty) return;

    final departmentById = _indexRows(
      await _selectWhereIn(_departmentTable, 'dep_id', [
        for (final atr in atrById.values) ?_rowText(atr, const ['dep_id']),
      ], columns: 'dep_id,dep_name,comp_id'),
      'dep_id',
    );
    final companyById = _indexRows(
      await _selectWhereIn(_companyTable, 'comp_id', [
        for (final dep in departmentById.values)
          ?_rowText(dep, const ['comp_id']),
      ], columns: 'comp_id,comp_name,comp_phoneno'),
      'comp_id',
    );
    final customerById = _indexRows(
      await _selectWhereIn(_customerTable, 'customer_id', [
        for (final atr in atrById.values)
          ?_rowText(atr, const ['customer_id', 'cust_id']),
      ], columns: _customerColumns),
      'customer_id',
    );

    for (final delivery in deliveries) {
      final atr = atrById[_rowText(delivery, const ['source_id'])];
      if (atr == null) continue;
      final department = departmentById[_rowText(atr, const ['dep_id'])];
      final company = department == null
          ? null
          : companyById[_rowText(department, const ['comp_id'])];
      final customer =
          customerById[_rowText(atr, const ['customer_id', 'cust_id'])];

      _applyAtrDetails(delivery, atr, department, company, customer);
    }
  }

  void _applyAtrDetails(
    Map<String, dynamic> delivery,
    Map<String, dynamic> atr,
    Map<String, dynamic>? department,
    Map<String, dynamic>? company,
    Map<String, dynamic>? customer,
  ) {
    void fill(String key, String? value) {
      if (value == null || _rowText(delivery, [key]) != null) return;
      delivery[key] = value;
    }

    delivery['atr'] = atr;

    // The ATR number is the reference people quote, so it heads the card
    // instead of the bare del_id. The delivery's real id is unchanged.
    final atrNumber = _rowText(atr, const ['atr_number']);
    if (atrNumber != null) delivery['tracking_code'] = atrNumber;

    final passenger = _rowText(atr, const ['principal_passenger_name']);
    final designation = _rowText(atr, const [
      'principal_passenger_designation',
    ]);
    fill(
      'recipient_name',
      passenger == null || designation == null
          ? passenger
          : '$passenger ($designation)',
    );
    fill(
      'recipient_phone',
      _rowText(atr, const [
        'principal_passenger_phone',
        'passenger_phone',
        'contact_phone',
        'contact_number',
      ]),
    );

    fill(
      'sender_name',
      _rowText(customer ?? const {}, const ['cust_name']) ??
          _joinPresent([
            _rowText(department ?? const {}, const ['dep_name']),
            _rowText(company ?? const {}, const ['comp_name']),
          ]),
    );
    fill(
      'sender_phone',
      _rowText(customer ?? const {}, const ['cust_phoneno']) ??
          _rowText(company ?? const {}, const ['comp_phoneno']),
    );

    final vehicle = _rowText(atr, const ['vehicle_type']);
    fill(
      'package_description',
      _joinPresent([
        _rowText(atr, const ['purpose_of_travel']),
        vehicle,
      ]),
    );
    fill('vehicle_type', vehicle);

    // Actual figures replace estimates once the trip is done; 0 means the
    // actual has not been recorded yet.
    fill(
      'distance',
      _positiveNumberText(atr, const ['actual_distance', 'estimated_distance']),
    );
    fill(
      'price',
      _positiveNumberText(atr, const ['actual_cost', 'estimated_cost']),
    );

    final date = _rowText(atr, const ['required_date']);
    final time = _rowText(atr, const ['required_time']);
    if (date != null) {
      fill('scheduled_at', time == null ? date : '${date}T$time');
    }
  }

  /// Personal deliveries name their customer by email; the customer row has
  /// the sender's name and phone number.
  Future<void> _attachCustomerDetails(
    List<Map<String, dynamic>> deliveries,
  ) async {
    final emails = [
      for (final d in deliveries) ?_rowText(d, const ['cust_email']),
    ];
    final rows = await _selectWhereIn(
      _customerTable,
      'cust_email',
      emails,
      columns: _customerColumns,
    );
    if (rows.isEmpty) return;

    final customerByEmail = {
      for (final row in rows)
        if (_rowText(row, const ['cust_email']) case final email?)
          email.toLowerCase(): row,
    };

    for (final delivery in deliveries) {
      final email = _rowText(delivery, const ['cust_email'])?.toLowerCase();
      final customer = customerByEmail[email];
      if (customer == null) continue;

      for (final (key, column) in const [
        ('sender_name', 'cust_name'),
        ('sender_phone', 'cust_phoneno'),
      ]) {
        final value = _rowText(customer, [column]);
        if (value != null && _rowText(delivery, [key]) == null) {
          delivery[key] = value;
        }
      }
    }
  }

  /// Rows of [table] whose [column] is one of [values]. Returns nothing on
  /// any error; see the note above [_attachRelatedDetails].
  Future<List<Map<String, dynamic>>> _selectWhereIn(
    String table,
    String column,
    Iterable<String> values, {
    String columns = '*',
  }) async {
    final unique = values.where((v) => v.isNotEmpty).toSet().toList();
    if (unique.isEmpty) return const [];

    try {
      final List<dynamic> rows = await _client
          .from(table)
          .select(columns)
          .inFilter(column, unique);
      return [
        for (final row in rows)
          if (row is Map) Map<String, dynamic>.from(row),
      ];
    } catch (error) {
      debugPrint('Could not load $table details: $error');
      return const [];
    }
  }

  Map<String, Map<String, dynamic>> _indexRows(
    List<Map<String, dynamic>> rows,
    String key,
  ) {
    return {
      for (final row in rows) ?_rowText(row, [key]): row,
    };
  }

  String? _joinPresent(List<String?> parts) {
    final present = parts.whereType<String>().toList();
    return present.isEmpty ? null : present.join(' · ');
  }

  String? _positiveNumberText(Map<String, dynamic> row, List<String> keys) {
    for (final key in keys) {
      final text = _rowText(row, [key]);
      if (text == null) continue;
      final number = num.tryParse(text);
      if (number == null || number > 0) return text;
    }
    return null;
  }

  /// Maps `personal_delivery` columns onto the keys the screens read.
  Map<String, dynamic> _normalizePersonalDelivery(Map<String, dynamic> row) {
    final pd = Map<String, dynamic>.from(row);
    final pdId = row['pd_id']?.toString() ?? '';
    // Prefixed so it can never be mistaken for a delivery.del_id.
    pd['id'] = personalDeliveryAppId(pdId);
    pd['tracking_code'] = personalDeliveryAppId(pdId);
    pd['parcel_id'] = pdId;
    pd['is_personal_delivery'] = true;

    final rawStatus = (row['status'] ?? 'pending').toString().toLowerCase();
    String normalizedStatus = rawStatus;
    if (rawStatus == 'assigned') {
      normalizedStatus = 'assigned';
    } else if (rawStatus == 'accepted') {
      normalizedStatus = 'accepted';
    } else if (rawStatus == 'in transit' || rawStatus == 'in_transit') {
      normalizedStatus = 'in_transit';
    } else if (rawStatus == 'picked up' || rawStatus == 'picked_up') {
      normalizedStatus = 'picked_up';
    } else if (rawStatus == 'completed' || rawStatus == 'delivered') {
      normalizedStatus = 'completed';
    } else if (rawStatus == 'cancelled' || rawStatus == 'declined') {
      normalizedStatus = 'cancelled';
    }
    pd['status'] = normalizedStatus;

    // Only real values are copied. Placeholders such as "Recipient" read like
    // data and hid the fact that a column was empty; the screens already show
    // "Not set" for anything missing.
    void copy(String target, List<String> sources) {
      final value = _rowText(row, sources);
      if (value != null) pd[target] = value;
    }

    copy('pickup_address', const ['pickup_address', 'pick_location']);
    if (row['pickup_lat'] != null) pd['pickup_latitude'] = row['pickup_lat'];
    if (row['pickup_lng'] != null) pd['pickup_longitude'] = row['pickup_lng'];

    copy('delivery_address', const [
      'drop_address',
      'delivery_address',
      'drop_location',
    ]);
    if (row['drop_lat'] != null) pd['delivery_latitude'] = row['drop_lat'];
    if (row['drop_lng'] != null) pd['delivery_longitude'] = row['drop_lng'];

    copy('recipient_name', const ['receiver_name', 'recipient_name']);
    copy('recipient_phone', const ['receiver_phone', 'recipient_phone']);
    copy('sender_name', const ['sender_name', 'customer_name']);
    copy('sender_phone', const ['sender_phone', 'customer_phone']);

    final itemType = _rowText(row, const ['item_type']);
    final itemDesc = _rowText(row, const ['item_description']);
    if (itemType != null && itemDesc != null) {
      pd['package_description'] = '$itemType — $itemDesc';
    } else if (itemType != null || itemDesc != null) {
      pd['package_description'] = itemType ?? itemDesc;
    }

    // item_weight is the parcel's weight. It used to be written into 'price',
    // so the Price line showed something like "2 kg".
    final weight = _rowText(row, const ['item_weight', 'weight']);
    if (weight != null) pd['weight'] = weight;
    pd.remove('price');
    copy('price', const [
      'price',
      'delivery_fee',
      'delivery_charge',
      'total_amount',
      'total_cost',
      'estimated_cost',
      'amount',
    ]);
    copy('distance', const ['distance', 'distance_km', 'estimated_distance']);
    pd['created_at'] = row['created_at'];

    return pd;
  }

  /// Deliveries for the signed-in rider. Assignment only ever arrives through a
  /// trip, so this is the trip-joined lookup.
  Future<List<Map<String, dynamic>>> getDeliveries({String? status}) {
    return getAssignedDeliveries(status: status);
  }

  /// Maps `delivery` columns onto the keys the screens read.
  Map<String, dynamic> _normalizeDelivery(Map<String, dynamic> row) {
    final delivery = Map<String, dynamic>.from(row);

    final id = _rowText(row, const ['del_id', 'id']);
    if (id != null) {
      delivery['id'] = id;
      delivery.putIfAbsent('tracking_code', () => id);
      delivery.putIfAbsent('parcel_id', () => id);
    }

    delivery['status'] =
        _rowText(row, const ['delivery_status', 'status']) ?? 'pending';

    final pickup = _rowText(row, const [
      'pick_location',
      'pickup_address',
      'pickLocation',
    ]);
    if (pickup != null) delivery['pickup_address'] = pickup;

    final dropoff = _rowText(row, const [
      'drop_location',
      'delivery_address',
      'dropLocation',
    ]);
    if (dropoff != null) delivery['delivery_address'] = dropoff;

    return delivery;
  }

  String? _rowText(Map<String, dynamic> row, List<String> keys) {
    for (final key in keys) {
      final value = row[key];
      if (value == null) continue;
      final text = value.toString().trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  Future<Map<String, dynamic>> createDelivery({
    required String pickupAddress,
    required String deliveryAddress,
    required double distance,
    required double price,
    String? packageDescription,
    String? recipientName,
    String? recipientPhone,
    double? pickupLatitude,
    double? pickupLongitude,
    double? deliveryLatitude,
    double? deliveryLongitude,
  }) async {
    // A delivery reaches the rider through a trip, so a new one is attached to
    // the rider's most recent trip.
    final trips = await getAssignedTrips();
    if (trips.isEmpty) {
      throw Exception(
        'No trip is assigned to you yet, so a delivery cannot be created.',
      );
    }
    // Newest trip first, and a trip that is still running before one that is
    // already finished.
    bool isClosed(Map<String, dynamic> trip) {
      final status = '${trip['trip_status'] ?? ''}'.toLowerCase();
      return status == 'completed' || status == 'cancelled';
    }

    trips.sort((a, b) {
      final closed = (isClosed(a) ? 1 : 0).compareTo(isClosed(b) ? 1 : 0);
      if (closed != 0) return closed;
      final aId = int.tryParse('${a['trip_id']}') ?? 0;
      final bId = int.tryParse('${b['trip_id']}') ?? 0;
      return bId.compareTo(aId);
    });

    // The detail columns come from docs/rider-app-fixes.sql. Until that has
    // run, any the table lacks are dropped one by one and the rest still saves.
    var delivery = <String, dynamic>{
      'trip_id': trips.first['trip_id'],
      'pick_location': pickupAddress,
      'drop_location': deliveryAddress,
      'delivery_status': 'pending',
      'recipient_name': ?recipientName,
      'recipient_phone': ?recipientPhone,
      'package_description': ?packageDescription,
      'distance_km': distance,
      'price': price,
      'pickup_lat': ?pickupLatitude,
      'pickup_lng': ?pickupLongitude,
      'drop_lat': ?deliveryLatitude,
      'drop_lng': ?deliveryLongitude,
    };

    dynamic inserted;
    while (true) {
      try {
        inserted = await _client
            .from(deliveryTable)
            .insert(delivery)
            .select()
            .single();
        break;
      } catch (error) {
        if (_isMissingTable(error, deliveryTable)) {
          throw Exception(
            'Delivery setup is incomplete. Create the delivery table in Supabase first.',
          );
        }
        final next = _withoutMissingColumn(delivery, error);
        if (next == null) rethrow;
        delivery = next;
      }
    }

    return _normalizeDelivery(Map<String, dynamic>.from(inserted));
  }

  /// Writes [status] (one of the app's lowercase keys) to the one table that
  /// [deliveryId] belongs to; see [parseDeliveryId].
  ///
  /// Throws when the row was not updated, so the UI never reports a status
  /// change the database did not accept. Row level security turns a refused
  /// update into "0 rows" rather than an error, so the updated row is selected
  /// back to tell the two apart.
  Future<void> updateDeliveryStatus(String deliveryId, String status) async {
    final ref = parseDeliveryId(deliveryId);
    if (ref.key.isEmpty) {
      throw Exception('Delivery "$deliveryId" has no id.');
    }

    if (ref.isPersonal) {
      await _updatePersonalDeliveryStatus(ref.key, status);
    } else {
      await _updateLegacyDeliveryStatus(ref.key, status);
    }

    // When delivery is completed or cancelled, reset rider availability to Available
    if (status == 'completed' || status == 'cancelled') {
      try {
        final user = await currentUserOrRestored();
        if (user != null) {
          await updateRiderAvailability(
            riderId: user.id,
            availability: RiderAvailability.available,
          );
        }
      } catch (availErr) {
        debugPrint('Could not reset rider availability: $availErr');
      }
    }
  }

  Future<void> _updatePersonalDeliveryStatus(String pdId, String status) async {
    // Casing used by the web admin and customer dashboards.
    String pdStatus = status;
    if (status == 'accepted') {
      pdStatus = 'Accepted';
    } else if (status == 'picked_up') {
      pdStatus = 'Picked Up';
    } else if (status == 'in_transit') {
      pdStatus = 'In Transit';
    } else if (status == 'completed') {
      pdStatus = 'Completed';
    } else if (status == 'cancelled') {
      pdStatus = 'Cancelled';
    }

    final List<dynamic> updated;
    try {
      updated = await _client
          .from(personalDeliveryTable)
          .update({'status': pdStatus})
          .eq('pd_id', pdId)
          .select('pd_id');
    } catch (error) {
      if (_isMissingTable(error, personalDeliveryTable)) {
        throw Exception(
          'Delivery setup is incomplete: the personal_delivery table is missing in Supabase.',
        );
      }
      rethrow;
    }

    if (updated.isEmpty) {
      throw Exception(
        'Delivery ${personalDeliveryAppId(pdId)} was not updated. It may have '
        'been reassigned, or your account is not allowed to change it.',
      );
    }
  }

  Future<void> _updateLegacyDeliveryStatus(String delId, String status) async {
    final dynamic updated;
    try {
      updated = await _client
          .from(deliveryTable)
          .update({'delivery_status': status})
          .eq('del_id', delId)
          .select()
          .maybeSingle();
    } catch (error) {
      if (_isMissingTable(error, deliveryTable)) {
        throw Exception(
          'Delivery setup is incomplete: the delivery table is missing in Supabase.',
        );
      }
      rethrow;
    }

    if (updated is! Map) {
      throw Exception(
        'Delivery $delId was not updated. It may have been reassigned, or '
        'your account is not allowed to change it.',
      );
    }

    // The delivery itself is saved; keeping the linked ATR request and trip
    // in step is best effort and must not undo that.
    final row = Map<String, dynamic>.from(updated);
    final sourceType = row['source_type']?.toString().toLowerCase();
    final sourceId = row['source_id'];
    final tripId = row['trip_id'];

    // If this delivery was created for an ATR request, keep ATR status in sync.
    if (sourceType == 'atr' && sourceId != null) {
      String atrStatus = 'Assigned';
      if (status == 'accepted') {
        atrStatus = 'Accepted';
      } else if (status == 'picked_up' || status == 'in_transit') {
        atrStatus = 'In Transit';
      } else if (status == 'completed') {
        atrStatus = 'Completed';
      } else if (status == 'cancelled') {
        atrStatus = 'Cancelled';
      }

      try {
        await _client
            .from('atr')
            .update({'status': atrStatus})
            .eq('atr_id', sourceId);
      } catch (atrErr) {
        debugPrint('Could not update atr status: $atrErr');
      }
    }

    // If this delivery belongs to a trip, keep trip status in sync.
    if (tripId != null) {
      final tripStatus = status == 'completed'
          ? 'completed'
          : (status == 'cancelled' ? 'cancelled' : 'in_progress');
      try {
        await _client
            .from(tripTable)
            .update({'trip_status': tripStatus})
            .eq('trip_id', tripId);
      } catch (tripErr) {
        debugPrint('Could not update trip status: $tripErr');
      }
    }
  }

  Future<void> cancelDelivery(String deliveryId) async {
    await updateDeliveryStatus(deliveryId, 'cancelled');
  }

  /// Hands [deliveryId] back to dispatch: it is unassigned from this rider and
  /// set back to pending so it can go to someone else. Unlike [cancelDelivery]
  /// the customer's order stays alive.
  ///
  /// Uses the `rider_release_delivery` database function
  /// (docs/rider-app-fixes.sql), which may unassign a row the rider then no
  /// longer has access to. Without it, falls back to a direct update, which
  /// only works while row level security is off.
  Future<void> releaseDelivery(String deliveryId) async {
    final ref = parseDeliveryId(deliveryId);
    if (ref.key.isEmpty) throw Exception('Delivery "$deliveryId" has no id.');

    try {
      await _client.rpc(
        'rider_release_delivery',
        params: {'p_delivery_id': deliveryId.trim()},
      );
    } on PostgrestException catch (error) {
      if (!_isMissingFunction(error)) rethrow;
      await _releaseDeliveryDirectly(ref);
    }

    try {
      final user = await currentUserOrRestored();
      if (user != null) {
        await updateRiderAvailability(
          riderId: user.id,
          availability: RiderAvailability.available,
        );
      }
    } catch (availErr) {
      debugPrint('Could not reset rider availability: $availErr');
    }
  }

  Future<void> _releaseDeliveryDirectly(
    ({bool isPersonal, String key}) ref,
  ) async {
    final table = ref.isPersonal ? personalDeliveryTable : deliveryTable;
    var payload = ref.isPersonal
        ? <String, dynamic>{
            'status': 'Pending',
            'assigned_rider_user_id': null,
            'assigned_rider_nic': null,
          }
        : <String, dynamic>{'delivery_status': 'pending', 'trip_id': null};

    List<dynamic> updated;
    while (true) {
      try {
        updated = await _client
            .from(table)
            .update(payload)
            .eq(ref.isPersonal ? 'pd_id' : 'del_id', ref.key)
            .select();
        break;
      } catch (error) {
        final next = _withoutMissingColumn(payload, error);
        if (next == null || next.isEmpty) {
          throw Exception(
            'Could not hand the delivery back. Run docs/rider-app-fixes.sql '
            'in Supabase, then try again.',
          );
        }
        payload = next;
      }
    }
    if (updated.isEmpty) {
      throw Exception(
        'Could not hand the delivery back. Run docs/rider-app-fixes.sql in '
        'Supabase, then try again.',
      );
    }

    // Keep a linked ATR request in step, best effort.
    final row = updated.first;
    if (!ref.isPersonal && row is Map) {
      final sourceType = row['source_type']?.toString().toLowerCase();
      final sourceId = row['source_id'];
      if (sourceType == 'atr' && sourceId != null) {
        try {
          await _client
              .from('atr')
              .update({'status': 'Pending'})
              .eq('atr_id', sourceId);
        } catch (atrErr) {
          debugPrint('Could not update atr status: $atrErr');
        }
      }
    }
  }

  bool _isMissingFunction(PostgrestException error) {
    return error.code == 'PGRST202' ||
        error.message.toLowerCase().contains('could not find the function');
  }

  /// Fetches one delivery from the table [deliveryId] belongs to; see
  /// [parseDeliveryId]. Returns null when there is no such row.
  Future<Map<String, dynamic>?> getDeliveryById(String deliveryId) async {
    final ref = parseDeliveryId(deliveryId);
    if (ref.key.isEmpty) return null;

    final table = ref.isPersonal ? personalDeliveryTable : deliveryTable;
    final Map<String, dynamic>? row;
    try {
      row = await _client
          .from(table)
          .select()
          .eq(ref.isPersonal ? 'pd_id' : 'del_id', ref.key)
          .maybeSingle();
    } catch (error) {
      if (_isMissingTable(error, table)) return null;
      rethrow;
    }
    if (row == null) return null;

    final delivery = ref.isPersonal
        ? _normalizePersonalDelivery(Map<String, dynamic>.from(row))
        : _normalizeDelivery(Map<String, dynamic>.from(row));
    // Same enrichment as the list, or opening a delivery would blank the
    // recipient, sender and price it showed a moment ago.
    await _attachRelatedDetails([delivery]);
    return delivery;
  }

  Future<void> updateRiderLiveLocation({
    required String riderId,
    required double latitude,
    required double longitude,
    required double accuracy,
    required double speed,
    required double heading,
  }) async {
    // UTC with an explicit offset. A bare local time is read by Postgres as
    // UTC, which put every fix 5.5 hours in the future for Sri Lanka and broke
    // "last seen" and staleness checks on the customer side.
    final now = DateTime.now().toUtc().toIso8601String();
    final location = <String, dynamic>{
      'rider_id': riderId,
      'latitude': latitude,
      'longitude': longitude,
      'accuracy': accuracy,
      'speed': speed,
      'heading': heading,
      'is_online': true,
      'updated_at': now,
    };

    await _runAllLocationWrites([
      () => _upsertRiderLocationRow(riderId, location),
      () => _updateRiderByCandidates(
        _riderLookupCandidates(riderId, email: currentUser?.email),
        {
          'firebase_uid': riderId,
          'live_location': location,
          'is_tracking': true,
          'last_location_at': now,
        },
        insertIfMissing: false,
      ),
      () => _updateLiveDeliveryLocations(riderId, location, now),
    ]);
  }

  static const riderLocationsTable = 'rider_locations';

  /// Runs every write even when an earlier one fails, then reports the first
  /// failure. These used to run in sequence, so one failing write (the
  /// missing rider_locations table) stopped the rider row and the delivery
  /// rows from ever receiving the position customers track.
  Future<void> _runAllLocationWrites(
    List<Future<void> Function()> writes,
  ) async {
    Object? firstError;
    for (final write in writes) {
      try {
        await write();
      } catch (error) {
        firstError ??= error;
      }
    }
    final error = firstError;
    if (error != null) throw error;
  }

  /// `rider_locations` is optional: this project does not have the table.
  /// docs/supabase-migration.sql creates it, if wanted.
  Future<void> _upsertRiderLocationRow(
    String riderId,
    Map<String, dynamic> data,
  ) async {
    try {
      await _client.from(riderLocationsTable).upsert({
        'id': riderId,
        ...data,
      }, onConflict: 'id');
    } catch (error) {
      if (_isMissingTable(error, riderLocationsTable)) return;
      rethrow;
    }
  }

  Future<void> markRiderLocationOffline(String riderId) async {
    final now = DateTime.now().toUtc().toIso8601String();
    final offlineData = {
      'rider_id': riderId,
      'is_online': false,
      'stopped_at': now,
      'updated_at': now,
    };

    await _runAllLocationWrites([
      () => _upsertRiderLocationRow(riderId, offlineData),
      () => _updateRiderByCandidates(
        _riderLookupCandidates(riderId, email: currentUser?.email),
        {
          'firebase_uid': riderId,
          'is_tracking': false,
          'last_location_at': now,
        },
        insertIfMissing: false,
      ),
      () => _updateLiveDeliveryLocations(riderId, {'is_online': false}, now),
    ]);
  }

  // Statistics
  /// Delivery counters for [userId].
  ///
  /// Buckets come from [DeliveryStats] so these match the dashboard exactly.
  /// The old version matched `status == 'pending'` literally, which counted
  /// nothing once the backend started handing out 'assigned' and 'accepted'.
  Future<DeliveryStats> getRiderStats(String userId) async {
    return DeliveryStats.fromDeliveries(await getAssignedDeliveries());
  }

  Future<void> _updateLiveDeliveryLocations(
    String riderId,
    Map<String, dynamic> location,
    String updatedAt,
  ) async {
    final lat = location['latitude'];
    final lng = location['longitude'];

    // 1. Update personal_delivery records assigned to this rider if location columns exist
    try {
      await _client
          .from('personal_delivery')
          .update({
            'rider_lat': lat,
            'rider_lng': lng,
            'last_location_at': updatedAt,
          })
          .eq('assigned_rider_user_id', riderId)
          .inFilter('status', [
            'Assigned',
            'Accepted',
            'Picked Up',
            'In Transit',
          ]);
    } catch (_) {
      // Column may not exist on some deployments, ignore gracefully
    }

    // 2. Legacy deliveries have no rider column; they reach the rider through
    //    trip.rider_nic, so the open deliveries on this rider's trips get the
    //    fix. The columns come from docs/rider-app-fixes.sql.
    try {
      final tripIds = await _openTripIdsForLocation();
      if (tripIds.isEmpty) return;
      await _client
          .from(deliveryTable)
          .update({
            'rider_lat': lat,
            'rider_lng': lng,
            'last_location_at': updatedAt,
          })
          .inFilter('trip_id', tripIds)
          .not('delivery_status', 'in', '(completed,cancelled)');
    } catch (_) {
      // Columns not added yet; rider_locations still carries the fix.
    }
  }

  List<dynamic> _locationTripIds = const [];
  DateTime? _locationTripIdsAt;

  /// This rider's trip ids, refreshed every two minutes rather than on every
  /// GPS fix.
  Future<List<dynamic>> _openTripIdsForLocation() async {
    final fetchedAt = _locationTripIdsAt;
    if (fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < const Duration(minutes: 2)) {
      return _locationTripIds;
    }
    final trips = await getAssignedTrips();
    _locationTripIds = [
      for (final trip in trips)
        if (trip['trip_id'] != null) trip['trip_id'],
    ];
    _locationTripIdsAt = DateTime.now();
    return _locationTripIds;
  }

  Map<String, dynamic>? _withoutMissingColumn(
    Map<String, dynamic> payload,
    Object error,
  ) {
    final missingColumn = _missingColumnFrom(error);
    if (missingColumn == null || !payload.containsKey(missingColumn)) {
      return null;
    }

    return Map<String, dynamic>.from(payload)..remove(missingColumn);
  }

  Map<String, dynamic> _riderPayloadForSchema(Map<String, dynamic> data) {
    final payload = <String, dynamic>{};

    Object? firstValue(List<String> sourceKeys) {
      for (final key in sourceKeys) {
        if (!data.containsKey(key)) continue;
        final value = data[key];
        if (value == null) continue;
        if (value is String && value.trim().isEmpty) continue;
        return value is String ? value.trim() : value;
      }
      return null;
    }

    void setAll(List<String> columns, List<String> sourceKeys) {
      final value = firstValue(sourceKeys);
      if (value == null) return;
      for (final column in columns) {
        payload[column] = value;
      }
    }

    setAll(
      ['id', 'user_id', 'firebase_uid'],
      ['id', 'user_id', 'firebase_uid'],
    );
    setAll(['email', 'Email'], ['email', 'Email']);
    setAll(['nic_number', 'NIC'], ['nic_number', 'NIC']);
    setAll(['full_name', 'Name'], ['full_name', 'Name']);
    setAll(['phone_number', 'Phone_Number'], ['phone_number', 'Phone_Number']);
    setAll(['branch', 'Branch'], ['branch', 'Branch']);
    setAll(['home_address', 'Address'], ['home_address', 'Address']);
    setAll(
      ['emergency_contact', 'Emergency_Contact'],
      ['emergency_contact', 'Emergency_Contact'],
    );
    setAll(['vehicle_type', 'Vehicle_Type'], ['vehicle_type', 'Vehicle_Type']);
    setAll(
      ['vehicle_number', 'Vehicle_No', 'Vehicle_Number'],
      ['vehicle_number', 'Vehicle_No', 'Vehicle_Number'],
    );
    setAll(
      ['driving_license', 'Driver_Licence_No'],
      ['driving_license', 'Driver_Licence_No'],
    );
    setAll(
      ['profile_photo_url', 'Profile_Photo_Url'],
      ['profile_photo_url', 'Profile_Photo_Url'],
    );
    setAll(['profile_completed_at'], ['profile_completed_at']);
    setAll(['updated_at'], ['updated_at']);
    setAll(['current_lat'], ['current_lat']);
    setAll(['current_lng'], ['current_lng']);
    setAll(['live_location'], ['live_location']);
    setAll(['is_tracking'], ['is_tracking']);
    setAll(['last_location_at'], ['last_location_at']);

    return payload;
  }

  Map<String, dynamic> _legacyRiderPayloadForTable(Map<String, dynamic> data) {
    final payload = <String, dynamic>{};

    void setFirst(String column, List<String> sourceKeys) {
      for (final key in sourceKeys) {
        if (!data.containsKey(key)) continue;
        final value = data[key];
        if (value == null) continue;
        if (value is String && value.trim().isEmpty) continue;
        payload[column] = value is String ? value.trim() : value;
        return;
      }
    }

    setFirst('NIC', ['NIC', 'nic_number']);
    setFirst('user_id', ['user_id', 'id', 'firebase_uid']);
    setFirst('Name', ['Name', 'full_name']);
    setFirst('Phone_Number', ['Phone_Number', 'phone_number']);
    setFirst('Branch', ['Branch', 'branch']);
    setFirst('email', ['email', 'Email']);
    setFirst('Address', ['Address', 'home_address']);
    setFirst('Emergency_Contact', ['Emergency_Contact', 'emergency_contact']);
    setFirst('Vehicle_Type', ['Vehicle_Type', 'vehicle_type']);
    setFirst('Vehicle_Number', [
      'Vehicle_Number',
      'Vehicle_No',
      'vehicle_number',
    ]);
    setFirst('Driver_Licence_No', ['Driver_Licence_No', 'driving_license']);
    setFirst('Profile_Photo_Url', ['Profile_Photo_Url', 'profile_photo_url']);

    final email = payload['email'];
    if (email is String) payload['email'] = email.toLowerCase();

    return payload;
  }

  Future<Map<String, dynamic>?> _selectRiderByCandidates(
    List<MapEntry<String, String>> candidates,
  ) async {
    Object? lastError;

    for (final candidate in candidates) {
      try {
        final response = await _client
            .from(riderTable)
            .select()
            .whereRiderCandidate(candidate, claimantId: currentUser?.id)
            .limit(10);

        final profile = _bestRiderProfile(response);
        if (profile != null) return profile;
      } catch (error) {
        if (_isMissingFilterColumn(error, candidate.key)) {
          lastError = error;
          continue;
        }
        rethrow;
      }
    }

    if (lastError != null && candidates.length == 1) throw lastError;
    return null;
  }

  Map<String, dynamic>? _bestRiderProfile(dynamic response) {
    if (response is! List || response.isEmpty) return null;

    Map<String, dynamic>? bestProfile;
    var bestScore = -1;
    for (final row in response) {
      if (row is! Map) continue;
      final profile = Map<String, dynamic>.from(row);
      final score = _profileCompletenessScore(profile);
      if (score > bestScore) {
        bestScore = score;
        bestProfile = profile;
      }
    }
    return bestProfile;
  }

  int _profileCompletenessScore(Map<String, dynamic> profile) {
    const keys = [
      'Name',
      'full_name',
      'Phone_Number',
      'phone_number',
      'Branch',
      'branch',
      'NIC',
      'nic_number',
      'Address',
      'home_address',
      'Emergency_Contact',
      'emergency_contact',
      'Vehicle_Type',
      'vehicle_type',
      'Vehicle_Number',
      'Vehicle_No',
      'vehicle_number',
      'Driver_Licence_No',
      'driving_license',
    ];

    var score = 0;
    for (final key in keys) {
      final value = profile[key];
      if (value is String && value.trim().isNotEmpty) score++;
    }
    return score;
  }

  Future<bool> _updateRiderByCandidates(
    List<MapEntry<String, String>> candidates,
    Map<String, dynamic> data, {
    bool insertIfMissing = true,
  }) async {
    final schemaPayload = _riderPayloadForSchema(data);
    final allCandidates = _mergeRiderLookupCandidates([
      ...candidates,
      ..._riderLookupCandidatesFromPayload(schemaPayload),
    ]);

    for (final candidate in allCandidates) {
      var payload = Map<String, dynamic>.from(schemaPayload);

      while (true) {
        try {
          final updatedRows = await _client
              .from(riderTable)
              .update(payload)
              .whereRiderCandidate(candidate, claimantId: currentUser?.id)
              .select();
          if (updatedRows.isNotEmpty) return true;
          break;
        } catch (error) {
          if (_isMissingFilterColumn(error, candidate.key)) {
            break;
          }

          final nextPayload = _withoutMissingColumn(payload, error);
          if (nextPayload == null) {
            break;
          }
          payload = nextPayload;
        }
      }
    }

    if (!insertIfMissing) return false;
    await _insertRider(data);
    return true;
  }

  Future<Map<String, dynamic>?> _updateExistingRiderByCandidates(
    List<MapEntry<String, String>> candidates,
    Map<String, dynamic> data,
  ) async {
    final allCandidates = _mergeRiderLookupCandidates(candidates);

    for (final candidate in allCandidates) {
      var payload = Map<String, dynamic>.from(data);

      while (payload.isNotEmpty) {
        try {
          final updatedRows = await _client
              .from(riderTable)
              .update(payload)
              .whereRiderCandidate(candidate, claimantId: currentUser?.id)
              .select();
          final updatedProfile = _bestRiderProfile(updatedRows);
          if (updatedProfile != null) return updatedProfile;
          break;
        } catch (error) {
          if (_isMissingFilterColumn(error, candidate.key)) break;

          final nextPayload = _withoutMissingColumn(payload, error);
          if (nextPayload == null || nextPayload.isEmpty) rethrow;
          payload = nextPayload;
        }
      }
    }

    return null;
  }

  int _compareDeliveriesNewestFirst(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) {
    final aDate = _deliveryDate(a);
    final bDate = _deliveryDate(b);
    if (aDate == null && bDate == null) return 0;
    if (aDate == null) return 1;
    if (bDate == null) return -1;
    return bDate.compareTo(aDate);
  }

  DateTime? _deliveryDate(Map<String, dynamic> delivery) {
    for (final key in const [
      'created_at',
      'createdAt',
      'created_at_iso',
      'updated_at',
      'updatedAt',
    ]) {
      final value = delivery[key];
      if (value is DateTime) return value;
      if (value is String) {
        final parsed = DateTime.tryParse(value);
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  Future<void> _insertRider(Map<String, dynamic> data) async {
    var payload = _riderPayloadForSchema(data);
    if (!payload.containsKey('NIC')) {
      throw Exception('Please enter NIC number before saving your profile.');
    }

    while (true) {
      try {
        await _client.from(riderTable).insert(payload);
        return;
      } catch (error) {
        if (_isDuplicateKey(error)) {
          await _updateRiderByColumn(
            column: 'NIC',
            value: payload['NIC']?.toString(),
            data: payload,
          );
          return;
        }

        final nextPayload = _withoutMissingColumn(payload, error);
        if (nextPayload == null || nextPayload.isEmpty) rethrow;
        payload = nextPayload;
      }
    }
  }

  Future<void> _updateRiderByColumn({
    required String column,
    required String? value,
    required Map<String, dynamic> data,
  }) async {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      throw Exception('Cannot update rider without $column.');
    }

    var payload = _riderPayloadForSchema(data);
    while (true) {
      try {
        final updated = await _client
            .from(riderTable)
            .update(payload)
            .whereRiderCandidate(
              MapEntry(column, trimmed),
              claimantId: currentUser?.id,
            )
            .select();
        if (updated.isEmpty) {
          throw Exception(
            'This $column is already registered to another rider account. '
            'Contact your branch if this is your $column.',
          );
        }
        return;
      } catch (error) {
        if (error is! PostgrestException) rethrow;
        final nextPayload = _withoutMissingColumn(payload, error);
        if (nextPayload == null || nextPayload.isEmpty) rethrow;
        payload = nextPayload;
      }
    }
  }

  List<MapEntry<String, String>> _riderLookupCandidates(
    String userId, {
    String? email,
  }) {
    final candidates = <MapEntry<String, String>>[MapEntry('user_id', userId)];
    final trimmed = email?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      candidates.add(MapEntry('email', trimmed.toLowerCase()));
    }
    return candidates;
  }

  String _profileCacheKey(String userId) => 'rider_profile_$userId';

  Future<String?> _cachedAuthEmail() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_lastAuthEmailKey);
  }

  Future<void> _cacheAuthEmail(String email) async {
    final trimmed = email.trim().toLowerCase();
    if (trimmed.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastAuthEmailKey, trimmed);
  }

  Future<Map<String, dynamic>?> _cachedUserProfile(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_profileCacheKey(userId));
    if (raw == null) return null;

    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      await prefs.remove(_profileCacheKey(userId));
      return null;
    }
  }

  Future<void> _cacheUserProfile(
    String userId,
    Map<String, dynamic> profile,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profileCacheKey(userId), jsonEncode(profile));
  }

  List<MapEntry<String, String>> _riderLookupCandidatesFromPayload(
    Map<String, dynamic> payload,
  ) {
    return _mergeRiderLookupCandidates(
      [
        _candidateFromPayload(payload, 'email'),
        _candidateFromPayload(payload, 'NIC'),
      ].whereType<MapEntry<String, String>>().toList(),
    );
  }

  MapEntry<String, String>? _candidateFromPayload(
    Map<String, dynamic> payload,
    String column,
  ) {
    return _candidateFromValue(column, payload[column]);
  }

  MapEntry<String, String>? _candidateFromValue(String column, Object? value) {
    if (value is! String || value.trim().isEmpty) return null;
    final trimmed = value.trim();
    return MapEntry(
      column,
      column == 'email' ? trimmed.toLowerCase() : trimmed,
    );
  }

  List<MapEntry<String, String>> _mergeRiderLookupCandidates(
    List<MapEntry<String, String>> candidates,
  ) {
    final merged = <MapEntry<String, String>>[];
    final seen = <String>{};

    for (final candidate in candidates) {
      final value = candidate.value.trim();
      if (value.isEmpty) continue;
      final key = '${candidate.key}=$value';
      if (seen.add(key)) merged.add(MapEntry(candidate.key, value));
    }

    return merged;
  }

  String? _missingColumnFrom(Object error) {
    if (error is! PostgrestException || error.code != 'PGRST204') {
      return null;
    }

    final match = RegExp(
      r"Could not find the '([^']+)' column",
    ).firstMatch(error.message);
    return match?.group(1);
  }

  bool _isMissingFilterColumn(Object error, String column) {
    return _isMissingFilterColumnOnTable(error, riderTable, column);
  }

  bool _isMissingFilterColumnOnTable(
    Object error,
    String table,
    String column,
  ) {
    if (error is! PostgrestException || error.code != '42703') {
      return false;
    }

    final message = error.message.toLowerCase();
    final tableName = table.toLowerCase();
    final filterColumn = column.toLowerCase();
    return message.contains('column $tableName.$filterColumn does not exist') ||
        message.contains('column "$tableName"."$filterColumn" does not exist');
  }

  bool _isDuplicateKey(Object error) {
    return error is PostgrestException && error.code == '23505';
  }

  bool _isMissingTable(Object error, String table) {
    if (error is! PostgrestException) return false;
    final message = error.message.toLowerCase();
    final tableName = table.toLowerCase();
    return error.code == 'PGRST205' &&
        message.contains('public.$tableName') &&
        message.contains('schema cache');
  }

  String _contentTypeForFile(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }
}

/// Applies one rider lookup candidate as a filter.
///
/// Emails are matched without regard to case: a rider row saved as
/// "Name@Gmail.com" must still be found for a login of "name@gmail.com",
/// otherwise the app cannot load the profile or save availability. Other
/// columns (user_id, NIC) are matched exactly.
extension _RiderCandidateFilter<T> on PostgrestFilterBuilder<T> {
  /// Matches rider rows on [candidate]. With a [claimantId], a match by email
  /// or NIC only counts on a row that is unclaimed or already this login's:
  /// otherwise anyone who typed another rider's NIC at registration took over
  /// that rider's row.
  PostgrestFilterBuilder<T> whereRiderCandidate(
    MapEntry<String, String> candidate, {
    String? claimantId,
  }) {
    final value = candidate.value;
    PostgrestFilterBuilder<T> query;
    // '*' and '%' are wildcards in a PostgREST pattern; an address holding
    // either falls back to an exact match rather than matching other rows.
    if (candidate.key != 'email' ||
        value.contains('*') ||
        value.contains('%')) {
      query = eq(candidate.key, value);
    } else {
      // '_' matches any single character in ILIKE, and '\' is the escape.
      final pattern = value.replaceAll(r'\', r'\\').replaceAll('_', r'\_');
      query = ilike(candidate.key, pattern);
    }

    final owner = claimantId?.trim();
    if (owner == null || owner.isEmpty || candidate.key == 'user_id') {
      return query;
    }
    return query.or('user_id.is.null,user_id.eq.$owner');
  }
}
