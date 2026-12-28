import 'package:injectable/injectable.dart';
import 'cache_manager.dart';
import 'key.dart';

@lazySingleton
class CacheManagerImpl {
  final CacheManager _cache;

  CacheManagerImpl(this._cache);

  Future<void> clean() async {
    await _cache.clearAll();
  }

  /// Wipes everything a deleted account left on the device: session marker,
  /// ride ids, the cached active booking (which holds customer PII) and the
  /// offline GPS queue. Only device-level flags (onboarding seen, location
  /// disclosure accepted) survive, since they describe the device, not the
  /// account.
  Future<void> wipeAccountData() async {
    final seenOnboarding = await getHasSeenOnboarding();
    final disclosureAccepted = await getLocationDisclosureAccepted();
    await _cache.clearAll();
    if (seenOnboarding) await setHasSeenOnboarding();
    if (disclosureAccepted) await setLocationDisclosureAccepted();
  }

  // Future<String?> getToken() => _cache.getString(Key.token.keyValue);
  //
  // Future<void> setToken({required String? token}) async {
  //   if (token != null) {
  //     await _cache.setString(Key.token.keyValue, token);
  //   } else if (await _cache.containsKey(Key.token.keyValue)) {
  //     await _cache.remove(Key.token.keyValue);
  //   }
  // }

  /// The **ride session** id — what `/rides/location-tracking` and `/rides/stop`
  /// expect. Read by the background isolate on every tracking tick.
  ///
  /// This must never hold a booking id. It did: `_onStartRide` used to write
  /// the booking id here, so every breadcrumb between Start and the next
  /// dashboard refresh was posted under the wrong `ride_session_id`.
  Future<int?> getTrackableRideId() =>
      _cache.getInt(Key.rideSessionId.keyValue);
  Future<void> setTrackableRideId({required String rideId}) =>
      _cache.setInt(Key.rideSessionId.keyValue, rideId);
  Future<void> clearTrackableRideId() =>
      _cache.remove(Key.rideSessionId.keyValue);

  Future<String?> getPricingConfig() =>
      _cache.getString(Key.pricingConfig.keyValue);
  Future<void> setPricingConfig({required String rawJson}) =>
      _cache.setString(Key.pricingConfig.keyValue, rawJson);

  Future<String?> getPendingLocationPings() =>
      _cache.getString(Key.pendingLocationPings.keyValue);
  Future<void> setPendingLocationPings({required String rawJson}) =>
      _cache.setString(Key.pendingLocationPings.keyValue, rawJson);

  /// The booking being driven — a fast path, not the only copy.
  ///
  /// `/rides/current` carries `booking_id` but none of these details (§8.8), so
  /// an empty cache is recoverable: re-fetch the booking by id.
  Future<String?> getActiveBooking() =>
      _cache.getString(Key.activeBooking.keyValue);
  Future<void> setActiveBooking({required String rawJson}) =>
      _cache.setString(Key.activeBooking.keyValue, rawJson);
  Future<void> clearActiveBooking() =>
      _cache.remove(Key.activeBooking.keyValue);

  /// See [Key.hasSession] — the flag that keeps a network blip from being
  /// mistaken for a logout.
  Future<bool> getHasSession() async =>
      (await _cache.getBool(Key.hasSession.keyValue)) ?? false;

  Future<void> setHasSession() => _cache.setBool(Key.hasSession.keyValue, true);

  Future<void> clearHasSession() => _cache.remove(Key.hasSession.keyValue);

  /// See [Key.hasSeenOnboarding].
  Future<bool> getHasSeenOnboarding() async =>
      (await _cache.getBool(Key.hasSeenOnboarding.keyValue)) ?? false;

  Future<void> setHasSeenOnboarding() =>
      _cache.setBool(Key.hasSeenOnboarding.keyValue, true);

  /// See [Key.pendingSignup]. Raw JSON; parse with `PendingSignup.decode`.
  Future<String?> getPendingSignup() =>
      _cache.getString(Key.pendingSignup.keyValue);

  Future<void> setPendingSignup({required String rawJson}) =>
      _cache.setString(Key.pendingSignup.keyValue, rawJson);

  Future<void> clearPendingSignup() =>
      _cache.remove(Key.pendingSignup.keyValue);

  /// See [Key.locationDisclosureAccepted].
  Future<bool> getLocationDisclosureAccepted() async =>
      (await _cache.getBool(Key.locationDisclosureAccepted.keyValue)) ?? false;

  Future<void> setLocationDisclosureAccepted() =>
      _cache.setBool(Key.locationDisclosureAccepted.keyValue, true);
}
