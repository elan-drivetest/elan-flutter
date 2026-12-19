import 'package:elan/core/location_permission_policy.dart';
import 'package:elan/core/instructor_pay.dart';
import 'package:elan/core/booking_time.dart';
import 'dart:async';
import 'dart:developer';
import 'package:elan/core/payout_readiness.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:elan/core/app_colors.dart';
import 'package:elan/core/extension/pretty_date_time.dart';
import 'package:elan/core/money.dart';
import 'package:elan/core/ride_windows.dart';
import 'package:elan/domain/common/ride/ride_shape.dart';
import 'package:elan/presentation/bloc/pricing_config_bloc/pricing_config_bloc.dart';
import 'package:elan/core/styles.dart';
import 'package:elan/data/location_request_service/location_request_service.dart';
import 'package:elan/data/trace/location_service.dart';
import 'package:elan/domain/vehicle_request_response/vehicle_request_response.dart';
import 'package:elan/injection.dart';
import 'package:elan/presentation/bloc/available_ride_bloc/available_ride_bloc.dart';
import 'package:elan/presentation/bloc/complete_ride_bloc/complete_ride_bloc.dart';
import 'package:elan/presentation/bloc/earnings_summary_bloc/earnings_summary_bloc.dart';
import 'package:elan/presentation/bloc/instructor_info_bloc/instructor_info_bloc.dart';
import 'package:elan/presentation/bloc/instructor_ride_bloc/instructor_ride_bloc.dart';
import 'package:elan/presentation/bloc/location_bloc/location_bloc.dart';
import 'package:elan/presentation/bloc/stripe_onboarding_bloc/stripe_onboarding_bloc.dart';
import 'package:elan/presentation/bloc/upcoming_ride_bloc/upcoming_ride_bloc.dart';
import 'package:elan/presentation/navigation/page_name.dart';
import 'package:elan/presentation/ui/dialog/location_dialog/open_setting_dialog.dart';
import 'package:elan/presentation/ui/dialog/location_dialog/permission_warning_dialog.dart';
import 'package:elan/presentation/ui/pages/dashboard_page/dialog/transfer_dialog.dart';
import 'package:elan/presentation/ui/pages/location_disclosure_page/location_disclosure_page.dart';
import 'package:elan/presentation/ui/pages/legal_acceptance_page/legal_acceptance_page.dart';
import 'package:elan/presentation/bloc/legal_bloc/legal_bloc.dart';
import 'package:elan/presentation/ui/widgets/home/active_ride_card.dart';
import 'package:elan/presentation/ui/widgets/home/dashboard_card_section.dart';
import 'package:elan/presentation/ui/widgets/home/ride_history_card.dart';
import 'package:elan/presentation/ui/widgets/home/total_earnings_card.dart';
import 'package:elan/presentation/ui/widgets/home/upcoming_ride_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:skeletonizer/skeletonizer.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:elan/presentation/ui/extension/skeletonizer_extension.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final ValueNotifier<bool> isServiceRunning = ValueNotifier(false);
  final _locationRequestService = getIt<LocationRequestService>();
  final _reasonController = TextEditingController();
  //String? timeZone;

  final battery = Battery();
  int batteryLevel = 0;

  /// Guards against stacking a second disclosure while one is open.
  bool _disclosureOpen = false;

  bool _legalOpen = false;

  /// Blocking legal acceptance. Before the location disclosure on purpose:
  /// nothing else on this screen matters until the agreements are accepted.
  Future<void> _showLegalAcceptance() async {
    if (_legalOpen) return;
    _legalOpen = true;
    await LegalAcceptancePage.show(context);
    _legalOpen = false;
    // A disclosure request that arrived while this was open was deferred.
    if (mounted && _disclosureDeferred) {
      _disclosureDeferred = false;
      context
          .read<LocationBloc>()
          .add(const LocationEvent.checkAllPermissions());
    }
  }

  bool _disclosureDeferred = false;

  /// The battery hint is shown at most once per app run.
  static bool _batteryHintShown = false;

  Future<void> _showLocationDisclosure() async {
    if (_disclosureOpen) return;
    if (_legalOpen) {
      // Never stack the disclosure on top of the legal screen.
      _disclosureDeferred = true;
      return;
    }
    _disclosureOpen = true;
    final accepted = await LocationDisclosurePage.show(context);
    _disclosureOpen = false;
    if (!accepted || !mounted) return;
    context.read<LocationBloc>().add(const LocationEvent.acceptDisclosure());
  }

  void _maybeShowBatteryHint() {
    if (_batteryHintShown) return;
    _batteryHintShown = true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 8),
        content: const Text(
            'Battery optimization may pause ride tracking when your screen '
            'is off.'),
        action: SnackBarAction(
          label: 'Settings',
          onPressed: () =>
              unawaited(_locationRequestService.openBatteryOptimizationSettings()),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    context.read<InstructorInfoBloc>().add(InstructorInfoEvent.getInfo());
    context.read<InstructorRideBloc>().add(InstructorRideEvent.requestData());
    unawaited(_reconcileStripeStatus());
    context.read<UpcomingRideBloc>().add(UpcomingRideEvent.requestData());
    context.read<CompleteRideBloc>().add(CompleteRideEvent.requestData());
    // EarningsSummaryBloc is app-scoped, so unlike the other blocs above it is
    // not constructed per-visit — this screen has to ask for its own data.
    context
        .read<EarningsSummaryBloc>()
        .add(const EarningsSummaryEvent.getEarningsSummary());
    context.read<LegalBloc>().add(const LegalEvent.fetch());
    // checkAllPermissions internally runs checkBackgroundPermissions sequentially
    context.read<LocationBloc>().add(const LocationEvent.checkAllPermissions());
    getInfo();
    _updateServiceStatus();
  }

  void getInfo() async {
    //timeZone = await FlutterNativeTimezone.getLocalTimezone();
    batteryLevel = await battery.batteryLevel;
  }

  /// Force the instructor row back into agreement with Stripe, then re-read it.
  ///
  /// Deliberately *not* awaited by `initState`: the profile fetch above fires
  /// first so the dashboard paints immediately, and this reconciliation lands
  /// behind it. The second `getInfo` is what picks up a corrected
  /// `profile_completion_percentage` — the status endpoint recalculates it
  /// server-side, and nothing else on this screen would ever re-read it.
  ///
  /// Without the await between the two, the profile read beats the Stripe
  /// round-trip and returns the stale row; see [StripeOnboardingRefresh].
  Future<void> _reconcileStripeStatus() async {
    final stripeBloc = context.read<StripeOnboardingBloc>();
    final instructorBloc = context.read<InstructorInfoBloc>();

    await stripeBloc.refreshStatus();
    if (!mounted) return;
    instructorBloc.add(const InstructorInfoEvent.getInfo());
  }

  void _updateServiceStatus() async {
    final locationService = LocationService.instance;
    final running = await locationService.isRunningService;

    if (mounted && isServiceRunning.value != running) {
      isServiceRunning.value = running;
    }

    if (running) {
      locationService.addLocationChangedCallback(_onLocationChanged);
    } else {
      locationService.removeLocationChangedCallback(_onLocationChanged);
    }
  }

  void _startTraceService() async {
    final locationService = LocationService.instance;

    if (await locationService.isRunningService) {
      log("ℹ️ Location Service already running");
      locationService.addLocationChangedCallback(_onLocationChanged);
      return;
    }
    log("🚀 Starting Tracking");
    await locationService.start();
    locationService.addLocationChangedCallback(_onLocationChanged);
  }

  void _stopTraceService() {
    final locationService = LocationService.instance;
    locationService.removeLocationChangedCallback(_onLocationChanged);
    locationService.stop();
    log("🛑 Tracking stopped.");
  }

  void _onLocationChanged(Position location) {
    log("📍 Location Changed: ${location.latitude}, ${location.longitude}");
  }

  @override
  void dispose() {
    _reasonController.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: _buildAppBar(context),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16.0),
          child: RefreshIndicator(
            onRefresh: () async {
              context
                  .read<LocationBloc>()
                  .add(const LocationEvent.checkAllPermissions());

              //context.read<InstructorInfoBloc>().add(InstructorInfoEvent.getInfo());
              context
                  .read<InstructorRideBloc>()
                  .add(InstructorRideEvent.requestData());
              // context.read<StripeOnboardingBloc>().add(StripeOnboardingEvent.getInfo());
              context
                  .read<UpcomingRideBloc>()
                  .add(UpcomingRideEvent.refreshData());
              context
                  .read<CompleteRideBloc>()
                  .add(CompleteRideEvent.refreshData());
              context
                  .read<EarningsSummaryBloc>()
                  .add(const EarningsSummaryEvent.getEarningsSummary());
            },
            child: MultiBlocListener(
              listeners: [
                BlocListener<LegalBloc, LegalState>(
                  listenWhen: (prev, curr) =>
                      curr.status == LegalStatusCode.loaded &&
                      curr.mustAccept,
                  listener: (context, state) =>
                      unawaited(_showLegalAcceptance()),
                ),
                // Server-side gate: a 403 legalAcceptanceRequired on ride
                // accept or Stripe onboarding re-checks status, which re-opens
                // the acceptance screen above. Both blocs are app-wide and this
                // page stays mounted in the shell, so it catches it from any tab.
                BlocListener<UpcomingRideBloc, UpcomingRideState>(
                  listenWhen: (_, curr) =>
                      curr.status == UpcomingRideStatus.error &&
                      LegalBloc.isAcceptanceRequired(curr.errorResponse),
                  listener: (context, _) => context
                      .read<LegalBloc>()
                      .add(const LegalEvent.fetch()),
                ),
                BlocListener<StripeOnboardingBloc, StripeOnboardingState>(
                  listenWhen: (_, curr) =>
                      curr.status == StripeOnboardingStatus.error &&
                      LegalBloc.isAcceptanceRequired(curr.errorResponse),
                  listener: (context, _) => context
                      .read<LegalBloc>()
                      .add(const LegalEvent.fetch()),
                ),
                BlocListener<LocationBloc, LocationState>(
                  listener: (context, state) {
                    if (state.status == LocationStatus.disclosureRequired) {
                      unawaited(_showLocationDisclosure());
                      return;
                    }
                    if (state.status == LocationStatus.success &&
                        state.batteryRestricted) {
                      _maybeShowBatteryHint();
                    }
                    if (state.status == LocationStatus.success &&
                        state.location != null &&
                        state.rideId != null &&
                        state.shouldStart == true) {
                      context.read<InstructorRideBloc>().add(
                            InstructorRideEvent.start(
                              id: state.rideId,
                              // Cached so the active-ride screen has a
                              // destination — /rides/current returns no
                              // booking data at all (§8.8).
                              booking: state.booking,
                              lat: state.location?.latitude,
                              lot: state.location?.longitude,
                              accuracy: state.location?.accuracy,
                              speed: state.location?.speed,
                              bearing: state.location?.heading,
                              altitude: state.location?.altitude,
                              batteryLevel: batteryLevel,
                              // The bloc resolves null to the app default.
                              timezone: state.booking?.timezone,
                            ),
                          );
                    }
                    if (state.status == LocationStatus.permissionDenied) {
                      showDialog(
                        context: context,
                        builder: (BuildContext context) {
                          return OpenSettingDialog(
                            open: () {
                              context.read<LocationBloc>().add(
                                  const LocationEvent.checkAllPermissions());
                            },
                            cancel: () {
                              Navigator.of(context).pop(false);
                            },
                            title: "Location Access Needed",
                            description:
                                "To start or stop rides and view your route on the map, Please enable location permission from your device settings.",
                            bTitle: "Enable Permission",
                          );
                        },
                      );
                    }
                    if (state.status ==
                        LocationStatus.permissionPermanentlyDenied) {
                      showDialog(
                        context: context,
                        builder: (BuildContext context) {
                          return OpenSettingDialog(
                            open: () {
                              openAppSettings();
                            },
                            cancel: () {
                              Navigator.of(context).pop(false);
                            },
                            title: "Location Permission Disabled",
                            description:
                                "To start or stop rides and view your route on the map, Please allow location access in your device settings to continue.",
                            bTitle: "Open App Settings",
                          );
                        },
                      );
                    }

                    if (state.status == LocationStatus.gpsDisabled) {
                      showDialog(
                          context: context,
                          builder: (BuildContext context) {
                            return PermissionWarningDialog(
                              close: () {
                                Navigator.of(context).pop(false);
                              },
                              message:
                                  "Location services are required to start or stop a ride and navigate the map. Please enable location in your device settings to continue.",
                            );
                          });
                    }

                    if (state.status == LocationStatus.failure) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                            content: Text(state.errorMessage ??
                                'Location permission denied')),
                      );
                    }
                    if (state.status ==
                        LocationStatus.backgroundPermissionNotGranted) {
                      showDialog(
                        context: context,
                        builder: (BuildContext context) {
                          return OpenSettingDialog(
                            open: () {
                              openAppSettings();
                            },
                            cancel: () {
                              Navigator.of(context).pop(false);
                            },
                            title: LocationPermissionPolicy.current
                                .settingsDialogTitle(
                                    "Background Permission Needed"),
                            description: state.errorMessage ??
                                LocationPermissionPolicy.current
                                    .settingsDialogMessage(
                                        "To track your rides properly, please allow location access all the time in your device settings."),
                            bTitle: "Open App Settings",
                          );
                        },
                      );
                    }
                  },
                ),
              ],
              child: CustomScrollView(
                slivers: [
                  BlocBuilder<InstructorInfoBloc, InstructorInfoState>(
                      builder: (context, state) {
                    if (state.status == InstructorInfoStatus.loading) {
                      return SliverMainAxisGroup(
                        slivers: [
                          const SliverPadding(
                            padding: EdgeInsets.only(bottom: 16.0),
                            sliver: SliverToBoxAdapter(
                              child: Text(
                                'Hey, Instructor 👋',
                                style: TextStyle(
                                    fontSize: 26,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.black87),
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(vertical: 16.0),
                            sliver: SliverToBoxAdapter(
                              child: _buildProfileCompletion(
                                percentage: 100,
                                onTap: () {},
                              ),
                            ),
                          ),
                          const SliverToBoxAdapter(
                            child: TotalEarningsCard(
                              walletBalance: '0.00',
                              availableBalance: '\$0.00',
                              withdrawn: '\$0.00',
                              totalRides: '0',
                            ),
                          ),
                        ],
                      ).withSliverSkeleton(enabled: true);
                    }
                    if (state.status == InstructorInfoStatus.error) {
                      return SliverPadding(
                        padding: const EdgeInsets.symmetric(vertical: 40.0),
                        sliver: SliverToBoxAdapter(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(Icons.error_outline,
                                  size: 48, color: Colors.redAccent),
                              const SizedBox(height: 16),
                              Text(
                                state.errorResponse?.message ??
                                    'Failed to load profile',
                                style: const TextStyle(
                                    fontSize: 16, color: Colors.black87),
                              ),
                              const SizedBox(height: 16),
                              ElevatedButton(
                                onPressed: () {
                                  context
                                      .read<InstructorInfoBloc>()
                                      .add(InstructorInfoEvent.getInfo());
                                },
                                style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF4CAF50),
                                    foregroundColor: Colors.white),
                                child: const Text('Retry'),
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                    if (state.status == InstructorInfoStatus.success) {
                      // A live `/stripe-onboarding-status` result outranks the
                      // cached profile row, which lags behind Stripe until
                      // something reconciles it. Computed once and used for both
                      // the section gate and the card below, so they cannot
                      // disagree and leave a heading with nothing under it.
                      final needsBankSetup = shouldPromptBankSetup(
                        cachedPaymentIncomplete:
                            state.paymentStatus == PaymentInfoStatus.incomplete,
                        live: context
                            .watch<StripeOnboardingBloc>()
                            .state
                            .payoutReadiness,
                      );
                      if (needsBankSetup ||
                          state.licenseStatus == LicenseInfoStatus.incomplete ||
                          state.vehicleStatus == CarInfoStatus.incomplete) {
                        return SliverMainAxisGroup(slivers: [
                          SliverPadding(
                            padding: const EdgeInsets.only(bottom: 16.0),
                            sliver: SliverToBoxAdapter(
                              child: Text(
                                'Hey, ${state.userInfo?.fullName ?? "Instructor"} 👋',
                                style: const TextStyle(
                                    fontSize: 26,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.black87),
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(vertical: 8.0),
                            sliver: SliverToBoxAdapter(
                              child: _buildProfileCompletion(
                                percentage: state.profileCompletePercentage,
                                onTap: () =>
                                    context.push(PagesName.profilePage.path),
                              ),
                            ),
                          ),
                          if (needsBankSetup)
                            BlocConsumer<StripeOnboardingBloc,
                                StripeOnboardingState>(
                              // The `update` -> push-verify-page case is
                              // handled once in MainPage, above every branch.
                              listener: (context, state) {
                                if (state.status ==
                                    StripeOnboardingStatus.error) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(state
                                              .errorResponse?.message ??
                                          "Failed to initiate bank onboarding. Please try again."),
                                      backgroundColor: Colors.red,
                                    ),
                                  );
                                }
                              },
                              builder: (context, state) {
                                return SliverPadding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8.0),
                                  sliver: SliverToBoxAdapter(
                                    child: DashboardCardSection(
                                      title: 'Add A Bank To Get Paid',
                                      description:
                                          'Secure Your Earnings By Linking Your Bank Account.',
                                      buttonText: 'Add Your Bank',
                                      buttonColor: const Color(0xFF2196F3),
                                      imageAsset: 'assets/bank_logo.png',
                                      isLoading: state.status ==
                                          StripeOnboardingStatus.loading,
                                      onPressed: () {
                                        context
                                            .read<StripeOnboardingBloc>()
                                            .add(StripeOnboardingEvent
                                                .onboardStripe());
                                      },
                                    ),
                                  ),
                                );
                              },
                            ),
                          if (state.vehicleStatus == CarInfoStatus.incomplete)
                            SliverPadding(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 8.0),
                              sliver: SliverToBoxAdapter(
                                child: DashboardCardSection(
                                  title: 'Add Your Car To Get Rolling',
                                  description:
                                      'Start Receiving Ride Requests By Adding Your Vehicle Details.',
                                  buttonText: 'Add Your Car',
                                  buttonColor: const Color(0xFF4CAF50),
                                  imageAsset: 'assets/car_logo.png',
                                  onPressed: () {
                                    final String yearString =
                                        state.vehicleInfo?.year == null
                                            ? ""
                                            : "${state.vehicleInfo!.year}"
                                                .trim();

                                    final int? yearInt =
                                        int.tryParse(yearString);

                                    final vehicleRequest =
                                        VehicleRequestResponse(
                                      brand: state.vehicleInfo?.brand,
                                      model: state.vehicleInfo?.model,
                                      year:
                                          yearInt, // Always a String for backend compatibility
                                      color: state.vehicleInfo?.color,
                                      licensePlate:
                                          state.vehicleInfo?.licensePlate,
                                      registrationDocUrl:
                                          state.vehicleInfo?.registrationDocUrl,
                                      insuranceDocUrl:
                                          state.vehicleInfo?.insuranceDocUrl,
                                      vehicleImageUrl:
                                          state.vehicleInfo?.vehicleImageUrl,
                                    );

                                    // Navigate with go_router, passing the vehicleRequest as extra
                                    context.go(
                                      "${PagesName.dashboardPage.path}/${PagesName.addVehiclePage.path}",
                                      extra: vehicleRequest,
                                    );
                                  },
                                ),
                              ),
                            ),
                          if (state.licenseStatus ==
                              LicenseInfoStatus.incomplete)
                            SliverPadding(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 8.0),
                              sliver: SliverToBoxAdapter(
                                child: DashboardCardSection(
                                  title: 'Add Your License Data',
                                  description:
                                      'Verify Your Skills With Your Driving License & Tax Docs.',
                                  buttonText: 'Add Your License',
                                  buttonColor: const Color(0xFF2196F3),
                                  imageAsset: 'assets/driving_license_logo.png',
                                  onPressed: () {
                                    context.go(
                                      "${PagesName.dashboardPage.path}/${PagesName.addLicensePage.path}",
                                      extra: state.instructorInfo,
                                    );
                                  },
                                ),
                              ),
                            ),
                        ]);
                      }
                      return SliverMainAxisGroup(
                        slivers: [
                          if (state.profileCompletePercentage != 100)
                            SliverPadding(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 16.0),
                              sliver: SliverToBoxAdapter(
                                child: _buildProfileCompletion(
                                  percentage: state.profileCompletePercentage,
                                  onTap: () =>
                                      context.push(PagesName.profilePage.path),
                                ),
                              ),
                            ),
                          SliverToBoxAdapter(
                            child: BlocBuilder<EarningsSummaryBloc,
                                EarningsSummaryState>(
                              builder: (context, summaryState) {
                                return Skeletonizer(
                                  enabled: summaryState.status ==
                                      EarningsSummaryStatus.loading,
                                  child: TotalEarningsCard(
                                    // All three are integer cents on the wire
                                    // (BUSINESS_LOGIC.md §10) — they were being
                                    // rendered raw, showing $266.67 as "26667".
                                    walletBalance: Money.amount(
                                        state.instructorInfo?.walletBalance),
                                    availableBalance: Money.format(summaryState
                                        .earningsSummary?.availableBalance),
                                    withdrawn: Money.format(summaryState
                                        .earningsSummary?.withdrawn),
                                    totalRides:
                                        '${summaryState.earningsSummary?.totalCompletedRides ?? "0"}',
                                  ),
                                );
                              },
                            ),
                          ),
                          BlocConsumer<InstructorRideBloc, InstructorRideState>(
                              listener: (context, state) {
                            if (state.status == InstructorRideStatus.success &&
                                state.currentRide != null) {
                              _startTraceService();
                            }
                            if (state.status ==
                                    InstructorRideStatus.stopSuccess ||
                                state.status == InstructorRideStatus.error) {
                              _stopTraceService();
                            }
                            if (state.status == InstructorRideStatus.error) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(state.errorResponse?.message ??
                                      "Failed to start ride. Please try again."),
                                  backgroundColor: Colors.red,
                                ),
                              );
                            }
                          }, builder: (context, state) {
                            if (state.status == InstructorRideStatus.success) {
                              return SliverMainAxisGroup(slivers: [
                                SliverPadding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 16),
                                  sliver: SliverToBoxAdapter(
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(6),
                                          decoration: BoxDecoration(
                                            color: Colors.blue.withOpacity(0.1),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: const Icon(
                                            Icons.directions_car_rounded,
                                            size: 20,
                                            color: Colors.blue,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Text(
                                          "Your Active Ride",
                                          style: sansMedium24(
                                            color: Colors.black87,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                SliverToBoxAdapter(
                                  child: ActiveRideCard(
                                    onTap: () {
                                      context.push(
                                        "${PagesName.dashboardPage.path}/${PagesName.directionMapPage.path}",
                                        extra: state.currentRide,
                                      );
                                    },
                                    onStop: () async {
                                      try {
                                        // Get current location
                                        final position =
                                            await Geolocator.getCurrentPosition(
                                          desiredAccuracy:
                                              LocationAccuracy.high,
                                        );

                                        if (context.mounted) {
                                          context
                                              .read<InstructorRideBloc>()
                                              .add(
                                                InstructorRideEvent.stop(
                                                  rideId: state.currentRide?.id,
                                                  lat: position.latitude,
                                                  lot: position.longitude,
                                                ),
                                              );
                                        }
                                      } catch (e) {
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                  'Failed to get current location: $e'),
                                              backgroundColor: Colors.red,
                                            ),
                                          );
                                        }
                                      }
                                    },
                                    status: state.currentRide?.status ?? "",
                                    totalHours:
                                        state.currentRide?.totalHours ?? 0,
                                    // Cents, and the ride session's own
                                    // snapshot — not the dashboard's global
                                    // rate (§8.10). ActiveRideCard formats it.
                                    hourlyRate: state.currentRide?.hourlyRate,
                                    totalDistance:
                                        state.currentRide?.totalDistance ?? 0,
                                  ),
                                )
                              ]);
                            }
                            return SliverToBoxAdapter();
                          }),
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 16),
                            sliver: SliverToBoxAdapter(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: Colors.blue.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Icon(
                                      Icons.directions_car_rounded,
                                      size: 20,
                                      color: Colors.blue,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    'Your Upcoming Rides',
                                    style: sansMedium24(
                                      color: Colors.black87,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          BlocBuilder<UpcomingRideBloc, UpcomingRideState>(
                            builder: (context, state) {
                              if (state.status == UpcomingRideStatus.loading) {
                                return SliverList.separated(
                                  itemCount: 2,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 16),
                                  itemBuilder: (context, index) {
                                    return UpcomingRideCard(
                                      onTap: () {},
                                      name: "Loading Name",
                                      rating: 5.0,
                                      time: "12:00 PM",
                                      pickupLocation:
                                          "Loading Address Long Long Long",
                                      testCenterName: "Loading Test Center",
                                      testCenterAddress: "Loading Address Long",
                                      roundTripKm: 40.0,
                                      type: "Driving Test",
                                      phoneNumber: "1234567890",
                                      transfer: () {},
                                      start: () {},
                                    );
                                  },
                                ).withSliverSkeleton(enabled: true);
                              }

                              if (state.status == UpcomingRideStatus.error) {
                                return SliverPadding(
                                  padding: EdgeInsets.symmetric(vertical: 24.0),
                                  sliver: SliverToBoxAdapter(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(state.errorResponse?.message ??
                                            'Something went wrong'),
                                        const SizedBox(height: 12),
                                        ElevatedButton(
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: LightModeColor
                                                .buttonBackground.color,
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                          ),
                                          onPressed: () {
                                            context
                                                .read<UpcomingRideBloc>()
                                                .add(UpcomingRideEvent
                                                    .refreshData());
                                          },
                                          child: Text(
                                            'Retry',
                                            style: sansDevanagariRegular14(
                                                color: Colors.white),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }

                              if (state.status == UpcomingRideStatus.success) {
                                final rides = state.rides;
                                return SliverList.separated(
                                  itemCount: rides?.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 16),
                                  itemBuilder: (context, index) {
                                    final ride = rides![index];
                                    // watch, so the gates re-evaluate when the
                                    // config lands after its background fetch.
                                    final pricingConfig = context
                                        .watch<PricingConfigBloc>()
                                        .state
                                        .config;
                                    return UpcomingRideCard(
                                      onTap: () {
                                        context.push(
                                          "${PagesName.dashboardPage.path}/${PagesName.upcomingRideMapPage.path}",
                                          extra: ride,
                                        );
                                      },
                                      name: ride.fullName ?? "",
                                      rating: 4.8,
                                      time: BookingTime.dayMonthTime(
                                          ride.testDate, ride.timezone),
                                      // Shape B has no pickup leg at all (§2);
                                      // an empty address is not a blank row.
                                      meetAtCentre: ride.isMeetAtCentre,
                                      roundTripKm: ride.roundTripDistanceKm,
                                      pickupLocation: ride.pickupAddress ?? "",
                                      testCenterName: ride.testCenterName ?? "",
                                      testCenterAddress:
                                          ride.testCenterAddress ?? "",
                                      type: ride.testType ?? "",
                                      phoneNumber: ride.phoneNumber ?? "",
                                      // Timing gates come from the server
                                      // (`/v1/pricing-config`), never hardcoded.
                                      canStart: RideWindows.canStart(
                                        testDate: ride.testDate,
                                        startWindowHours:
                                            pricingConfig.rideStartWindowHours,
                                      ),
                                      canTransfer: RideWindows.canTransfer(
                                        testDate: ride.testDate,
                                        transferCutoffHours: pricingConfig
                                            .rideTransferCutoffHours,
                                      ),
                                      transfer: () {
                                        final upcomingBloc =
                                            context.read<UpcomingRideBloc>();
                                        showDialog(
                                            context: context,
                                            barrierDismissible: false,
                                            builder: (BuildContext context) {
                                              return BlocProvider.value(
                                                value: upcomingBloc,
                                                child: BlocListener<
                                                    UpcomingRideBloc,
                                                    UpcomingRideState>(
                                                  listener:
                                                      (context, upcomingState) {
                                                    if (upcomingState.status ==
                                                        UpcomingRideStatus
                                                            .update) {
                                                      _reasonController.clear();
                                                      Navigator.of(context)
                                                          .pop();
                                                      context
                                                          .read<
                                                              AvailableRideBloc>()
                                                          .add(AvailableRideEvent
                                                              .refreshData());
                                                      context
                                                          .read<
                                                              UpcomingRideBloc>()
                                                          .add(UpcomingRideEvent
                                                              .refreshData());
                                                    } else if (upcomingState
                                                            .status ==
                                                        UpcomingRideStatus
                                                            .error) {
                                                      Navigator.of(context)
                                                          .pop();
                                                      ScaffoldMessenger.of(
                                                              context)
                                                          .showSnackBar(
                                                        SnackBar(
                                                          content: Text(upcomingState
                                                                  .errorResponse
                                                                  ?.message ??
                                                              "Failed to transfer ride."),
                                                          backgroundColor:
                                                              Colors.red,
                                                        ),
                                                      );
                                                    }
                                                  },
                                                  child: TransferDialog(
                                                    reason: _reasonController,
                                                    submit: () {
                                                      upcomingBloc.add(
                                                          UpcomingRideEvent.transfer(
                                                              id: ride.id,
                                                              reason:
                                                                  _reasonController
                                                                      .text));
                                                    },
                                                    cancel: () {
                                                      Navigator.pop(
                                                          context, false);
                                                    },
                                                  ),
                                                ),
                                              );
                                            });
                                      },
                                      start: () async {
                                        var hasBg =
                                            await _locationRequestService
                                                .hasBackgroundPermission();
                                        if (context.mounted) {
                                          if (hasBg == false) {
                                            showDialog(
                                              context: context,
                                              builder: (BuildContext dContext) {
                                                return OpenSettingDialog(
                                                  open: () async {
                                                    try {
                                                      // Show a loading indicator or any UI feedback while waiting for the background permission request.
                                                      // You can replace this with any custom loading UI if desired.

                                                      // Await the background permission request
                                                      final granted = await LocationDisclosurePage
                                                              .ensureAccepted(
                                                                  context) &&
                                                          await _locationRequestService
                                                              .requestBackgroundPermission();

                                                      if (granted) {
                                                        // If permission granted, close only the dialog (not the entire screen)
                                                        if (dContext.mounted &&
                                                            Navigator.canPop(
                                                                dContext)) {
                                                          Navigator.of(dContext)
                                                              .pop(false);
                                                        }
                                                      } else {
                                                        // If permission not granted, open settings for user to enable it manually
                                                        if (dContext.mounted &&
                                                            Navigator.canPop(
                                                                dContext)) {
                                                          Navigator.of(dContext)
                                                              .pop(false);
                                                        }
                                                        if (dContext.mounted) {
                                                          await openAppSettings();
                                                        }
                                                      }
                                                    } catch (e) {
                                                      // In case of an exception (e.g., network error), open the settings
                                                      if (dContext.mounted) {
                                                        Navigator.of(dContext)
                                                            .pop(false);
                                                        await openAppSettings();
                                                      }
                                                    }
                                                  },
                                                  cancel: () {
                                                    // Close only the dialog, not the home screen
                                                    Navigator.of(dContext)
                                                        .pop(false);
                                                  },
                                                  title: LocationPermissionPolicy
                                                      .current
                                                      .settingsDialogTitle(
                                                          "Background Location Permission Needed"),
                                                  description: LocationPermissionPolicy
                                                      .current
                                                      .settingsDialogMessage(
                                                          state.errorResponse
                                                                  ?.message ??
                                                              ""),
                                                  bTitle: "Settings",
                                                );
                                              },
                                            );
                                          } else {
                                            context.read<LocationBloc>().add(
                                                LocationEvent
                                                    .checkLocationAccess(
                                                        isRideRequest: true,
                                                        rideId: ride.id,
                                                        booking: ride));
                                          }
                                        }
                                      },
                                    );
                                  },
                                );
                              }
                              return SliverPadding(
                                padding: EdgeInsets.symmetric(vertical: 24.0),
                                sliver: SliverToBoxAdapter(
                                  child: Center(
                                      child: Text(
                                          'No Upcoming rides available.',
                                          style: sansDevanagariBold20(
                                              color: Theme.of(context)
                                                  .primaryColorDark))),
                                ),
                              );
                            },
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 16),
                            sliver: SliverToBoxAdapter(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: Colors.blue.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Icon(
                                      Icons.history,
                                      size: 20,
                                      color: Colors.blue,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    'Your Ride History',
                                    style: sansMedium24(
                                      color: Colors.black87,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          BlocBuilder<CompleteRideBloc, CompleteRideState>(
                            builder: (context, state) {
                              final rides = state.rides;

                              if (state.status == CompleteRideStatus.loading &&
                                  (rides == null || rides.isEmpty)) {
                                return SliverList.separated(
                                  itemCount: 2,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 16),
                                  itemBuilder: (context, index) {
                                    return RideHistoryCard(
                                      name: "Loading Name",
                                      rating: 5.0,
                                      time: "12:00 PM",
                                      pickupLocation:
                                          "Loading Address Long Long Long",
                                      testCenterName: "Loading Test Center",
                                      testCenterAddress:
                                          "Loading Address Long Long",
                                      type: "Driving Test",
                                      phoneNumber: "1234567890",
                                      pay: const InstructorPay(
                                        totalCents: 14400,
                                        baseCents: 12000,
                                        transportationHours: 0.6,
                                        transportationCents: 2400,
                                        hourlyRateCents: 4000,
                                      ),
                                      transfer: () {},
                                      start: () {},
                                    );
                                  },
                                ).withSliverSkeleton(enabled: true);
                              }

                              if (state.status == CompleteRideStatus.error) {
                                return SliverPadding(
                                  padding: EdgeInsets.symmetric(vertical: 24.0),
                                  sliver: SliverToBoxAdapter(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(state.errorResponse?.message ??
                                            'Something went wrong'),
                                        const SizedBox(height: 12),
                                        ElevatedButton(
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: LightModeColor
                                                .buttonBackground.color,
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                          ),
                                          onPressed: () {
                                            context
                                                .read<CompleteRideBloc>()
                                                .add(CompleteRideEvent
                                                    .refreshData());
                                          },
                                          child: Text(
                                            'Retry',
                                            style: sansDevanagariRegular14(
                                                color: Colors.white),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }

                              if (state.status == CompleteRideStatus.success &&
                                  (rides?.isNotEmpty == true)) {
                                return SliverList.separated(
                                  itemCount: rides?.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 16),
                                  itemBuilder: (context, index) {
                                    final ride = rides![index];
                                    return RideHistoryCard(
                                      name: ride.customerName ?? "",
                                      rating: 4.8,
                                      time:
                                          ride.dateTime?.toDayMonthTime() ?? "",
                                      // /rides/completed has no
                                      // `meet_at_center`, so this reads the
                                      // server's own sentinel: the query
                                      // selects COALESCE(pickup_address,
                                      // 'Meet at center').
                                      meetAtCentre: (ride.pickupLocation ?? "")
                                              .trim()
                                              .toLowerCase() ==
                                          'meet at center',
                                      pickupLocation: ride.pickupLocation ?? "",
                                      testCenterName: ride.testCenterName ?? "",
                                      // `dropoffLocation` IS the test centre —
                                      // there is no drop-off column (§3).
                                      testCenterAddress:
                                          ride.dropoffLocation ?? "",
                                      type: ride.testType ?? "",
                                      phoneNumber: "",
                                      // Base + driving, frozen at accept and
                                      // correct on arrival. The old
                                      // totalHours x live-rate preview is
                                      // gone: it now misses the flat base
                                      // entirely, and the payout cron no
                                      // longer gates the figure.
                                      pay: InstructorPay.fromCompletedRide(
                                          ride),
                                      transfer: () {},
                                      start: () {},
                                    );
                                  },
                                );
                              }

                              return SliverPadding(
                                padding: EdgeInsets.symmetric(vertical: 24.0),
                                sliver: SliverToBoxAdapter(
                                  child: Center(
                                      child: Text(
                                    'No rides has been completed yet.',
                                    style: sansDevanagariBold20(
                                        color:
                                            Theme.of(context).primaryColorDark),
                                  )),
                                ),
                              );
                            },
                          ),
                        ],
                      );
                    }
                    return SliverToBoxAdapter();
                  }),
                ],
                // child: _withRideView(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEarningsStat(String title, String value, IconData icon) {
    return Column(
      children: [
        Icon(icon, size: 24, color: Colors.grey.shade400),
        const SizedBox(height: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: Colors.grey.shade500,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: Colors.black87,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  AppBar _buildAppBar(BuildContext context) {
    return AppBar(
      leading: Navigator.canPop(context)
          ? IconButton(
              icon: const Icon(Icons.arrow_back_ios_new, color: Colors.black87),
              onPressed: () => Navigator.of(context).pop(),
            )
          : null,
      title: Image.asset("assets/eclan_color_logo.png", height: 32),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 16.0),
          child: GestureDetector(
            onTap: () => context.push(PagesName.profilePage.path),
            child: BlocBuilder<InstructorInfoBloc, InstructorInfoState>(
              builder: (context, state) {
                return Skeletonizer(
                  enabled: state.status == InstructorInfoStatus.loading,
                  child: CircleAvatar(
                    radius: 24,
                    backgroundColor: Colors.grey[200],
                    child: ClipOval(
                      child: (state.userInfo?.photoUrl?.isNotEmpty ?? false)
                          ? CachedNetworkImage(
                              imageUrl: state.userInfo!.photoUrl!,
                              width: 48,
                              height: 48,
                              fit: BoxFit.cover,
                              placeholder: (context, url) =>
                                  const CircularProgressIndicator(
                                      strokeWidth: 2),
                              errorWidget: (context, url, error) => Icon(
                                  Icons.person,
                                  color: Theme.of(context).primaryColorDark,
                                  size: 24),
                            )
                          : Icon(Icons.person,
                              color: Theme.of(context).primaryColorDark,
                              size: 24),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProfileCompletion({
    required int percentage,
    required VoidCallback onTap,
  }) {
    final progress = (percentage.clamp(0, 100)) / 100;

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.grey.shade200),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.02),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF4CAF50).withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.person_outline,
                    color: Color(0xFF4CAF50),
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Profile Completion',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        SizedBox(
                          width: 100,
                          height: 6,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              value: progress,
                              backgroundColor: Colors.grey.shade200,
                              valueColor: const AlwaysStoppedAnimation<Color>(
                                  Color(0xFF4CAF50)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '$percentage%',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF4CAF50),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
            Icon(
              Icons.chevron_right,
              color: Colors.grey.shade400,
              size: 24,
            ),
          ],
        ),
      ),
    );
  }
}
