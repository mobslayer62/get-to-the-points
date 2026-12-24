
import 'dart:async';
import 'api_service.dart';
import 'equip_cards_page.dart';
import 'gps_distance.dart';
import 'home_page.dart';
import 'login_page.dart';
import 'party_page.dart';
import 'tutorial.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geolocator_android/geolocator_android.dart';
import 'package:pedometer/pedometer.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Stay logged in between launches (the token is saved on the phone).
  await ApiService.restoreLogin();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Get to the Points',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.green),
        useMaterial3: true,
      ),
      // The tutorial draws on top of every screen
      builder: (context, child) => Stack(
        children: [
          if (child != null) child,
          const TutorialOverlay(),
        ],
      ),
      // A saved login goes straight to the main menu. If the server no
      // longer accepts it, the first request sends the player to log in.
      home: ApiService.isLoggedIn ? const MainMenuPage() : const LoginPage(),
    );
  }
}

class LocationPage extends StatefulWidget {
  const LocationPage({super.key});

  @override
  State<LocationPage> createState() => _LocationPageState();
}

class _LocationPageState extends State<LocationPage> {
  Timer? displayTimer;
  Timer? gpsWatchdogTimer;

  int elapsedSeconds = 0;

  // GPS variables
  StreamSubscription<Position>? positionStream;
  LocationSettings? gpsStreamSettings;
  Timer? gpsRetryTimer;

  // Filters out GPS wobble (same rules as the server, see gps_distance.dart).
  DistanceFilter distanceFilter = DistanceFilter();
  double totalDistance = 0;

  // Raw GPS points for this run, sent to the server, which measures the
  // official distance from them: [lat, lng, accuracy, seconds, steps].
  List<List<num>> track = [];

  // GPS debugging variables
  int gpsUpdateCount = 0;
  String gpsDebugMessage = 'GPS not started';

  // Step counter variables
  StreamSubscription<StepCount>? stepStream;

  int totalSteps = 0;
  int stepBaseline = 0;

  bool stepCounterAvailable = false;
  String stepMessage = 'Step counter not started';

  // Running session variables
  DateTime? runStartTime;

  bool isTracking = false;

  String statusMessage = 'Ready to run';

  // ----- Backend submission -----
  // Player's point balance from the server
  int? totalPoints;

  // A finished run that has not been accepted by the server yet.
  // The session id is kept so retrying never awards points twice.
  String? pendingSessionId;
  double pendingDistance = 0;
  List<List<num>> pendingTrack = [];
  int pendingSteps = 0;
  int pendingDuration = 0;

  bool isSubmitting = false;
  String? submitError;
  Map<String, dynamic>? lastResult;

  // Cards equipped for this run (locked in by the server when it starts).
  List<dynamic>? equippedCards;

  // Id sent to start-session; reused when the run is saved.
  String? activeSessionId;

  int maxCardSlots = 4;

  // The player's party and the bonus rules (see parties.py). The server
  // locks the party in when the run starts, like the cards.
  Map<String, dynamic>? social;

  // ----- Tutorial -----
  final TutorialController tutorial = TutorialController.instance;
  late int seenBonusToken;

  @override
  void initState() {
    super.initState();
    loadStats();
    loadEquippedCards();
    loadParty();
    seenBonusToken = tutorial.runBonusToken;
    tutorial.addListener(onTutorialChanged);
    tutorial.report('open_run');
  }

  /// Shows the tutorial's one-time run bonus in the reward card.
  void onTutorialChanged() {
    if (!mounted || tutorial.runBonusToken == seenBonusToken) return;
    seenBonusToken = tutorial.runBonusToken;
    final bonus = tutorial.runBonus;
    if (bonus == null) return;
    setState(() {
      final awarded = bonus['awarded'] as int? ?? 0;
      if (bonus['skipped'] == true || lastResult == null) {
        lastResult = {
          'tutorial_only': true,
          'points_earned': awarded,
          'tutorial_bonus': awarded,
          'tutorial_bonus_failed': bonus['failed'] == true,
        };
      } else {
        lastResult = {
          ...lastResult!,
          'tutorial_bonus': awarded,
          'tutorial_bonus_failed': bonus['failed'] == true,
        };
      }
      final total = bonus['total_points'] as int?;
      if (total != null) totalPoints = total;
    });
    scrollToResult();
  }

  final GlobalKey resultKey = GlobalKey();

  void scrollToResult() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = resultKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            duration: const Duration(milliseconds: 300));
      }
    });
  }

  Future<void> loadEquippedCards() async {
    try {
      final loadout = await ApiService.getEquippedCards();
      if (!mounted) return;
      setState(() {
        equippedCards = loadout['cards'] as List<dynamic>;
        maxCardSlots = loadout['max_slots'] as int? ?? 4;
      });
    } on ApiException {
      // Not critical for running; leave the loadout unknown.
    }
  }

  Future<void> openEquipCards() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const EquipCardsPage()),
    );
    if (!mounted) return;
    await loadEquippedCards();
    tutorial.report('run_returned');
  }

  Future<void> loadParty() async {
    try {
      final data = await ApiService.getSocial();
      if (mounted) setState(() => social = data);
    } on ApiException {
      // Not critical for running; the party row just stays hidden.
    }
  }

  Future<void> openParty() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const PartyPage()),
    );
    if (mounted) await loadParty();
  }

  Future<void> loadStats() async {
    try {
      final stats = await ApiService.getStats();
      if (!mounted) return;
      setState(() => totalPoints = stats['total_points'] as int?);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 401) {
        goToLogin();
      } else {
        setState(() => submitError = e.message);
      }
    }
  }

  Future<void> submitRun() async {
    final sessionId = pendingSessionId;
    if (sessionId == null) return;

    setState(() {
      isSubmitting = true;
      submitError = null;
      statusMessage = 'Saving your run...';
    });

    try {
      final result = await ApiService.finishSession(
        sessionId: sessionId,
        distanceMeters: pendingDistance,
        track: pendingTrack,
        steps: pendingSteps,
        durationSeconds: pendingDuration,
      );
      if (!mounted) return;
      setState(() {
        lastResult = result;
        totalPoints = result['total_points'] as int?;
        pendingSessionId = null;
        statusMessage = 'Run saved!';
      });
      scrollToResult();
      tutorial.report('run_saved');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.statusCode == 400) {
          // The server rejected this run; retrying won't help.
          pendingSessionId = null;
          ApiService.cancelSession(sessionId);
          submitError = 'Run not accepted: ${e.message}';
        } else {
          // Network/server problem: keep the run so it can be retried.
          submitError = e.message;
        }
        statusMessage = 'Run not saved';
      });
      tutorial.report('run_failed');
    } finally {
      if (mounted) setState(() => isSubmitting = false);
    }
  }

  void discardPendingRun() {
    final sessionId = pendingSessionId;
    if (sessionId != null) ApiService.cancelSession(sessionId);
    setState(() {
      pendingSessionId = null;
      submitError = null;
      statusMessage = 'Ready to run';
    });
  }

  void goToLogin() => goToLoginScreen(context);

  // Start step counter
  Future<bool> startStepCounter() async {
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final permission =
            await Permission.activityRecognition.request();

        if (!permission.isGranted) {
          stepMessage = 'Step permission denied';
          return false;
        }
      }

      final Stream<StepCount> stream = Pedometer.stepCountStream;

      final completer = Completer<int>();

      await stepStream?.cancel();

      stepStream = stream.listen(
        (StepCount event) {
          if (!completer.isCompleted) {
            stepBaseline = event.steps;
            totalSteps = 0;

            completer.complete(event.steps);
          } else if (isTracking) {
            final difference = event.steps - stepBaseline;

            totalSteps = difference > 0 ? difference : 0;
          }

          if (mounted) {
            setState(() {
              stepCounterAvailable = true;
            });
          }
        },
        onError: (error) {
          stepMessage = 'Step sensor error: $error';

          if (!completer.isCompleted) {
            completer.completeError(error);
          }

          if (mounted) {
            setState(() {
              stepCounterAvailable = false;
            });
          }
        },
      );

      await completer.future.timeout(
        const Duration(seconds: 10),
      );

      stepMessage = 'Step counter active';

      return true;
    } catch (e) {
      await stepStream?.cancel();
      stepStream = null;

      stepMessage = 'Step counter unavailable: $e';

      return false;
    }
  }

  // Start GPS tracking
  Future<void> startTracking() async {
    gpsWatchdogTimer?.cancel();
    gpsWatchdogTimer = null;

    setState(() {
      lastResult = null;
      submitError = null;
      statusMessage = 'Preparing tracking...';
      gpsUpdateCount = 0;
      totalDistance = 0;
      gpsDebugMessage = 'Waiting for GPS updates...';
    });

    try {
      // Check location services
      bool serviceEnabled =
          await Geolocator.isLocationServiceEnabled();

      if (!serviceEnabled) {
        throw Exception('Please enable GPS.');
      }

      // Check location permission
      LocationPermission permission =
          await Geolocator.checkPermission();

      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        throw Exception('Location permission denied.');
      }

      // Android 13+: allow the "tracking" notification. It belongs to the
      // service that keeps GPS running with the screen off. If the player
      // says no, the run still works; the notification is just hidden.
      if (defaultTargetPlatform == TargetPlatform.android) {
        await Permission.notification.request();
      }

      // Tell the server the run is starting. This locks in the equipped
      // cards; the same id is used when the run is saved.
      if (mounted) {
        setState(() => statusMessage = 'Locking in your cards...');
      }
      final sessionId = const Uuid().v4();
      try {
        await ApiService.startSession(sessionId);
      } on ApiException catch (e) {
        if (e.statusCode == 401) {
          goToLogin();
          return;
        }
        throw Exception('Could not start the run: ${e.message}');
      }
      activeSessionId = sessionId;

      // Start step counter
      bool stepAvailable = false;

      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        stepAvailable = await startStepCounter();
      } else {
        stepMessage = 'Step counter requires a mobile device';
      }

      // Configure GPS settings.
      // initialSettings: one position to start from; give up after 30 s.
      // gpsStreamSettings: the whole run. On Android it runs as a foreground
      // service (with a notification), so GPS and the step counter keep
      // working while the screen is off. No time limit: a short GPS
      // dropout (indoors, a tunnel) must not end the run.
      final LocationSettings initialSettings;

      if (defaultTargetPlatform == TargetPlatform.android) {
        initialSettings = AndroidSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 0,
          forceLocationManager: true,
          timeLimit: const Duration(seconds: 30),
        );
        gpsStreamSettings = AndroidSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 0,
          intervalDuration: const Duration(seconds: 3),

          // Use Android's traditional LocationManager
          forceLocationManager: true,

          foregroundNotificationConfig: const ForegroundNotificationConfig(
            notificationTitle: 'Get To The Points',
            notificationText: 'Tracking your distance. Tap to open the app.',
            notificationChannelName: 'Run tracking',
            notificationIcon: AndroidResource(
              name: 'ic_stat_tracking',
              defType: 'drawable',
            ),
            color: Color(0xFF1F7A4D),
            // Keep the CPU awake so GPS and step updates keep arriving.
            enableWakeLock: true,
            setOngoing: true,
          ),
        );
      } else {
        initialSettings = const LocationSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 0,
          timeLimit: Duration(seconds: 30),
        );
        gpsStreamSettings = const LocationSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 0,
        );
      }

      // Get initial GPS position
      if (mounted) {
        setState(() {
          statusMessage = 'Getting initial GPS position...';
          gpsDebugMessage = 'Acquiring GPS position...';
        });
      }

      Position initialPosition =
          await Geolocator.getCurrentPosition(
        locationSettings: initialSettings,
      );

      // Reset session values
      totalDistance = 0;
      totalSteps = 0;
      distanceFilter = DistanceFilter();
      track = [];

      runStartTime = DateTime.now();
      recordPoint(initialPosition, stepAvailable);
      tutorial.report('run_started');

      setState(() {
        isTracking = true;
        elapsedSeconds = 0;

        displayTimer?.cancel();

        displayTimer = Timer.periodic(
          const Duration(seconds: 1),
          (timer) {
            // Worked out from the start time, so it stays right even if
            // the phone paused this timer while the screen was off.
            final start = runStartTime;
            if (mounted && isTracking && start != null) {
              setState(() {
                elapsedSeconds = DateTime.now().difference(start).inSeconds;
              });
            }
          },
        );

        statusMessage = stepAvailable
            ? 'Tracking your run...'
            : 'GPS tracking active. Step counter unavailable.';

        gpsDebugMessage =
            'Initial GPS position acquired\n'
            'Accuracy: ${initialPosition.accuracy.toStringAsFixed(1)} m\n'
            'Preparing GPS listener...';
      });

      // Prepare GPS watchdog
      int waitSeconds = 0;

      setState(() {
        gpsDebugMessage =
            'GPS LISTENER ATTACHING\n'
            'Waiting for first location update...';
      });

      // Independent timer to monitor the GPS stream
      gpsWatchdogTimer = Timer.periodic(
        const Duration(seconds: 1),
        (timer) {
          if (!mounted ||
              !isTracking ||
              gpsUpdateCount > 0) {
            timer.cancel();
            gpsWatchdogTimer = null;
            return;
          }

          waitSeconds++;

          setState(() {
            gpsDebugMessage =
                'GPS LISTENER ATTACHED\n'
                'No location update received\n'
                'Waiting: $waitSeconds seconds';
          });
        },
      );

      // Listen to continuous GPS updates
      attachGpsStream(stepAvailable);
    } catch (e) {
      gpsWatchdogTimer?.cancel();
      gpsWatchdogTimer = null;

      await positionStream?.cancel();
      await stepStream?.cancel();

      positionStream = null;
      stepStream = null;

      // The server already knows this run as started: take that back.
      final sessionId = activeSessionId;
      activeSessionId = null;
      if (sessionId != null) ApiService.cancelSession(sessionId);

      if (mounted) {
        setState(() {
          isTracking = false;
          statusMessage = 'Error: $e';
          gpsDebugMessage = 'GPS FAILED:\n$e';
        });
      }
      tutorial.report('run_failed');
    }
  }

  /// Starts (or restarts) the GPS stream for the current run.
  void attachGpsStream(bool stepAvailable) {
    final settings = gpsStreamSettings;
    if (settings == null || !isTracking) return;
    positionStream?.cancel();
    positionStream = Geolocator.getPositionStream(
      locationSettings: settings,
    ).listen(
      (Position currentPosition) {
        // A location update has arrived
        gpsUpdateCount++;

        // Stop watchdog after first update
        gpsWatchdogTimer?.cancel();
        gpsWatchdogTimer = null;

        print(
          'GPS UPDATE: ${currentPosition.latitude}, '
          '${currentPosition.longitude}',
        );

        print(
          'GPS ACCURACY: ${currentPosition.accuracy} meters',
        );

        // Every reading is kept for the server, which filters them itself.
        recordPoint(currentPosition, stepAvailable);

        // Check GPS accuracy
        if (currentPosition.accuracy > DistanceFilter.maxAccuracy) {
          if (mounted) {
            setState(() {
              gpsDebugMessage =
                  'GPS SIGNAL WEAK\n'
                  'Accuracy: ${currentPosition.accuracy.toStringAsFixed(1)} m\n'
                  'Updates: $gpsUpdateCount\n'
                  'Reading rejected';
            });
          }

          return;
        }

        // Update phone display
        if (mounted) {
          setState(() {
            gpsDebugMessage =
                'GPS SIGNAL OK\n'
                'Accuracy: ${currentPosition.accuracy.toStringAsFixed(1)} m\n'
                'Updates: $gpsUpdateCount\n'
                'Distance: ${totalDistance.toStringAsFixed(1)} m';
          });
        }
      },
      onError: (error) {
        gpsWatchdogTimer?.cancel();
        gpsWatchdogTimer = null;

        // Don't end the run: GPS often drops out for a moment (indoors,
        // under a roof). Reconnect after a few seconds and keep going.
        if (mounted && isTracking) {
          setState(() {
            gpsDebugMessage =
                'GPS SIGNAL LOST\n$error\n'
                'Reconnecting...';
          });
          scheduleGpsRetry(stepAvailable);
        }
      },
      onDone: () {
        gpsWatchdogTimer?.cancel();
        gpsWatchdogTimer = null;

        // The stream ended by itself mid-run: reconnect.
        if (isTracking) scheduleGpsRetry(stepAvailable);

        if (mounted &&
            isTracking &&
            !gpsDebugMessage.startsWith('GPS SIGNAL LOST')) {
          setState(() {
            gpsDebugMessage =
                'GPS STREAM CLOSED\n'
                'Updates received: $gpsUpdateCount';
          });
        }
      },
    );
  }

  /// Reconnects the GPS stream in 5 seconds if the run is still going.
  void scheduleGpsRetry(bool stepAvailable) {
    gpsRetryTimer?.cancel();
    gpsRetryTimer = Timer(const Duration(seconds: 5), () {
      gpsRetryTimer = null;
      if (isTracking) attachGpsStream(stepAvailable);
    });
  }

  /// Saves one GPS reading to the track and updates the live distance.
  void recordPoint(Position position, bool stepAvailable) {
    final start = runStartTime;
    if (start == null) return;
    final seconds = DateTime.now().difference(start).inMilliseconds / 1000;
    final steps = stepAvailable ? totalSteps : -1;
    track.add([
      double.parse(position.latitude.toStringAsFixed(6)),
      double.parse(position.longitude.toStringAsFixed(6)),
      double.parse(position.accuracy.toStringAsFixed(1)),
      double.parse(seconds.toStringAsFixed(1)),
      steps,
    ]);
    totalDistance = distanceFilter.add(
      position.latitude,
      position.longitude,
      position.accuracy,
      seconds,
      steps,
    );
  }

  // Stop tracking
  Future<void> stopTracking({bool submit = true}) async {
    // Cancel watchdog
    gpsWatchdogTimer?.cancel();
    gpsWatchdogTimer = null;
    gpsRetryTimer?.cancel();
    gpsRetryTimer = null;

    await positionStream?.cancel();
    await stepStream?.cancel();

    positionStream = null;
    stepStream = null;

    displayTimer?.cancel();
    displayTimer = null;

    int duration = runStartTime == null
        ? 0
        : DateTime.now().difference(runStartTime!).inSeconds;

    setState(() {
      isTracking = false;
      statusMessage = 'Run completed!';

      gpsDebugMessage =
          'GPS tracking stopped\n'
          'Updates received: $gpsUpdateCount';
    });

    // Count the last few metres the smoothing hadn't caught up with yet.
    totalDistance = distanceFilter.finish();

    print('Distance: $totalDistance meters');
    print('Steps: $totalSteps');
    print('Duration: $duration seconds');

    if (!submit) return;

    // Keep the run (and its session id from start) until the server accepts it.
    final sessionId = activeSessionId;
    activeSessionId = null;
    if (sessionId == null) {
      tutorial.report('run_failed');
      return;
    }
    pendingSessionId = sessionId;
    pendingDistance = totalDistance;
    pendingTrack = track;
    pendingSteps = totalSteps;
    pendingDuration = duration;

    await submitRun();
  }

  /// Rows under the reward: distance points, one line per equipped card,
  /// the card total and the party bonus. Empty when there are no bonuses.
  List<Widget> _bonusBreakdown(Map<String, dynamic> result) {
    final cards = (result['card_bonuses'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>();
    final party = result['party'] as Map<String, dynamic>?;
    final mates = party?['mates'] as int? ?? 0;
    final waitingFor = party?['waiting_for'] as List<dynamic>? ?? const [];
    final pending = party?['pending_points'] as int? ?? 0;
    if (cards.isEmpty && mates == 0 && pending == 0) return [];

    Widget row(String label, String value, {bool bold = false}) {
      final style = TextStyle(
        fontWeight: bold ? FontWeight.bold : FontWeight.normal,
      );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(child: Text(label, style: style)),
            Text(value, style: style),
          ],
        ),
      );
    }

    return [
      const Divider(height: 20),
      row('Distance', '${result['base_points']}'),
      for (final c in cards)
        row(
          [c['name'], effectLabel(c)].whereType<String>().join(' · '),
          '+${c['bonus']}',
        ),
      if (cards.isNotEmpty) ...[
        const Divider(height: 12),
        row('Card bonus', '+${result['bonus_points']}', bold: true),
      ],
      if (mates > 0)
        row(
          'Party bonus · $mates ${mates == 1 ? 'mate' : 'mates'} '
          '(+${party!['percent']}%)',
          '+${party['bonus']}',
          bold: true,
        ),
      if (pending > 0)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'Still out: ${waitingFor.join(', ')}. You get up to +$pending '
            'more party bonus when they finish.',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13),
          ),
        ),
    ];
  }

  // Distance in kilometers
  String get distanceInKm {
    return (totalDistance / 1000).toStringAsFixed(2);
  }

  // Running timer
  String get elapsedTime {
    if (runStartTime == null) {
      return '00:00';
    }

    final minutes = elapsedSeconds ~/ 60;
    final seconds = elapsedSeconds % 60;

    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    tutorial.removeListener(onTutorialChanged);
    displayTimer?.cancel();
    gpsWatchdogTimer?.cancel();
    gpsRetryTimer?.cancel();
    positionStream?.cancel();
    stepStream?.cancel();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Leaving this screen mid-run (or with an unsaved run) would lose it.
    final canLeave = !isTracking && !isSubmitting && pendingSessionId == null;

    return PopScope(
      canPop: canLeave,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Stop the run, or save or discard it, before leaving.'),
            ),
          );
        }
      },
      child: Scaffold(
      appBar: AppBar(
        title: const Text('Distance Tracking'),
        centerTitle: true,
      ),

      // Start / Stop stays visible above the phone's navigation bar
      // (disabled while a finished run is waiting to be saved)
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
          child: TutorialTarget(
            id: 'run_start_button',
            child: SizedBox(
              height: 56,
              child: FilledButton.icon(
                onPressed: isSubmitting || (!isTracking && pendingSessionId != null)
                    ? null
                    : isTracking
                        ? stopTracking
                        : startTracking,
                style: FilledButton.styleFrom(
                  backgroundColor: isTracking ? Colors.red : null,
                ),
                icon: Icon(isTracking ? Icons.stop : Icons.play_arrow),
                label: Text(
                  isTracking ? 'Stop Tracking' : 'Start Tracking',
                  style: const TextStyle(fontSize: 18),
                ),
              ),
            ),
          ),
        ),
      ),

      body: SafeArea(
        top: false,
        bottom: false,
        child: Center(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(24),

            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Point balance
                Chip(
                  avatar: const Icon(Icons.stars, color: Colors.amber),
                  label: Text(
                    totalPoints == null ? 'Points: ...' : 'Points: $totalPoints',
                    style: const TextStyle(fontSize: 18),
                  ),
                ),

                const SizedBox(height: 10),

                // Equipped support cards (can only change between runs)
                buildCardSlots(context),

                const SizedBox(height: 12),

                buildPartyRow(context),

                const SizedBox(height: 20),

                Image.asset('assets/logo/app_icon.png', height: 72),

                const SizedBox(height: 10),

                // Distance
                const Text(
                  'Distance Travelled',
                  style: TextStyle(fontSize: 18),
                ),

                Text(
                  '$distanceInKm km',
                  style: const TextStyle(
                    fontSize: 40,
                    fontWeight: FontWeight.bold,
                  ),
                ),

                const SizedBox(height: 20),

                // Step counter
                const Icon(
                  Icons.directions_walk,
                  size: 35,
                  color: Colors.green,
                ),

                Text(
                  '$totalSteps steps',
                  style: const TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.bold,
                  ),
                ),

                Text(
                  stepMessage,
                  style: const TextStyle(fontSize: 12),
                ),

                const SizedBox(height: 20),

                // Timer
                Text(
                  'Time: $elapsedTime',
                  style: const TextStyle(fontSize: 20),
                ),

                const SizedBox(height: 20),

                Text(
                  statusMessage,
                  textAlign: TextAlign.center,
                ),

                const SizedBox(height: 25),

                // Reward from the server
                if (lastResult != null)
                  TutorialTarget(
                    id: 'run_result',
                    child: Card(
                      key: resultKey,
                      color: Colors.green.shade50,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            Text(
                              '+${lastResult!['points_earned']} points',
                              style: const TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.bold,
                                color: Colors.green,
                              ),
                            ),
                            if (lastResult!['tutorial_only'] == true)
                              const Text('Run skipped')
                            else ...[
                              Text('for ${lastResult!['session_distance']} m'),
                              ..._bonusBreakdown(lastResult!),
                              if (lastResult!['already_processed'] == true)
                                const Text('(this run was already saved)'),
                            ],
                            if (lastResult!['tutorial_bonus'] != null) ...[
                              const Divider(height: 20),
                              Text(
                                lastResult!['tutorial_bonus_failed'] == true
                                    ? 'Tutorial bonus could not be added (no connection).'
                                    : (lastResult!['tutorial_bonus'] as int) > 0
                                        ? 'Tutorial bonus: +${lastResult!['tutorial_bonus']} points'
                                        : 'Tutorial bonus already claimed',
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),

                // Submission error with retry
                if (submitError != null)
                  Card(
                    color: Colors.red.shade50,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        children: [
                          Text(
                            submitError!,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.red.shade900),
                          ),
                          if (pendingSessionId != null)
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                TextButton(
                                  onPressed: isSubmitting ? null : submitRun,
                                  child: const Text('Retry'),
                                ),
                                TextButton(
                                  onPressed:
                                      isSubmitting ? null : discardPendingRun,
                                  child: const Text('Discard run'),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),

                if (isSubmitting)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: CircularProgressIndicator(),
                  ),

              ],
            ),
          ),
        ),
      ),
      ),
    ),
    );
  }

  /// Who the player is in a party with, and the bonus they can earn.
  /// Tapping it opens the Party screen (not during a run).
  Widget buildPartyRow(BuildContext context) {
    final data = social;
    if (data == null) return const SizedBox.shrink();

    final perMate = data['percent_per_mate'] as int;
    final maxSize = data['max_party_size'] as int;
    final party = data['party'] as Map<String, dynamic>?;
    final mates = (party?['members'] as List<dynamic>? ?? const [])
        .where((m) => m['is_you'] != true)
        .map((m) => m['username'])
        .toList();
    final canChange = !isTracking && !isSubmitting && pendingSessionId == null;

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        dense: true,
        leading: const Icon(Icons.groups),
        title: Text(
          mates.isEmpty ? 'Run with friends' : 'Party: ${mates.join(', ')}',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Text(
          mates.isEmpty
              ? 'Earn up to +${perMate * (maxSize - 1)}% points in a party'
              : 'Up to +${party!['bonus_percent']}% points when you run together',
        ),
        trailing: canChange ? const Icon(Icons.chevron_right) : null,
        onTap: canChange ? openParty : null,
      ),
    );
  }

  /// The 4 support card slots: card art and name, or "+" when empty.
  /// Tapping any slot opens the equip screen (not during a run).
  Widget buildCardSlots(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final cards = equippedCards ?? const [];
    final canChange = !isTracking && !isSubmitting && pendingSessionId == null;
    // The tutorial highlights the first empty slot (or the first slot)
    final tutorialSlot = cards.length < maxCardSlots ? cards.length : 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          equippedCards == null
              ? 'Support cards'
              : 'Support cards (${cards.length}/$maxCardSlots)',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Row(
          children: List.generate(maxCardSlots, (i) {
            final card = i < cards.length ? cards[i] as Map<String, dynamic> : null;
            final color =
                card == null ? colors.outlineVariant : rarityColor(card['rarity']);

            Widget slot = AspectRatio(
              aspectRatio: 0.72,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: canChange ? openEquipCards : null,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: color, width: 2),
                    color: card == null
                        ? colors.surfaceContainerHighest
                        : color.withValues(alpha: 0.12),
                  ),
                  padding: const EdgeInsets.all(6),
                  child: card == null
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.add, size: 28, color: colors.onSurfaceVariant),
                            Text(
                              'Equip',
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        )
                      : Column(
                          children: [
                            Expanded(
                              child: CardArt(card: card, color: color, iconSize: 28),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              card['name'] as String? ?? '',
                              maxLines: 2,
                              textAlign: TextAlign.center,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            );
            if (i == tutorialSlot) {
              slot = TutorialTarget(id: 'run_slot', child: slot);
            }
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: slot,
              ),
            );
          }),
        ),
        if (!canChange && equippedCards != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Cards can be changed between runs.',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ),
      ],
    );
  }
}
