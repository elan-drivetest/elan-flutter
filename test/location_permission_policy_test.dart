import 'package:dartz/dartz.dart';
import 'package:elan/core/cache/cache_manager.dart';
import 'package:elan/core/cache/cache_manager_impl.dart';
import 'package:elan/core/location_permission_policy.dart';
import 'package:elan/data/location_request_service/location_request_service.dart';
import 'package:elan/presentation/bloc/location_bloc/location_bloc.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/models/notification_permission.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

/// iOS tracks on When-In-Use and never gates on notifications; Android keeps
/// requiring "Allow all the time" plus notification permission.

class _FakeLocationService implements LocationRequestService {
  _FakeLocationService({required this.afterRequest});

  /// What the OS prompt resolves to.
  final LocationPermission afterRequest;
  int notificationChecks = 0;
  int backgroundRequests = 0;

  @override
  Future<NotificationPermission> checkNotificationPermission() async {
    notificationChecks++;
    return NotificationPermission.denied;
  }

  @override
  Future<NotificationPermission> requestNotificationPermission() async =>
      NotificationPermission.denied;
  @override
  Future<bool> hasBackgroundPermission() async => false;
  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.denied;
  @override
  Future<LocationPermission> requestPermission() async => afterRequest;
  @override
  Future<bool> requestBackgroundPermission() async {
    backgroundRequests++;
    return false;
  }

  @override
  Future<bool> isIgnoringBatteryOptimizations() async => true;
  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<Either<String?, Position>> getCurrentLocation() async =>
      left('no fix in tests');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not stubbed');
}

class _MemoryCache extends CacheManager {
  final Map<String, String> store = {};
  @override
  Future<void> setBool(String key, bool value) async =>
      store[key] = value.toString();
  @override
  Future<bool?> getBool(String key) async =>
      store[key] == null ? null : store[key] == 'true';
}

void main() {
  group('LocationPermissionPolicy', () {
    const ios = LocationPermissionPolicy(isIOS: true);
    const android = LocationPermissionPolicy(isIOS: false);

    test('iOS tracks on whileInUse or always', () {
      expect(ios.allowsTracking(LocationPermission.whileInUse), isTrue);
      expect(ios.allowsTracking(LocationPermission.always), isTrue);
      expect(ios.allowsTracking(LocationPermission.denied), isFalse);
      expect(ios.allowsTracking(LocationPermission.deniedForever), isFalse);
    });

    test('Android still needs always', () {
      expect(android.allowsTracking(LocationPermission.always), isTrue);
      expect(android.allowsTracking(LocationPermission.whileInUse), isFalse);
      expect(android.allowsTracking(LocationPermission.denied), isFalse);
    });

    test('only Android gates on notification permission', () {
      expect(ios.needsNotificationPermission, isFalse);
      expect(android.needsNotificationPermission, isTrue);
    });

    test('Android dialog copy passes through unchanged', () {
      expect(android.settingsDialogTitle('A'), 'A');
      expect(android.settingsDialogMessage('B'), 'B');
      expect(ios.settingsDialogMessage('B'),
          LocationPermissionPolicy.iosSettingsMessage);
      expect(ios.settingsDialogMessage('B'), isNot(contains('all the time')));
    });

    test('current follows the target platform', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(LocationPermissionPolicy.current.isIOS, isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(LocationPermissionPolicy.current.isIOS, isFalse);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('LocationBloc background-permission flow', () {
    late CacheManagerImpl cache;

    setUp(() async {
      cache = CacheManagerImpl(_MemoryCache());
      await cache.setLocationDisclosureAccepted();
    });
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    Future<LocationState> run(_FakeLocationService service) async {
      final bloc = LocationBloc(service, cache);
      final seen = <LocationState>[];
      final sub = bloc.stream.listen(seen.add);
      bloc.add(const LocationEvent.checkBackgroundPermissions());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await sub.cancel();
      await bloc.close();
      return seen.last;
    }

    test('iOS: whileInUse succeeds without notification or Always', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final service =
          _FakeLocationService(afterRequest: LocationPermission.whileInUse);
      final state = await run(service);
      expect(state.status, LocationStatus.success);
      expect(service.notificationChecks, 0);
      expect(service.backgroundRequests, 0);
    });

    test('iOS: denial sends to Settings with iOS wording', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final state = await run(
          _FakeLocationService(afterRequest: LocationPermission.deniedForever));
      expect(state.status, LocationStatus.backgroundPermissionNotGranted);
      expect(state.errorMessage, LocationPermissionPolicy.iosSettingsMessage);
    });

    test('Android: notification permission still gates tracking', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final service =
          _FakeLocationService(afterRequest: LocationPermission.whileInUse);
      final state = await run(service);
      expect(state.status, LocationStatus.backgroundPermissionNotGranted);
      expect(state.errorMessage, 'Notification permission not granted.');
      expect(service.notificationChecks, 1);
    });
  });
}
