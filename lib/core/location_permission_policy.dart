import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

/// What ride tracking needs from the OS, per platform. One place for every
/// iOS/Android difference in the location-permission flow, so call sites don't
/// grow their own `Platform.isIOS` checks.
///
/// - **Android** needs "Allow all the time" (`always`) plus notification
///   permission for the foreground-service notification. Unchanged from the
///   Play release.
/// - **iOS** only needs "While Using the App" (`whileInUse`). Tracking starts
///   while the app is open, and the location stream keeps running with the
///   screen locked through the `location` background mode
///   (`AppleSettings.allowBackgroundLocationUpdates`), with the blue status-bar
///   indicator showing. In-app, iOS never offers `always` anyway: geolocator
///   only asks for When-In-Use. iOS shows no tracking notification
///   (`IOSNotificationOptions(showNotification: false)`), so notification
///   permission is neither needed nor requested.
///
/// Uses [defaultTargetPlatform] so tests can switch platforms with
/// `debugDefaultTargetPlatformOverride`.
class LocationPermissionPolicy {
  const LocationPermissionPolicy({required this.isIOS});

  /// The policy for the platform the app is running on.
  static LocationPermissionPolicy get current => LocationPermissionPolicy(
        isIOS: defaultTargetPlatform == TargetPlatform.iOS,
      );

  final bool isIOS;

  /// Whether [permission] is enough to start and keep ride tracking.
  bool allowsTracking(LocationPermission permission) =>
      permission == LocationPermission.always ||
      (isIOS && permission == LocationPermission.whileInUse);

  /// Whether tracking is gated on notification permission.
  bool get needsNotificationPermission => !isIOS;

  /// Title for the "go to Settings" dialog shown when tracking permission is
  /// missing. [android] is the platform's existing copy, returned as-is.
  String settingsDialogTitle(String android) =>
      isIOS ? 'Location Access Needed' : android;

  /// Body for the same dialog. [android] is returned as-is on Android.
  String settingsDialogMessage(String android) =>
      isIOS ? iosSettingsMessage : android;

  static const String iosSettingsMessage =
      'Elan Instructor needs your location to track rides. In Settings, tap '
      'Location and choose "While Using the App".';
}
