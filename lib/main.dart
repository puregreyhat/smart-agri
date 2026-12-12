import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'demo_page.dart';
import 'allocation_pages.dart';
import 'disease_risk.dart';
import 'farm_data.dart';
import 'farm_history.dart';
import 'mqtt_farm_service.dart';
import 'weather_service.dart';
import 'water_allocation.dart';

void main() => runApp(const SmartAgriApp());

bool _fieldCurrent(FarmSnapshot data, String field) =>
    data.hasTelemetry && !data.telemetryErrors.contains(field);

FarmService createFarmService() {
  const environmentHost = String.fromEnvironment('MQTT_HOST');
  const environmentUsername = String.fromEnvironment('MQTT_USERNAME');
  const environmentPassword = String.fromEnvironment('MQTT_PASSWORD');
  return MqttFarmService(
    host: environmentHost.isEmpty ? waterTraceHost : environmentHost,
    username: environmentUsername,
    password: environmentPassword,
  );
}

class SmartAgriApp extends StatelessWidget {
  const SmartAgriApp({super.key, this.service, this.weatherLoader});

  final FarmService? service;
  final Future<LocalWeather> Function()? weatherLoader;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'AquaCrop',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF087A55),
        surface: const Color(0xFFF6F9F7),
      ),
      scaffoldBackgroundColor: const Color(0xFFF2F6F4),
      cardTheme: const CardThemeData(
        color: Colors.white,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(20)),
          side: BorderSide(color: Color(0xFFE1EAE5)),
        ),
      ),
    ),
    routes: {'/demo': (_) => const DemoPage()},
    home: FarmShell(
      service: service ?? createFarmService(),
      weatherLoader: weatherLoader ?? () => WeatherLocationService().load(),
    ),
  );
}

enum AppPage {
  home('Home', Icons.home_rounded),
  dashboard('Dashboard', Icons.dashboard_rounded),
  zones('Zone management', Icons.grass_rounded),
  allocation('Allocation', Icons.water_drop_rounded),
  live('Live data', Icons.sensors_rounded),
  irrigation('Irrigation', Icons.water_drop_rounded),
  weather('Weather', Icons.cloud_rounded),
  analytics('Analytics', Icons.bar_chart_rounded),
  crops('Crop health', Icons.eco_rounded),
  alerts('Alerts', Icons.notifications_rounded),
  settings('Settings', Icons.settings_rounded);

  const AppPage(this.label, this.icon);
  final String label;
  final IconData icon;
}

class FarmShell extends StatefulWidget {
  const FarmShell({
    super.key,
    required this.service,
    required this.weatherLoader,
  });
  final FarmService service;
  final Future<LocalWeather> Function() weatherLoader;

  @override
  State<FarmShell> createState() => _FarmShellState();
}

class _FarmShellState extends State<FarmShell> {
  AppPage page = AppPage.home;
  FarmSnapshot? data;
  bool changingPump = false;
  bool historyAvailable = false;
  bool stale = false;
  Timer? staleTimer;
  final historyStore = FarmHistoryStore();
  Future<void>? historyOpen;
  List<Map<String, Object?>> readings = const [];
  List<Map<String, Object?>> events = const [];
  List<CropProfile> cropProfiles = const [];
  List<ZoneConfiguration> zoneConfigurations = const [
    ZoneConfiguration(
      id: 1,
      name: 'Zone 1',
      cropProfileId: '',
      areaM2: null,
      moistureTarget: null,
      priority: null,
      enabled: false,
    ),
    ZoneConfiguration(
      id: 2,
      name: 'Zone 2',
      cropProfileId: '',
      areaM2: null,
      moistureTarget: null,
      priority: null,
      enabled: false,
    ),
  ];
  TankSettings tankSettings = const TankSettings(
    capacityLitres: null,
    reserveLitres: null,
  );
  AllocationPlan? allocationPlan;
  int? currentAllocationId;
  FarmSnapshot? previousSnapshot;
  bool weatherLoading = true;
  LocalWeather? localWeather;
  String? weatherError;
  StreamSubscription<FarmSnapshot>? subscription;

  static const mobilePages = [
    AppPage.home,
    AppPage.zones,
    AppPage.allocation,
    AppPage.irrigation,
    AppPage.analytics,
  ];

  @override
  void initState() {
    super.initState();
    subscription = widget.service.updates.listen(_acceptSnapshot);
    widget.service.read().then(_acceptSnapshot);
    if (widget.service.persistHistory) historyOpen = _openHistory();
    staleTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted) return;
      final updatedAt = data?.lastUpdated;
      final isStale =
          updatedAt != null &&
          DateTime.now().difference(updatedAt) > const Duration(seconds: 6);
      if (stale != isStale) setState(() => stale = isStale);
    });
    loadWeather();
  }

  @override
  void dispose() {
    subscription?.cancel();
    staleTimer?.cancel();
    widget.service.close();
    historyStore.close();
    super.dispose();
  }

  Future<void> _openHistory() async {
    try {
      await historyStore.open();
      final storedCrops = await historyStore.loadCropProfiles();
      final storedZones = await historyStore.loadZoneConfigurations();
      final storedTank = await historyStore.loadTankSettings();
      if (!mounted) return;
      setState(() {
        historyAvailable = historyStore.supported;
        cropProfiles = storedCrops;
        if (storedZones.length == 2) zoneConfigurations = storedZones;
        tankSettings = storedTank;
      });
      await _reloadHistory();
    } on Object {
      if (mounted) setState(() => historyAvailable = false);
    }
  }

  Future<void> _reloadHistory() async {
    if (!historyStore.supported) return;
    try {
      final loaded = await Future.wait([
        historyStore.recentReadings(limit: 100),
        historyStore.recentEvents(limit: 100),
      ]);
      if (mounted) {
        setState(() {
          readings = loaded[0];
          events = loaded[1];
        });
      }
    } on Object {
      if (mounted) setState(() => historyAvailable = false);
    }
  }

  Future<void> _saveCrop(CropProfile value) async {
    await historyOpen;
    await historyStore.saveCropProfile(value);
    if (!mounted) return;
    setState(() {
      cropProfiles = [
        ...cropProfiles.where((crop) => crop.id != value.id),
        value,
      ]..sort((a, b) => a.name.compareTo(b.name));
      allocationPlan = null;
    });
  }

  Future<void> _saveZone(ZoneConfiguration value) async {
    await historyOpen;
    await historyStore.saveZoneConfiguration(value);
    if (!mounted) return;
    setState(() {
      zoneConfigurations = [
        for (final zone in zoneConfigurations)
          zone.id == value.id ? value : zone,
      ];
      allocationPlan = null;
    });
  }

  Future<void> _saveTank(TankSettings value) async {
    await historyOpen;
    await historyStore.saveTankSettings(value);
    if (!mounted) return;
    setState(() {
      tankSettings = value;
      allocationPlan = null;
    });
  }

  Future<void> _previewAllocation() async {
    final snapshot = data;
    if (snapshot == null) return;
    await historyOpen;
    final previous1 = await historyStore.previousWaterLitres(1);
    final previous2 = await historyStore.previousWaterLitres(2);
    final inputs = [
      for (final zone in zoneConfigurations)
        AllocationZoneInput(
          configuration: zone,
          crop: cropProfiles
              .where((crop) => crop.id == zone.cropProfileId)
              .firstOrNull,
          currentMoisture:
              _fieldCurrent(
                snapshot,
                zone.id == 1 ? 'soilMoisture1' : 'soilMoisture2',
              )
              ? snapshot.zones[zone.id - 1].moisture.toDouble()
              : null,
          previousWaterLitres: zone.id == 1 ? previous1 : previous2,
        ),
    ];
    final plan = calculateAllocation(
      zones: inputs,
      tank: tankSettings,
      waterLevelPercent: _fieldCurrent(snapshot, 'waterLevel')
          ? snapshot.tankLevel.toDouble()
          : null,
      temperatureC: _fieldCurrent(snapshot, 'temperature')
          ? snapshot.temperature
          : null,
      rainDetected: _fieldCurrent(snapshot, 'rainDetected')
          ? snapshot.raining
          : null,
      flowRateLitresPerMinute: _fieldCurrent(snapshot, 'flowRate')
          ? snapshot.flowRate
          : null,
    );
    final id = await historyStore.recordAllocation(
      plan,
      waterLevel: _fieldCurrent(snapshot, 'waterLevel')
          ? snapshot.tankLevel.toDouble()
          : null,
      temperature: _fieldCurrent(snapshot, 'temperature')
          ? snapshot.temperature
          : null,
      rainDetected: _fieldCurrent(snapshot, 'rainDetected') && snapshot.raining,
    );
    if (mounted) {
      setState(() {
        allocationPlan = plan;
        currentAllocationId = id;
      });
    }
  }

  Future<void> _executeAllocation() async {
    final plan = allocationPlan;
    final snapshot = data;
    if (plan == null ||
        snapshot == null ||
        !canExecuteAllocation(
          plan: plan,
          connected: snapshot.connected,
          safeToRun: snapshot.safeToRun,
          raining: snapshot.raining,
          stale: stale,
          busy: changingPump,
        )) {
      return;
    }
    final payload = allocationCommandPayload(plan);
    setState(() => changingPump = true);
    final sent = await widget.service.runAllocation(payload);
    final allocationId = currentAllocationId;
    if (allocationId != null) {
      await historyOpen;
      await historyStore.updateAllocationStatus(
        allocationId,
        sent ? 'requested' : 'request_failed',
      );
    }
    if (!mounted) return;
    setState(() => changingPump = false);
    _saveEvent(
      'allocation',
      sent ? 'Allocation requested' : 'Allocation request failed',
      sent
          ? 'Requested ${plan.totalAllocatedLitres.toStringAsFixed(2)} L across the two zones; awaiting ESP32 telemetry.'
          : 'MQTT command was not sent.',
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sent
              ? 'Allocation request sent; waiting for ESP32 telemetry confirmation.'
              : 'Allocation request failed; MQTT is unavailable.',
        ),
      ),
    );
  }

  void _acceptSnapshot(FarmSnapshot value) {
    if (!mounted) return;
    final previous = previousSnapshot;
    previousSnapshot = value;
    setState(() {
      data = value;
      stale =
          value.lastUpdated != null &&
          DateTime.now().difference(value.lastUpdated!) >
              const Duration(seconds: 6);
    });
    if ((value.connectionMessage?.startsWith('Invalid telemetry') ?? false) &&
        previous?.connectionMessage != value.connectionMessage) {
      _saveEvent(
        'sensor',
        'Invalid sensor telemetry',
        'HiveMQ delivered a malformed JSON packet; previous readings were retained.',
      );
    }
    if (!value.hasTelemetry) {
      if (previous?.connected == true && !value.connected) {
        _saveEvent(
          'connection',
          'MQTT disconnected',
          value.connectionMessage ?? 'Connection to HiveMQ was lost.',
        );
      }
      return;
    }
    if (previous == null || value.lastUpdated != previous.lastUpdated) {
      historyOpen
          ?.then((_) async {
            if (historyStore.supported) {
              await historyStore.recordTelemetry(value);
              await _reloadHistory();
            }
          })
          .catchError((_) {});
    }
    if (previous == null) return;
    final delivered1 =
        value.zone1DeliveredLitres < previous.zone1DeliveredLitres
        ? value.zone1DeliveredLitres
        : value.zone1DeliveredLitres - previous.zone1DeliveredLitres;
    final delivered2 =
        value.zone2DeliveredLitres < previous.zone2DeliveredLitres
        ? value.zone2DeliveredLitres
        : value.zone2DeliveredLitres - previous.zone2DeliveredLitres;
    if (delivered1 > 0) {
      historyOpen
          ?.then(
            (_) => historyStore.recordWaterConsumption(
              zoneId: 1,
              allocatedLitres: previous.allocatedLitres1,
              deliveredLitres: delivered1,
              flowRate: value.flowRate,
              runtimeSeconds: value.flowRate > 0
                  ? delivered1 / value.flowRate * 60
                  : null,
              allocationId: currentAllocationId,
            ),
          )
          .catchError((_) {});
    }
    if (delivered2 > 0) {
      historyOpen
          ?.then(
            (_) => historyStore.recordWaterConsumption(
              zoneId: 2,
              allocatedLitres: previous.allocatedLitres2,
              deliveredLitres: delivered2,
              flowRate: value.flowRate,
              runtimeSeconds: value.flowRate > 0
                  ? delivered2 / value.flowRate * 60
                  : null,
              allocationId: currentAllocationId,
            ),
          )
          .catchError((_) {});
    }
    final newlyInvalid = value.telemetryErrors
        .where((field) => !previous.telemetryErrors.contains(field))
        .toList();
    if (newlyInvalid.isNotEmpty) {
      _saveEvent(
        'sensor',
        'Invalid sensor telemetry',
        'Missing or invalid fields: ${newlyInvalid.join(', ')}. Previous valid values were retained where available.',
      );
    }
    if (previous.connected && !value.connected) {
      _saveEvent(
        'connection',
        'MQTT disconnected',
        value.connectionMessage ?? 'Connection to HiveMQ was lost.',
      );
    }
    if (!previous.connected && value.connected) {
      _saveEvent(
        'connection',
        'MQTT reconnected',
        'ESP32 telemetry connection restored.',
      );
    }
    if (previous.pump1On != value.pump1On) {
      final state = value.pump1On ? 'started' : 'stopped';
      _saveEvent(
        value.manualMode ? 'pump' : 'irrigation',
        value.manualMode
            ? 'Pump 1 ${value.pump1On ? 'ON' : 'OFF'}'
            : 'Automatic irrigation $state · Pump 1',
        'Confirmed by ESP32 telemetry.',
      );
    }
    if (previous.pump2On != value.pump2On) {
      final state = value.pump2On ? 'started' : 'stopped';
      _saveEvent(
        value.manualMode ? 'pump' : 'irrigation',
        value.manualMode
            ? 'Pump 2 ${value.pump2On ? 'ON' : 'OFF'}'
            : 'Automatic irrigation $state · Pump 2',
        'Confirmed by ESP32 telemetry.',
      );
    }
    if (previous.manualMode != value.manualMode && !value.allocationMode) {
      _saveEvent(
        'mode',
        value.manualMode ? 'Manual mode enabled' : 'Automatic mode enabled',
        'Mode confirmed by ESP32 telemetry.',
      );
    }
    if (previous.allocationMode != value.allocationMode) {
      _saveEvent(
        'allocation',
        value.allocationMode ? 'Allocation started' : 'Allocation stopped',
        'ESP32 status: ${value.allocationStatus.replaceAll('_', ' ')}.',
      );
    }
    if (previous.safeToRun && !value.safeToRun) {
      _saveEvent(
        'safety',
        'Irrigation safety lock activated',
        'The firmware reports that irrigation is blocked.',
      );
    }
    if (!previous.safeToRun && value.safeToRun) {
      _saveEvent(
        'safety',
        'Water safety restored',
        'The firmware reports irrigation can run.',
      );
    }
    if (previous.raining != value.raining) {
      _saveEvent(
        'rain',
        value.raining ? 'Rain detected' : 'Rain stopped',
        'Rain state reported by the ESP32; checked-in firmware suspends irrigation while rain is active.',
      );
    }
    if (!previous.autoLock1 && value.autoLock1) {
      _saveEvent(
        'safety',
        'Pump 1 automatic runtime limit reached',
        'Firmware automatic lock is active.',
      );
    }
    if (!previous.autoLock2 && value.autoLock2) {
      _saveEvent(
        'safety',
        'Pump 2 automatic runtime limit reached',
        'Firmware automatic lock is active.',
      );
    }
  }

  void _saveEvent(String type, String title, String details) {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    setState(
      () => events = [
        {
          'event_type': type,
          'title': title,
          'details': details,
          'timestamp_ms': timestamp,
        },
        ...events,
      ].take(100).toList(),
    );
    historyOpen
        ?.then((_) async {
          if (historyStore.supported) {
            await historyStore.recordEvent(type, title, details);
            await _reloadHistory();
          }
        })
        .catchError((_) {});
  }

  Future<void> _sendPump(int pump) async {
    if (data == null || changingPump) return;
    if (data!.allocationMode) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Pump buttons are locked while ESP32 allocation is running.',
          ),
        ),
      );
      return;
    }
    if (!data!.connected || stale) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Pump controls require a current MQTT connection.'),
        ),
      );
      return;
    }
    setState(() => changingPump = true);
    final running = pump == 1 ? !data!.pump1On : !data!.pump2On;
    final sent = await widget.service.setPump(pump, running);
    if (!mounted) return;
    setState(() => changingPump = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sent
              ? 'Pump $pump command sent. Waiting for hardware status.'
              : 'Pump command not sent. Check the MQTT connection.',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _sendMode(bool manual) async {
    if (data == null || !data!.connected || stale) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Mode controls require a current MQTT connection.'),
        ),
      );
      return;
    }
    final sent = await widget.service.setMode(manual);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sent
              ? 'Mode command sent. Waiting for telemetry confirmation.'
              : 'Mode command not sent. Check the MQTT connection.',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _emergencyStop() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stop both pumps?'),
        content: const Text('Send an emergency stop command to the ESP32 now?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Stop both pumps'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    final sent = await widget.service.emergencyStop();
    if (sent) {
      _saveEvent(
        'emergency',
        'Emergency stop requested',
        'Waiting for pump OFF confirmation from ESP32 telemetry.',
      );
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            sent
                ? 'Emergency stop sent. Waiting for pump status.'
                : 'Emergency stop not sent. MQTT is disconnected.',
          ),
        ),
      );
    }
  }

  Future<void> loadWeather() async {
    setState(() {
      weatherLoading = true;
      weatherError = null;
    });
    try {
      final result = await widget.weatherLoader();
      if (!mounted) return;
      setState(() {
        localWeather = result;
        weatherLoading = false;
      });
    } on WeatherLocationException catch (error) {
      if (!mounted) return;
      setState(() {
        weatherError = error.message;
        weatherLoading = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        weatherError = 'Could not load your location and weather.';
        weatherLoading = false;
      });
    }
  }

  void select(AppPage value) {
    setState(() => page = value);
    if (Scaffold.maybeOf(context)?.isDrawerOpen ?? false) {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = data;
    if (snapshot == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final desktop = constraints.maxWidth >= 980;
        final compact = constraints.maxWidth < 650;
        return Scaffold(
          drawer: desktop
              ? null
              : Drawer(
                  child: SafeArea(
                    child: AppMenu(selected: page, onSelect: select),
                  ),
                ),
          appBar: desktop
              ? null
              : AppBar(
                  title: const Brand(compact: true),
                  actions: [
                    StatusPill(
                      label: stale && snapshot.hasTelemetry
                          ? 'Stale data'
                          : snapshot.connected
                          ? snapshot.hasTelemetry
                                ? 'MQTT live'
                                : 'Connected · waiting'
                          : snapshot.hasTelemetry
                          ? 'Offline'
                          : 'Waiting for ESP32',
                      color: snapshot.connected
                          ? stale
                                ? const Color(0xFFF59E0B)
                                : const Color(0xFF15966A)
                          : const Color(0xFFF59E0B),
                    ),
                    const SizedBox(width: 12),
                  ],
                ),
          body: Row(
            children: [
              if (desktop)
                SizedBox(
                  width: 248,
                  child: AppMenu(selected: page, onSelect: select),
                ),
              Expanded(
                child: SafeArea(
                  left: desktop,
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      compact ? 16 : 28,
                      desktop ? 26 : 16,
                      compact ? 16 : 28,
                      100,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1440),
                        child: buildPage(snapshot),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          bottomNavigationBar: desktop
              ? null
              : NavigationBar(
                  selectedIndex: mobilePages.contains(page)
                      ? mobilePages.indexOf(page)
                      : 0,
                  onDestinationSelected: (index) =>
                      setState(() => page = mobilePages[index]),
                  destinations: mobilePages
                      .map(
                        (item) => NavigationDestination(
                          icon: Icon(item.icon),
                          label: item.label,
                        ),
                      )
                      .toList(),
                ),
        );
      },
    );
  }

  Widget buildPage(FarmSnapshot snapshot) => switch (page) {
    AppPage.home => HomePage(
      data: snapshot,
      onPump: _sendPump,
      busy: changingPump,
      onEmergency: _emergencyStop,
      stale: stale,
    ),
    AppPage.dashboard => DashboardPage(
      data: snapshot,
      onPump: _sendPump,
      busy: changingPump,
      onEmergency: _emergencyStop,
      stale: stale,
      readings: readings,
      weather: localWeather,
      weatherLoading: weatherLoading,
      weatherError: weatherError,
      onWeatherRefresh: loadWeather,
    ),
    AppPage.zones => ZoneManagementPage(
      data: snapshot,
      zones: zoneConfigurations,
      crops: cropProfiles,
      tank: tankSettings,
      onSaveZone: _saveZone,
      onSaveCrop: _saveCrop,
      onSaveTank: _saveTank,
    ),
    AppPage.allocation => WaterAllocationPage(
      data: snapshot,
      zones: zoneConfigurations,
      crops: cropProfiles,
      tank: tankSettings,
      plan: allocationPlan,
      busy: changingPump,
      onPreview: _previewAllocation,
      onExecute: _executeAllocation,
    ),
    AppPage.live => LiveDataPage(data: snapshot),
    AppPage.irrigation => IrrigationPage(
      data: snapshot,
      automatic: !snapshot.manualMode,
      onMode: _sendMode,
      onPump: _sendPump,
      busy: changingPump,
      onEmergency: _emergencyStop,
      stale: stale,
    ),
    AppPage.weather => WeatherPage(
      data: snapshot,
      weather: localWeather,
      loading: weatherLoading,
      error: weatherError,
      onRefresh: loadWeather,
    ),
    AppPage.analytics => AnalyticsPage(
      data: snapshot,
      readings: readings,
      events: events,
      historyAvailable: historyAvailable,
      historyStore: historyStore,
    ),
    AppPage.crops => CropsPage(
      data: snapshot,
      zones: zoneConfigurations,
      crops: cropProfiles,
      tank: tankSettings,
      weather: localWeather,
      stale: stale,
    ),
    AppPage.alerts => AlertsPage(
      data: snapshot,
      events: events,
      historyAvailable: historyAvailable,
    ),
    AppPage.settings => SettingsPage(data: snapshot),
  };
}

class AppMenu extends StatelessWidget {
  const AppMenu({super.key, required this.selected, required this.onSelect});
  final AppPage selected;
  final ValueChanged<AppPage> onSelect;

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xFF073D31),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 24, 14, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Brand(),
          ),
          const SizedBox(height: 26),
          Expanded(
            child: ListView(
              children: AppPage.values.map((item) {
                final active = selected == item;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: ListTile(
                    selected: active,
                    selectedTileColor: Colors.white.withValues(alpha: .12),
                    textColor: const Color(0xFFD8EAE3),
                    selectedColor: Colors.white,
                    leading: Icon(item.icon),
                    title: Text(item.label),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    onTap: () => onSelect(item),
                  ),
                );
              }).toList(),
            ),
          ),
          const Divider(color: Color(0xFF2B5E51)),
          const ListTile(
            leading: CircleAvatar(child: Text('A')),
            title: Text(
              'Akash',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            subtitle: Text(
              'Project user',
              style: TextStyle(color: Color(0xFFB2CCC2)),
            ),
          ),
        ],
      ),
    ),
  );
}

class Brand extends StatelessWidget {
  const Brand({super.key, this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: compact
              ? const Color(0xFFE0F4EA)
              : Colors.white.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(13),
        ),
        child: Icon(
          Icons.water_drop_rounded,
          color: compact ? const Color(0xFF087A55) : const Color(0xFF78E0AF),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'AquaCrop',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 18 : 21,
                fontWeight: FontWeight.w800,
                color: compact ? const Color(0xFF12382D) : Colors.white,
              ),
            ),
            if (!compact)
              const Text(
                'Smart irrigation',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Color(0xFFB9D4CA), fontSize: 12),
              ),
          ],
        ),
      ),
    ],
  );
}

class HomePage extends StatelessWidget {
  const HomePage({
    super.key,
    required this.data,
    required this.onPump,
    required this.busy,
    required this.onEmergency,
    required this.stale,
  });
  final FarmSnapshot data;
  final ValueChanged<int> onPump;
  final bool busy;
  final VoidCallback onEmergency;
  final bool stale;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const PageHeading(
        title: 'Good morning, Akash',
        subtitle: 'Here is what your farm needs today.',
      ),
      const SizedBox(height: 24),
      if (!data.hasTelemetry || !data.connected || stale)
        InfoBanner(
          icon: Icons.cloud_off_rounded,
          title: !data.hasTelemetry
              ? 'Waiting for ESP32 readings'
              : stale
              ? 'Sensor readings are stale'
              : 'MQTT disconnected',
          text:
              data.connectionMessage ??
              (stale
                  ? 'Last telemetry was received ${data.lastUpdated == null ? 'unknown time' : _age(data.lastUpdated!)} ago. Pump controls are disabled while disconnected.'
                  : 'No live sensor data is available. Previous values are not shown as current.'),
        ),
      if (data.telemetryErrors.isNotEmpty)
        InfoBanner(
          icon: Icons.sensors_off_rounded,
          title: 'Some sensor fields are invalid',
          text:
              'Latest packet missing or invalid: ${data.telemetryErrors.join(', ')}. Previous valid values are retained and marked as unavailable in Live data.',
        ),
      if (!data.hasTelemetry || !data.connected || stale)
        const SizedBox(height: 18),
      LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 760;
          return Flex(
            direction: wide ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExpandedIf(
                enabled: wide,
                flex: 3,
                child: RecommendationCard(data: data),
              ),
              SizedBox(width: wide ? 18 : 0, height: wide ? 0 : 18),
              ExpandedIf(
                enabled: wide,
                flex: 2,
                child: WeatherNow(data: data),
              ),
            ],
          );
        },
      ),
      const SizedBox(height: 20),
      LayoutBuilder(
        builder: (context, box) {
          return ResponsiveGrid(
            columns: box.maxWidth >= 760 ? 2 : 1,
            children: data.zones
                .asMap()
                .entries
                .map(
                  (entry) => ZoneSummary(
                    zone: entry.value,
                    pumpOn: entry.key == 0 ? data.pump1On : data.pump2On,
                  ),
                )
                .toList(),
          );
        },
      ),
      const SizedBox(height: 20),
      PumpCard(
        data: data,
        onPump: onPump,
        busy: busy,
        simple: true,
        onEmergency: onEmergency,
        stale: stale,
      ),
    ],
  );
}

class DashboardPage extends StatelessWidget {
  const DashboardPage({
    super.key,
    required this.data,
    required this.onPump,
    required this.busy,
    required this.weather,
    required this.weatherLoading,
    required this.weatherError,
    required this.onWeatherRefresh,
    required this.onEmergency,
    required this.stale,
    required this.readings,
  });
  final FarmSnapshot data;
  final ValueChanged<int> onPump;
  final bool busy;
  final VoidCallback onEmergency;
  final bool stale;
  final List<Map<String, Object?>> readings;
  final LocalWeather? weather;
  final bool weatherLoading;
  final String? weatherError;
  final VoidCallback onWeatherRefresh;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const PageHeading(
        title: 'Dashboard',
        subtitle: 'Detailed farm performance and sensor telemetry.',
      ),
      if (!data.connected || stale)
        InfoBanner(
          icon: Icons.cloud_off_rounded,
          title: stale ? 'Telemetry is stale' : 'MQTT disconnected',
          text: data.connectionMessage ?? 'Values below are the last readings received; pump commands are disabled until fresh telemetry returns.',
        ),
      if (data.telemetryErrors.isNotEmpty)
        InfoBanner(
          icon: Icons.sensors_off_rounded,
          title: 'Some sensor values are unavailable',
          text: data.telemetryErrors.join(', '),
        ),
      const SizedBox(height: 20),
      LocationWeatherCard(
        weather: weather,
        loading: weatherLoading,
        error: weatherError,
        onRefresh: onWeatherRefresh,
      ),
      const SizedBox(height: 18),
      ResponsiveGrid(
        columns: MediaQuery.sizeOf(context).width > 1180 ? 4 : 2,
        children: [
          MetricCard(
            icon: Icons.thermostat_rounded,
            label: 'Temperature',
            value: _fieldCurrent(data, 'temperature') && !data.dhtError
                ? '${data.temperature.toStringAsFixed(1)}°C'
                : '—',
            note: 'DHT22 · ESP32',
            color: const Color(0xFFF97316),
          ),
          MetricCard(
            icon: Icons.water_rounded,
            label: 'Humidity',
            value: _fieldCurrent(data, 'humidity') && !data.dhtError
                ? '${data.humidity.toStringAsFixed(1)}%'
                : '—',
            note: 'DHT22 · ESP32',
            color: const Color(0xFF0EA5E9),
          ),
          MetricCard(
            icon: Icons.cloud_rounded,
            label: 'Rain detection',
            value: _fieldCurrent(data, 'rainDetected')
                ? (data.raining ? 'Detected' : 'No rain')
                : '—',
            note: _fieldCurrent(data, 'rainPercent')
                ? '${data.rainPercent}% sensor reading'
                : 'Rain percentage unavailable',
            color: const Color(0xFF6366F1),
          ),
          MetricCard(
            icon: Icons.battery_4_bar_rounded,
            label: 'Tank level',
            value: _fieldCurrent(data, 'waterLevel')
                ? '${data.tankLevel}%'
                : '—',
            note: !_fieldCurrent(data, 'waterLevel')
                ? 'Awaiting ESP32'
                : !_fieldCurrent(data, 'safeToRun')
                ? 'Safety status unavailable'
                : data.safeToRun
                ? 'Firmware safe'
                : 'Irrigation blocked',
            color: const Color(0xFF15966A),
          ),
        ],
      ),
      const SizedBox(height: 18),
      LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 900;
          return Flex(
            direction: wide ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExpandedIf(
                enabled: wide,
                flex: 3,
                child: ChartCard(
                  title: 'Soil moisture',
                  child: Column(
                    children: data.zones
                        .map(
                          (zone) => ListTile(
                            title: Text(zone.name),
                            subtitle: LinearProgressIndicator(
                              value: zone.live ? zone.moisture / 100 : null,
                            ),
                            trailing: Text(
                              zone.live ? '${zone.moisture}%' : 'No reading',
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ),
              SizedBox(width: wide ? 18 : 0, height: wide ? 0 : 18),
              ExpandedIf(
                enabled: wide,
                flex: 2,
                child: PumpCard(
                  data: data,
                  onPump: onPump,
                  busy: busy,
                  onEmergency: onEmergency,
                  stale: stale,
                ),
              ),
            ],
          );
        },
      ),
      const SizedBox(height: 18),
      LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 900;
          return Flex(
            direction: wide ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExpandedIf(
                enabled: wide,
                child: ChartCard(
                  title: 'Water flow · recent readings',
                  child: data.hasTelemetry
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              '${data.flowRate.toStringAsFixed(2)} L/min',
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '${data.deliveredToday.toStringAsFixed(3)} L total',
                            ),
                            const SizedBox(height: 10),
                            if (readings.isNotEmpty)
                              SizedBox(
                                height: 70,
                                child: BarChart(
                                  values: readings.reversed
                                      .take(20)
                                      .map(
                                        (row) => (row['total_litres'] as num)
                                            .toDouble(),
                                      )
                                      .toList(),
                                ),
                              )
                            else
                              const Text(
                                'Flow history will appear after SQLite is ready.',
                              ),
                          ],
                        )
                      : const Center(
                          child: Text('Waiting for live flow readings'),
                        ),
                ),
              ),
              SizedBox(width: wide ? 18 : 0, height: wide ? 0 : 18),
              ExpandedIf(
                enabled: wide,
                child: SensorHealth(data: data),
              ),
            ],
          );
        },
      ),
      const SizedBox(height: 18),
      const InfoBanner(
        icon: Icons.tune_rounded,
        title: 'Allocation estimates need calibration',
        text: 'Configure a measured crop water factor (K), area, moisture targets, tank capacity and reserve before previewing an allocation.',
      ),
    ],
  );
}

class LocationWeatherCard extends StatelessWidget {
  const LocationWeatherCard({
    super.key,
    required this.weather,
    required this.loading,
    required this.error,
    required this.onRefresh,
  });

  final LocalWeather? weather;
  final bool loading;
  final String? error;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const AppCard(
        child: Row(
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            SizedBox(width: 16),
            Expanded(
              child: Text(
                'Finding your location and loading local weather…',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      );
    }

    final current = weather;
    if (current == null) {
      return AppCard(
        child: Row(
          children: [
            const Icon(
              Icons.location_off_rounded,
              color: Color(0xFFDC5656),
              size: 34,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                error ?? 'Local weather is unavailable.',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            TextButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    final place = current.region.isEmpty
        ? current.location
        : '${current.location}, ${current.region}';
    return AppCard(
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 760;
          final summary = Row(
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF4CF),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Icon(
                  _weatherIcon(current.weatherCode),
                  color: const Color(0xFFF2A900),
                  size: 36,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.location_on_rounded,
                          size: 18,
                          color: Color(0xFF15966A),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            place,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 18,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '${current.temperature.toStringAsFixed(1)}°C · '
                      '${current.condition}',
                      style: const TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      '${current.latitude.toStringAsFixed(4)}, '
                      '${current.longitude.toStringAsFixed(4)} · '
                      'feels like ${current.apparentTemperature.toStringAsFixed(1)}°C',
                      style: const TextStyle(color: Color(0xFF667870)),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh location and weather',
                onPressed: onRefresh,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          );
          final facts = Wrap(
            spacing: 22,
            runSpacing: 14,
            children: [
              _WeatherFact(
                icon: Icons.umbrella_rounded,
                label: 'Rain next 24h',
                value: '${current.rainProbability}%',
              ),
              _WeatherFact(
                icon: Icons.water_drop_rounded,
                label: 'Outdoor humidity',
                value: '${current.humidity}%',
              ),
              _WeatherFact(
                icon: Icons.air_rounded,
                label: 'Wind',
                value: '${current.windSpeed.toStringAsFixed(1)} km/h',
              ),
              _WeatherFact(
                icon: Icons.grain_rounded,
                label: 'Precipitation now',
                value: '${current.precipitation.toStringAsFixed(1)} mm',
              ),
            ],
          );

          return Flex(
            direction: wide ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: wide
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            children: [
              ExpandedIf(enabled: wide, flex: 3, child: summary),
              SizedBox(width: wide ? 28 : 0, height: wide ? 0 : 20),
              ExpandedIf(enabled: wide, flex: 2, child: facts),
            ],
          );
        },
      ),
    );
  }
}

class _WeatherFact extends StatelessWidget {
  const _WeatherFact({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 132,
    child: Row(
      children: [
        Icon(icon, color: const Color(0xFF15966A), size: 22),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(color: Color(0xFF667870), fontSize: 12),
              ),
              Text(value, style: const TextStyle(fontWeight: FontWeight.w800)),
            ],
          ),
        ),
      ],
    ),
  );
}

IconData _weatherIcon(int code) => switch (code) {
  0 => Icons.wb_sunny_rounded,
  1 || 2 => Icons.wb_cloudy_rounded,
  3 => Icons.cloud_rounded,
  45 || 48 => Icons.foggy,
  >= 51 && <= 82 => Icons.umbrella_rounded,
  >= 85 && <= 86 => Icons.ac_unit_rounded,
  >= 95 => Icons.thunderstorm_rounded,
  _ => Icons.cloud_queue_rounded,
};

IconData _eventIcon(String type) => switch (type) {
  'connection' => Icons.cloud_sync_rounded,
  'pump' || 'irrigation' => Icons.power_rounded,
  'mode' => Icons.tune_rounded,
  'rain' => Icons.umbrella_rounded,
  'emergency' || 'safety' => Icons.warning_amber_rounded,
  _ => Icons.sensors_rounded,
};

String _age(DateTime value) {
  final seconds = DateTime.now().difference(value).inSeconds.abs();
  if (seconds < 60) return '$seconds s';
  if (seconds < 3600) return '${seconds ~/ 60} min';
  return '${seconds ~/ 3600} h';
}

class ZonesPage extends StatelessWidget {
  const ZonesPage({super.key, required this.data});
  final FarmSnapshot data;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const PageHeading(
        title: 'Zones',
        subtitle: 'Two independent soil sensors and pump zones reported by the ESP32.',
      ),
      const SizedBox(height: 20),
      ResponsiveGrid(
        columns: MediaQuery.sizeOf(context).width >= 850 ? 2 : 1,
        children: data.zones
            .asMap()
            .entries
            .map(
              (entry) => ZoneDetailCard(
                zone: entry.value,
                pumpOn: entry.key == 0 ? data.pump1On : data.pump2On,
              ),
            )
            .toList(),
      ),
      const SizedBox(height: 18),
      const InfoBanner(
        icon: Icons.tune_rounded,
        title: 'Allocation settings',
        text: 'Set calibrated crop profiles and tank settings in Zone Management. Allocation estimates are sent to the ESP32 for sequential execution.',
      ),
    ],
  );
}

class LiveDataPage extends StatelessWidget {
  const LiveDataPage({super.key, required this.data});
  final FarmSnapshot data;

  @override
  Widget build(BuildContext context) {
    final readings = [
      (
        'Water level',
        _fieldCurrent(data, 'waterLevel') ? '${data.tankLevel}%' : '—',
        Icons.water_rounded,
        const Color(0xFF15966A),
      ),
      (
        'Zone 1 soil moisture',
        _fieldCurrent(data, 'soilMoisture1')
            ? '${data.zones[0].moisture}%'
            : '—',
        Icons.grass_rounded,
        const Color(0xFF15966A),
      ),
      (
        'Zone 2 soil moisture',
        _fieldCurrent(data, 'soilMoisture2')
            ? '${data.zones[1].moisture}%'
            : '—',
        Icons.grass_rounded,
        const Color(0xFF0EA5E9),
      ),
      (
        'Temperature',
        _fieldCurrent(data, 'temperature') && !data.dhtError
            ? '${data.temperature.toStringAsFixed(1)}°C'
            : '—',
        Icons.thermostat_rounded,
        const Color(0xFFF97316),
      ),
      (
        'Humidity',
        _fieldCurrent(data, 'humidity') && !data.dhtError
            ? '${data.humidity.toStringAsFixed(1)}%'
            : '—',
        Icons.water_rounded,
        const Color(0xFF0EA5E9),
      ),
      (
        'Rain',
        _fieldCurrent(data, 'rainDetected')
            ? (data.raining ? 'Detected' : 'Not detected')
            : '—',
        Icons.cloud_rounded,
        const Color(0xFF6366F1),
      ),
      (
        'Rain percentage',
        _fieldCurrent(data, 'rainPercent') ? '${data.rainPercent}%' : '—',
        Icons.umbrella_rounded,
        const Color(0xFF6366F1),
      ),
      (
        'Flow rate',
        _fieldCurrent(data, 'flowRate')
            ? '${data.flowRate.toStringAsFixed(2)} L/min'
            : '—',
        Icons.speed_rounded,
        const Color(0xFF0891B2),
      ),
      (
        'Total water',
        _fieldCurrent(data, 'totalLitres')
            ? '${data.deliveredToday.toStringAsFixed(3)} L'
            : '—',
        Icons.opacity_rounded,
        const Color(0xFF0891B2),
      ),
      (
        'Pump 1 · Zone 1',
        _fieldCurrent(data, 'pump1')
            ? data.pump1On
                  ? 'ON'
                  : 'OFF'
            : '—',
        Icons.power_rounded,
        const Color(0xFF15966A),
      ),
      (
        'Pump 2 · Zone 2',
        _fieldCurrent(data, 'pump2')
            ? data.pump2On
                  ? 'ON'
                  : 'OFF'
            : '—',
        Icons.power_rounded,
        const Color(0xFF15966A),
      ),
      (
        'Control mode',
        _fieldCurrent(data, 'manualMode')
            ? data.manualMode
                  ? 'Manual'
                  : 'Automatic'
            : '—',
        Icons.tune_rounded,
        const Color(0xFF087A55),
      ),
      (
        'Water safety',
        _fieldCurrent(data, 'safeToRun')
            ? data.safeToRun
                  ? 'Safe'
                  : 'Blocked'
            : '—',
        Icons.health_and_safety_rounded,
        const Color(0xFFF59E0B),
      ),
      (
        'Automatic locks',
        _fieldCurrent(data, 'autoLock1') && _fieldCurrent(data, 'autoLock2')
            ? 'P1 ${data.autoLock1 ? 'ON' : 'OFF'} · P2 ${data.autoLock2 ? 'ON' : 'OFF'}'
            : '—',
        Icons.lock_rounded,
        const Color(0xFF64756F),
      ),
      (
        'MQTT',
        data.connected ? 'Connected' : 'Disconnected',
        Icons.cloud_sync_rounded,
        data.connected ? const Color(0xFF15966A) : const Color(0xFFF59E0B),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PageHeading(
          title: 'Live sensor data',
          subtitle: data.connected
              ? 'ESP32-S3 telemetry received through HiveMQ.'
              : data.connectionMessage ??
                    'No live ESP32 telemetry is currently available.',
        ),
        const SizedBox(height: 20),
        ResponsiveGrid(
          columns: MediaQuery.sizeOf(context).width >= 1000 ? 4 : 2,
          children: readings
              .map(
                (reading) => MetricCard(
                  icon: reading.$3,
                  label: reading.$1,
                  value: reading.$2,
                  note: data.connected
                      ? (data.lastUpdated == null
                            ? 'MQTT'
                            : 'Updated ${_age(data.lastUpdated!)} ago')
                      : 'Offline · last reading retained',
                  color: reading.$4,
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 20),
        if (data.dhtError)
          const InfoBanner(
            icon: Icons.warning_amber_rounded,
            title: 'DHT22 reading error',
            text: 'Temperature or humidity was null in the latest telemetry packet.',
          ),
        if (data.telemetryErrors.isNotEmpty)
          InfoBanner(
            icon: Icons.sensors_off_rounded,
            title: 'Invalid telemetry fields',
            text: data.telemetryErrors.join(', '),
          ),
      ],
    );
  }
}

class IrrigationPage extends StatelessWidget {
  const IrrigationPage({
    super.key,
    required this.data,
    required this.automatic,
    required this.onMode,
    required this.onPump,
    required this.busy,
    required this.onEmergency,
    required this.stale,
  });
  final FarmSnapshot data;
  final bool automatic;
  final ValueChanged<bool> onMode;
  final ValueChanged<int> onPump;
  final bool busy;
  final VoidCallback onEmergency;
  final bool stale;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const PageHeading(
        title: 'Irrigation control',
        subtitle:
            'Two ESP32-controlled pumps with live safety and mode status.',
      ),
      const SizedBox(height: 20),
      if (_fieldCurrent(data, 'rainDetected') && data.raining)
        const InfoBanner(
          icon: Icons.umbrella_rounded,
          title: 'Rain detected',
          text: 'The ESP32 reports rain. The supplied firmware does not currently stop irrigation because of rain.',
        ),
      if (_fieldCurrent(data, 'rainDetected') && data.raining)
        const SizedBox(height: 18),
      const SizedBox(height: 18),
      LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 760;
          return Flex(
            direction: wide ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExpandedIf(
                enabled: wide,
                flex: 3,
                child: PumpCard(
                  data: data,
                  onPump: onPump,
                  busy: busy,
                  onEmergency: onEmergency,
                  stale: stale,
                ),
              ),
              SizedBox(width: wide ? 18 : 0, height: wide ? 0 : 18),
              ExpandedIf(
                enabled: wide,
                flex: 2,
                child: AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Operating mode',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 18,
                        ),
                      ),
                      const SizedBox(height: 14),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(
                            value: true,
                            label: Text('Automatic'),
                            icon: Icon(Icons.auto_awesome_rounded),
                          ),
                          ButtonSegment(
                            value: false,
                            label: Text('Manual'),
                            icon: Icon(Icons.touch_app_rounded),
                          ),
                        ],
                        selected: {automatic},
                        onSelectionChanged:
                            data.connected &&
                                !stale &&
                                _fieldCurrent(data, 'manualMode')
                            ? (values) => onMode(values.first)
                            : null,
                        // Mode is always read back from telemetry; the selector
                        // does not optimistically change on publish.
                      ),
                      const SizedBox(height: 18),
                      Text(
                        automatic
                            ? 'Checked-in firmware starts below 30% soil moisture, stops at 60%, and limits each pump run to 60 seconds.'
                            : 'Manual pump commands control each zone independently. ESP32 water-level safety remains active.',
                        style: const TextStyle(
                          color: Color(0xFF5F716A),
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
      const SizedBox(height: 18),
      AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Tank safety',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
            ),
            const SizedBox(height: 10),
            DetailRow(
              label: 'Tank level',
              value: _fieldCurrent(data, 'waterLevel')
                  ? '${data.tankLevel}%'
                  : 'No valid telemetry',
            ),
            DetailRow(
              label: 'Firmware state',
              value: !_fieldCurrent(data, 'safeToRun')
                  ? 'Unknown'
                  : data.safeToRun
                  ? 'Safe to run'
                  : 'Irrigation blocked',
            ),
            DetailRow(
              label: 'Checked-in sketch threshold',
              value: '20% minimum',
            ),
            const Text(
              'The previously supplied final sketch used 1%. Verify that this checked-in sketch is the one flashed to the board before relying on the 20% threshold.',
              style: TextStyle(color: Color(0xFF9A5B00), height: 1.4),
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Zone allocation',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
            ),
            const SizedBox(height: 10),
            for (var i = 0; i < data.zones.length; i++)
              DetailRow(
                label: 'Zone ${i + 1} demand / pump',
                value:
                    '${data.zones[i].live ? '${data.zones[i].moisture}%' : '—'} / ${i == 0
                        ? data.pump1On
                              ? 'Pump ON'
                              : 'Pump OFF'
                        : data.pump2On
                        ? 'Pump ON'
                        : 'Pump OFF'}',
              ),
            DetailRow(
              label: 'Allocation mode',
              value: data.allocationMode
                  ? 'Active · ${data.pump1On
                        ? 'Zone 1'
                        : data.pump2On
                        ? 'Zone 2'
                        : 'Starting'}'
                  : 'Not active',
            ),
            const Text(
              'Allocation preview is calculated in the app; this firmware executes the requested litres sequentially. Soil and crop water factors require field calibration.',
              style: TextStyle(color: Color(0xFF667870)),
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Firmware irrigation thresholds',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
            ),
            const SizedBox(height: 16),
            const DetailRow(
              label: 'Start watering below soil moisture',
              value: '30%',
            ),
            const DetailRow(
              label: 'Stop watering at soil moisture',
              value: '60%',
            ),
            const DetailRow(
              label: 'Maximum automatic run',
              value: '60 seconds per pump',
            ),
            DetailRow(
              label: 'Runtime safety lock',
              value:
                  'Zone 1 ${data.autoLock1 ? 'active' : 'clear'} · Zone 2 ${data.autoLock2 ? 'active' : 'clear'}',
            ),
            const Text(
              'ESP32 firmware makes irrigation decisions. The application only displays telemetry and sends user commands.',
              style: TextStyle(color: Color(0xFF667870)),
            ),
          ],
        ),
      ),
    ],
  );
}

class WeatherPage extends StatelessWidget {
  const WeatherPage({
    super.key,
    required this.data,
    required this.weather,
    required this.loading,
    required this.error,
    required this.onRefresh,
  });
  final FarmSnapshot data;
  final LocalWeather? weather;
  final bool loading;
  final String? error;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PageHeading(
          title: 'Weather & rain',
          subtitle:
              'External forecast and ESP32 rain sensor are shown separately.',
        ),
        const SizedBox(height: 20),
        LocationWeatherCard(
          weather: weather,
          loading: loading,
          error: error,
          onRefresh: onRefresh,
        ),
        const SizedBox(height: 18),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'ESP32 rain sensor',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
              ),
              const SizedBox(height: 12),
              DetailRow(
                label: 'Detection',
                value: _fieldCurrent(data, 'rainDetected')
                    ? data.raining
                          ? 'Rain detected'
                          : 'No rain'
                    : 'No telemetry',
              ),
              DetailRow(
                label: 'Rain percentage',
                value: _fieldCurrent(data, 'rainPercent')
                    ? '${data.rainPercent}%'
                    : '—',
              ),
              const Text(
                'The checked-in firmware suspends irrigation while rain is detected. Allocation preview also follows the saved rain policy.',
                style: TextStyle(color: Color(0xFF667870)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
      ],
    );
  }
}

class AnalyticsPage extends StatefulWidget {
  const AnalyticsPage({
    super.key,
    required this.data,
    required this.readings,
    required this.events,
    required this.historyAvailable,
    required this.historyStore,
  });
  final FarmSnapshot data;
  final List<Map<String, Object?>> readings;
  final List<Map<String, Object?>> events;
  final bool historyAvailable;
  final FarmHistoryStore historyStore;

  @override
  State<AnalyticsPage> createState() => _AnalyticsPageState();
}

class _AnalyticsPageState extends State<AnalyticsPage> {
  int days = 1;
  bool loading = false;
  List<Map<String, Object?>> rows = const [];
  List<Map<String, Object?>> historyEvents = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!widget.historyAvailable) return;
    setState(() => loading = true);
    final from = DateTime.now().subtract(Duration(days: days));
    try {
      final results = await Future.wait([
        widget.historyStore.readingsSince(from),
        widget.historyStore.eventsSince(from),
      ]);
      if (!mounted) return;
      setState(() {
        rows = results[0];
        historyEvents = results[1];
        loading = false;
      });
    } on Object {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final soil1 = rows.map((row) => (row['soil_1'] as num).toDouble()).toList();
    final soil2 = rows.map((row) => (row['soil_2'] as num).toDouble()).toList();
    final litres = rows
        .map((row) => (row['total_litres'] as num).toDouble())
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PageHeading(
          title: 'Analytics & history',
          subtitle: 'Persistent sensor, flow and irrigation records stored on this device.',
        ),
        const SizedBox(height: 18),
        ResponsiveGrid(
          columns: MediaQuery.sizeOf(context).width > 900 ? 3 : 1,
          children: [
            MetricCard(
              icon: Icons.speed_rounded,
              label: 'Current flow',
              value: _fieldCurrent(widget.data, 'flowRate')
                  ? '${widget.data.flowRate.toStringAsFixed(2)} L/min'
                  : '—',
              note: 'ESP32 measurement',
              color: const Color(0xFF0891B2),
            ),
            MetricCard(
              icon: Icons.opacity_rounded,
              label: 'Total water',
              value: _fieldCurrent(widget.data, 'totalLitres')
                  ? '${widget.data.deliveredToday.toStringAsFixed(3)} L'
                  : '—',
              note: 'ESP32 flow total',
              color: const Color(0xFF0EA5E9),
            ),
            MetricCard(
              icon: Icons.water_rounded,
              label: 'Available water',
              value: _fieldCurrent(widget.data, 'waterLevel')
                  ? '${widget.data.tankLevel}%'
                  : '—',
              note:
                  _fieldCurrent(widget.data, 'safeToRun') &&
                      !widget.data.safeToRun
                  ? 'Firmware blocks irrigation'
                  : 'Tank level telemetry',
              color: const Color(0xFF15966A),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            const Expanded(
              child: Text(
                'History range',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 1, label: Text('24h')),
                ButtonSegment(value: 7, label: Text('7d')),
                ButtonSegment(value: 30, label: Text('30d')),
              ],
              selected: {days},
              onSelectionChanged: (v) {
                setState(() => days = v.first);
                _load();
              },
            ),
            IconButton(
              onPressed: _load,
              tooltip: 'Refresh history',
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (!widget.historyAvailable)
          const InfoBanner(
            icon: Icons.storage_rounded,
            title: 'SQLite history unavailable',
            text: 'Persistent SQLite is enabled on Android, iOS, macOS, Windows and Linux. This web build currently has no SQLite browser storage adapter.',
          ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 850;
            return Flex(
              direction: wide ? Axis.horizontal : Axis.vertical,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExpandedIf(
                  enabled: wide,
                  child: ChartCard(
                    title: 'Soil moisture · stored readings',
                    child: rows.length >= 2
                        ? TrendChart(seriesA: soil1, seriesB: soil2)
                        : const Center(
                            child: Text(
                              'No sensor history for this period yet.',
                            ),
                          ),
                  ),
                ),
                SizedBox(width: wide ? 18 : 0, height: wide ? 0 : 18),
                ExpandedIf(
                  enabled: wide,
                  child: ChartCard(
                    title: 'Total litres · ESP32 readings',
                    child: litres.isNotEmpty
                        ? BarChart(values: litres)
                        : const Center(
                            child: Text('No flow history for this period yet.'),
                          ),
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Sensor history',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                      ),
                    ),
                  ),
                  if (loading)
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (rows.isEmpty)
                const Text(
                  'Readings will appear here after MQTT telemetry is received.',
                ),
              for (final row in rows.reversed.take(30))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${DateTime.fromMillisecondsSinceEpoch(row['timestamp_ms'] as int).toLocal()}',
                  ),
                  subtitle: Text(
                    'Tank ${row['water_level']}% · Soil ${row['soil_1']}% / ${row['soil_2']}% · Flow ${(row['flow_rate'] as num).toStringAsFixed(2)} L/min · ${(row['total_litres'] as num).toStringAsFixed(3)} L',
                  ),
                  trailing: Text(
                    'P1 ${row['pump_1'] == 1 ? 'ON' : 'OFF'}\nP2 ${row['pump_2'] == 1 ? 'ON' : 'OFF'}',
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Irrigation and safety events',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
              ),
              if (historyEvents.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: Text(
                    'Pump changes, mode changes and safety events appear here when telemetry confirms them.',
                  ),
                ),
              for (final event in historyEvents)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(event['title'] as String),
                  subtitle: Text(
                    '${DateTime.fromMillisecondsSinceEpoch(event['timestamp_ms'] as int).toLocal()} · ${event['details']}',
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class CropsPage extends StatelessWidget {
  const CropsPage({
    super.key,
    required this.data,
    required this.zones,
    required this.crops,
    required this.tank,
    required this.weather,
    required this.stale,
  });

  final FarmSnapshot data;
  final List<ZoneConfiguration> zones;
  final List<CropProfile> crops;
  final TankSettings tank;
  final LocalWeather? weather;
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final espTemperatureCurrent =
        _fieldCurrent(data, 'temperature') && !data.dhtError && !stale;
    final espHumidityCurrent =
        _fieldCurrent(data, 'humidity') && !data.dhtError && !stale;
    final weatherCurrent =
        weather != null &&
        DateTime.now().difference(weather!.updatedAt) <
            const Duration(hours: 4);
    final temperature = espTemperatureCurrent
        ? data.temperature
        : weatherCurrent
        ? weather!.temperature
        : null;
    final humidity = espHumidityCurrent
        ? data.humidity
        : weatherCurrent
        ? weather!.humidity.toDouble()
        : null;
    final weatherRainChance = weatherCurrent ? weather!.rainProbability : null;
    final waterPercent = _fieldCurrent(data, 'waterLevel') && !stale
        ? data.tankLevel.toDouble()
        : null;
    final availableLitres = tank.capacityLitres != null && waterPercent != null
        ? tank.capacityLitres! * waterPercent / 100
        : null;
    final usableLitres = availableLitres == null || tank.reserveLitres == null
        ? null
        : (availableLitres - tank.reserveLitres!)
              .clamp(0, double.infinity)
              .toDouble();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PageHeading(
          title: 'Crop health',
          subtitle:
              'Weather-based disease risk guidance for configured crop zones.',
        ),
        const SizedBox(height: 18),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.location_on_outlined,
                    color: Color(0xFF087A55),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      weatherCurrent
                          ? '${weather!.location}${weather!.region.isEmpty ? '' : ', ${weather!.region}'} · ${weather!.condition}'
                          : 'Local weather unavailable or out of date',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 18,
                runSpacing: 8,
                children: [
                  Text(
                    'Temperature (${espTemperatureCurrent
                        ? 'ESP32'
                        : weatherCurrent
                        ? 'weather'
                        : '—'}): ${temperature == null ? '—' : '${temperature.toStringAsFixed(1)} °C'}',
                  ),
                  Text(
                    'Humidity (${espHumidityCurrent
                        ? 'ESP32'
                        : weatherCurrent
                        ? 'weather'
                        : '—'}): ${humidity == null ? '—' : '${humidity.round()}%'}',
                  ),
                  Text(
                    'Rain chance: ${weatherRainChance == null ? '—' : '$weatherRainChance%'}',
                  ),
                  Text(
                    'Tank usable: ${usableLitres == null ? 'configure tank' : '${usableLitres.toStringAsFixed(1)} L'}',
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text(
                'Weather: Open-Meteo (CC BY 4.0). Risk is an environmental advisory, not a diagnosis; check plants for symptoms.',
                style: TextStyle(color: Color(0xFF64756F), height: 1.35),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (zones.where((zone) => zone.enabled).isEmpty)
          const InfoBanner(
            icon: Icons.eco_outlined,
            title: 'No crop zones enabled',
            text: 'Enable and configure a crop zone in Zone management to see its health guidance.',
          ),
        ResponsiveGrid(
          columns: MediaQuery.sizeOf(context).width >= 900 ? 2 : 1,
          children: zones.map((zone) {
            final crop = crops
                .where((item) => item.id == zone.cropProfileId)
                .firstOrNull;
            final hasSoil =
                !stale &&
                _fieldCurrent(
                  data,
                  zone.id == 1 ? 'soilMoisture1' : 'soilMoisture2',
                );
            final moisture = hasSoil && zone.id <= data.zones.length
                ? data.zones[zone.id - 1].moisture.toDouble()
                : null;
            final demand = estimateZoneWaterDemand(
              zone: zone,
              crop: crop,
              currentMoisture: moisture,
              temperatureC: temperature,
              tank: tank,
            );
            final rainDetected = _fieldCurrent(data, 'rainDetected') && !stale
                ? data.raining
                : weatherCurrent && weather!.precipitation > 0
                ? true
                : null;
            final assessments = crop == null
                ? const <DiseaseRiskAssessment>[]
                : assessCropDiseaseRisk(
                    cropName: crop.name,
                    context: CropHealthContext(
                      temperatureC: temperature,
                      humidityPercent: humidity,
                      currentMoisturePercent: moisture,
                      targetMoisturePercent: zone.moistureTarget,
                      rainDetected: rainDetected,
                      rainProbabilityPercent: weatherRainChance,
                      waterLevelPercent: waterPercent,
                      usableWaterLitres: usableLitres,
                      estimatedDemandLitres: demand,
                      hourlyForecast: weatherCurrent
                          ? weather!.hourlyForecast
                          : const [],
                      telemetryCurrent: temperature != null && humidity != null,
                    ),
                  );

            return AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const CircleAvatar(
                        backgroundColor: Color(0xFFE4F4EC),
                        child: Icon(
                          Icons.eco_rounded,
                          color: Color(0xFF087A55),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              zone.name,
                              style: const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              crop?.name ?? 'Crop not configured',
                              style: const TextStyle(color: Color(0xFF667870)),
                            ),
                          ],
                        ),
                      ),
                      StatusPill(
                        label: zone.enabled ? 'Enabled' : 'Disabled',
                        color: zone.enabled
                            ? const Color(0xFF087A55)
                            : Colors.grey,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  DetailRow(
                    label: 'Sensor / pump',
                    value: 'Sensor ${zone.id} / Pump ${zone.id}',
                  ),
                  DetailRow(
                    label: 'Current soil moisture',
                    value: moisture == null
                        ? (stale ? 'Stale reading' : 'Waiting for reading')
                        : '${moisture.round()}%',
                  ),
                  DetailRow(
                    label: 'Selected moisture target',
                    value: zone.moistureTarget == null
                        ? 'Not set'
                        : '${zone.moistureTarget!.round()}%',
                  ),
                  DetailRow(
                    label: 'Estimated water demand',
                    value: demand == null
                        ? 'Need live readings and zone settings'
                        : '${demand.toStringAsFixed(1)} L (estimate)',
                  ),
                  if (!zone.enabled) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'This zone is disabled; no disease-risk estimate is shown.',
                    ),
                  ] else if (crop == null) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Assign a crop profile to this zone to view crop-specific guidance.',
                    ),
                  ] else if (assessments.isEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      'No free-source disease-risk rule is configured for ${crop.name}. This crop is not scored.',
                    ),
                  ] else ...[
                    const Divider(height: 24),
                    for (final risk in assessments) ...[
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              risk.diseaseName,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          StatusPill(
                            label: diseaseRiskLabel(risk.level),
                            color: _diseaseRiskColor(risk.level),
                          ),
                        ],
                      ),
                      Text(
                        risk.scientificName,
                        style: const TextStyle(
                          color: Color(0xFF667870),
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(risk.summary),
                      if (risk.favorableForecastHours > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            '${risk.favorableForecastHours} favorable weather hours in the next 24 hours.',
                          ),
                        ),
                      if (risk.factors.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        for (final factor in risk.factors)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('•  '),
                                Expanded(
                                  child: Text(
                                    factor,
                                    style: const TextStyle(
                                      color: Color(0xFF52635D),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                      const SizedBox(height: 8),
                      Text(
                        'Rule source: ${risk.sourceName}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF64756F),
                        ),
                      ),
                      SelectableText(
                        risk.sourceUrl,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF087A55),
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

Color _diseaseRiskColor(DiseaseRiskLevel level) => switch (level) {
  DiseaseRiskLevel.low => const Color(0xFF087A55),
  DiseaseRiskLevel.watch => const Color(0xFFB87900),
  DiseaseRiskLevel.elevated => const Color(0xFFCC5C00),
  DiseaseRiskLevel.high => const Color(0xFFB3261E),
  DiseaseRiskLevel.unavailable => Colors.grey,
};

class AlertsPage extends StatelessWidget {
  const AlertsPage({
    super.key,
    required this.data,
    required this.events,
    required this.historyAvailable,
  });
  final FarmSnapshot data;
  final List<Map<String, Object?>> events;
  final bool historyAvailable;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PageHeading(
          title: 'Alerts',
          subtitle: 'Live safety state and persisted hardware events.',
        ),
        const SizedBox(height: 20),
        if (!data.connected)
          const InfoBanner(
            icon: Icons.cloud_off_rounded,
            title: 'MQTT disconnected',
            text: 'Pump commands are disabled until the ESP32 connection is restored.',
          ),
        if (_fieldCurrent(data, 'safeToRun') && !data.safeToRun)
          const InfoBanner(
            icon: Icons.warning_amber_rounded,
            title: 'Low water · irrigation blocked',
            text: 'The ESP32 telemetry reports safeToRun=false; pumps should remain off.',
          ),
        if (_fieldCurrent(data, 'waterLevel') &&
            _fieldCurrent(data, 'safeToRun') &&
            data.tankLevel < 20 &&
            data.safeToRun)
          const InfoBanner(
            icon: Icons.info_outline_rounded,
            title: '20% tank threshold mismatch',
            text: 'The tank is below 20%, but the checked-in firmware reports safeToRun. Verify that the matching firmware build is flashed.',
          ),
        if (_fieldCurrent(data, 'rainDetected') && data.raining)
          const InfoBanner(
            icon: Icons.umbrella_rounded,
            title: 'Rain detected',
            text: 'Rain is detected. The checked-in firmware blocks irrigation while rain is active; the status remains visible here.',
          ),
        if (data.dhtError)
          const InfoBanner(
            icon: Icons.sensors_off_rounded,
            title: 'DHT22 reading error',
            text: 'Temperature or humidity was null in the latest telemetry.',
          ),
        if (!historyAvailable)
          const InfoBanner(
            icon: Icons.storage_rounded,
            title: 'Local history unavailable',
            text: 'SQLite is not available on this app platform.',
          ),
        const SizedBox(height: 12),
        AppCard(
          child: Column(
            children: events.isEmpty
                ? const [
                    ListTile(
                      title: Text('No events recorded yet'),
                      subtitle: Text(
                        'Confirmed pump, mode, safety and connection changes will appear here.',
                      ),
                    ),
                  ]
                : events
                      .map(
                        (event) => ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 7,
                          ),
                          leading: CircleAvatar(
                            backgroundColor: const Color(0xFFE1F3EB),
                            child: Icon(
                              _eventIcon(event['event_type'] as String),
                              color: const Color(0xFF087A55),
                            ),
                          ),
                          title: Text(
                            event['title'] as String,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            '${event['details']}\n${DateTime.fromMillisecondsSinceEpoch(event['timestamp_ms'] as int).toLocal()}',
                          ),
                        ),
                      )
                      .toList(),
          ),
        ),
      ],
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.data});
  final FarmSnapshot data;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const PageHeading(
        title: 'Settings & integration',
        subtitle: 'Live broker status and firmware behavior; credentials are never displayed.',
      ),
      const SizedBox(height: 20),
      AppCard(
        child: Column(
          children: [
            DetailRow(label: 'MQTT broker', value: waterTraceHost),
            DetailRow(label: 'TLS port', value: '8883'),
            DetailRow(
              label: 'Telemetry topic',
              value: waterTraceTelemetryTopic,
            ),
            DetailRow(label: 'Command topic', value: waterTraceCommandTopic),
            DetailRow(
              label: 'Connection',
              value: data.connected ? 'Connected' : 'Disconnected',
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      const InfoBanner(
        icon: Icons.warning_amber_rounded,
        title: 'Tank threshold mismatch',
        text: 'Required project threshold: 20%. Supplied firmware threshold: 1%. The application reports the firmware state and does not claim 20% protection.',
      ),
      const SizedBox(height: 14),
      const InfoBanner(
        icon: Icons.umbrella_rounded,
        title: 'Rain policy',
        text: 'The checked-in firmware blocks irrigation while rain is active; allocation previews also suspend when rain policy is enabled.',
      ),
      const SizedBox(height: 14),
      const InfoBanner(
        icon: Icons.alt_route_rounded,
        title: 'Allocation mode',
        text: 'The app ranks zones and caps allocations to usable tank water. The ESP32 runs the two requested allocations sequentially under its safety and runtime limits.',
      ),
      const SizedBox(height: 14),
      const InfoBanner(
        icon: Icons.storage_rounded,
        title: 'Local history',
        text: 'SQLite stores telemetry and event history locally on native app platforms. Records remain available while the ESP32 is offline.',
      ),
    ],
  );
}

class PageHeading extends StatelessWidget {
  const PageHeading({super.key, required this.title, required this.subtitle});
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: MediaQuery.sizeOf(context).width < 500 ? 26 : 32,
                fontWeight: FontWeight.w900,
                letterSpacing: -.7,
                color: const Color(0xFF12382D),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: const TextStyle(fontSize: 15, color: Color(0xFF64756F)),
            ),
          ],
        ),
      ),
    ],
  );
}

class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(padding: padding, child: child),
  );
}

class RecommendationCard extends StatelessWidget {
  const RecommendationCard({super.key, required this.data});
  final FarmSnapshot data;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(22),
    decoration: BoxDecoration(
      gradient: const LinearGradient(
        colors: [Color(0xFF0E8060), Color(0xFF0B6652)],
      ),
      borderRadius: BorderRadius.circular(22),
    ),
    child: Row(
      children: [
        Container(
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: .15),
            borderRadius: BorderRadius.circular(18),
          ),
          child: const Icon(Icons.cloud_rounded, color: Colors.white, size: 32),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'ESP32 RAIN SENSOR',
                style: TextStyle(
                  color: Color(0xFFA7E7CF),
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                  letterSpacing: .7,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                _fieldCurrent(data, 'rainDetected')
                    ? (data.raining ? 'Rain detected' : 'No rain detected')
                    : 'Waiting for readings',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                _fieldCurrent(data, 'rainPercent')
                    ? '${data.rainPercent}% rain sensor reading. Rain does not currently inhibit irrigation in firmware.'
                    : 'Rain state and percentage appear here when telemetry arrives.',
                style: const TextStyle(color: Color(0xFFD8F1E7), height: 1.35),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class WeatherNow extends StatelessWidget {
  const WeatherNow({super.key, required this.data});
  final FarmSnapshot data;

  @override
  Widget build(BuildContext context) => AppCard(
    child: Row(
      children: [
        const Icon(Icons.wb_sunny_rounded, size: 52, color: Color(0xFFF6B81A)),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _fieldCurrent(data, 'temperature') && !data.dhtError
                    ? '${data.temperature.toStringAsFixed(1)}°C'
                    : '—',
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w900,
                ),
              ),
              Text(
                _fieldCurrent(data, 'humidity') && !data.dhtError
                    ? 'DHT22 · ESP32'
                    : 'DHT22 reading unavailable',
                style: TextStyle(color: Color(0xFF64756F)),
              ),
            ],
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              _fieldCurrent(data, 'humidity') && !data.dhtError
                  ? '${data.humidity.toStringAsFixed(1)}% humidity'
                  : '— humidity',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              _fieldCurrent(data, 'flowRate')
                  ? '${data.rainPercent}% rain sensor'
                  : '— rain sensor',
              style: const TextStyle(
                color: Color(0xFF4F79E7),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class ZoneSummary extends StatelessWidget {
  const ZoneSummary({super.key, required this.zone, required this.pumpOn});
  final ZoneData zone;
  final bool pumpOn;

  @override
  Widget build(BuildContext context) => AppCard(
    child: Row(
      children: [
        if (zone.live)
          MoistureRing(
            value: zone.moisture,
            color: Color(zone.colorValue),
            size: 82,
          ),
        const SizedBox(width: 18),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${zone.name} · ${zone.crop}',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 5),
              StatusPill(
                label: zone.live ? 'Live sensor' : 'No reading',
                color: zone.live
                    ? const Color(0xFF15966A)
                    : const Color(0xFFF59E0B),
              ),
              const SizedBox(height: 7),
              Text(
                zone.live
                    ? 'Hardware auto starts below 30% · Pump ${pumpOn ? 'ON' : 'OFF'}'
                    : 'Hardware auto starts below 30% · Pump ${pumpOn ? 'ON' : 'OFF'}',
                style: const TextStyle(color: Color(0xFF64756F)),
              ),
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: zone.live ? zone.moisture / 100 : null,
                minHeight: 7,
                borderRadius: BorderRadius.circular(8),
                color: Color(zone.colorValue),
                backgroundColor: const Color(0xFFE8EFEB),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class ZoneDetailCard extends StatelessWidget {
  const ZoneDetailCard({super.key, required this.zone, required this.pumpOn});
  final ZoneData zone;
  final bool pumpOn;

  @override
  Widget build(BuildContext context) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            CircleAvatar(
              backgroundColor: Color(zone.colorValue).withValues(alpha: .12),
              child: Icon(Icons.eco_rounded, color: Color(zone.colorValue)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '${zone.name} · ${zone.crop}',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            StatusPill(
              label: zone.live ? 'Live sensor' : 'No reading',
              color: zone.live
                  ? const Color(0xFF15966A)
                  : const Color(0xFFF59E0B),
            ),
          ],
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            MoistureRing(
              value: zone.moisture,
              color: Color(zone.colorValue),
              size: 105,
            ),
            const SizedBox(width: 24),
            Expanded(
              child: Column(
                children: [
                  DetailRow(
                    label: 'Current moisture',
                    value: zone.live ? '${zone.moisture}%' : 'No reading',
                  ),
                  const DetailRow(
                    label: 'Hardware auto start',
                    value: 'Below 30%',
                  ),
                  const DetailRow(
                    label: 'Automatic stop',
                    value: 'At or above 60%',
                  ),
                  DetailRow(label: 'Pump status', value: pumpOn ? 'ON' : 'OFF'),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        const Text(
          'Moisture history is available in Analytics after readings are stored.',
          style: TextStyle(color: Color(0xFF667870)),
        ),
      ],
    ),
  );
}

class PumpCard extends StatelessWidget {
  const PumpCard({
    super.key,
    required this.data,
    required this.onPump,
    required this.busy,
    required this.onEmergency,
    this.stale = false,
    this.simple = false,
  });
  final FarmSnapshot data;
  final ValueChanged<int> onPump;
  final bool busy;
  final VoidCallback onEmergency;
  final bool stale;
  final bool simple;

  @override
  Widget build(BuildContext context) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.settings_input_component_rounded,
              color: Color(0xFF087A55),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Zone pump control',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
            ),
            StatusPill(
              label: data.manualMode ? 'Manual' : 'Automatic',
              color: const Color(0xFF087A55),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          data.pumpControlAvailable
              ? 'Pump status is confirmed by ESP32 telemetry. Pump commands switch the firmware to manual mode.'
              : stale
              ? 'Telemetry is stale. Pump commands are disabled until a current reading arrives.'
              : data.connectionMessage ?? 'Pump control is unavailable until the ESP32 is connected and telemetry arrives.',
          style: const TextStyle(color: Color(0xFF64756F)),
        ),
        if (_fieldCurrent(data, 'safeToRun') && !data.safeToRun) ...[
          const SizedBox(height: 10),
          const InfoBanner(
            icon: Icons.warning_amber_rounded,
            title: 'Low water: irrigation blocked',
            text: 'The ESP32 reports unsafe tank level and should keep both pumps off.',
          ),
        ],
        if (_fieldCurrent(data, 'waterLevel') &&
            _fieldCurrent(data, 'safeToRun') &&
            data.tankLevel < 20 &&
            data.safeToRun) ...[
          const SizedBox(height: 10),
          const Text(
            'Below the requested 20% tank threshold. Firmware still reports safe because its current minimum is 1%.',
            style: TextStyle(color: Color(0xFF9A5B00)),
          ),
        ],
        const SizedBox(height: 14),
        for (final pump in [1, 2])
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Pump $pump · Zone $pump',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                StatusPill(
                  label: !_fieldCurrent(data, pump == 1 ? 'pump1' : 'pump2')
                      ? 'Unknown'
                      : (pump == 1 ? data.pump1On : data.pump2On)
                      ? 'ON'
                      : 'OFF',
                  color: !_fieldCurrent(data, pump == 1 ? 'pump1' : 'pump2')
                      ? const Color(0xFFF59E0B)
                      : (pump == 1 ? data.pump1On : data.pump2On)
                      ? const Color(0xFF15966A)
                      : const Color(0xFF667870),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed:
                      !data.pumpControlAvailable ||
                          !_fieldCurrent(data, pump == 1 ? 'pump1' : 'pump2') ||
                          stale ||
                          busy ||
                          (!((pump == 1 ? data.pump1On : data.pump2On)) &&
                              !data.safeToRun)
                      ? null
                      : () => onPump(pump),
                  child: Text(
                    (pump == 1 ? data.pump1On : data.pump2On)
                        ? 'Turn off'
                        : 'Turn on',
                  ),
                ),
              ],
            ),
          ),
        SizedBox(height: simple ? 4 : 8),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: data.connected ? onEmergency : null,
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('Emergency stop · both pumps'),
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFFB42318),
            ),
          ),
        ),
        if (!simple) ...[
          const SizedBox(height: 10),
          DetailRow(
            label: 'Flow rate',
            value: _fieldCurrent(data, 'flowRate')
                ? '${data.flowRate.toStringAsFixed(2)} L/min'
                : '—',
          ),
          DetailRow(
            label: 'Total water',
            value: _fieldCurrent(data, 'totalLitres')
                ? '${data.deliveredToday.toStringAsFixed(3)} L'
                : '—',
          ),
          DetailRow(
            label: 'Tank level',
            value: _fieldCurrent(data, 'waterLevel')
                ? '${data.tankLevel}%'
                : '—',
          ),
          DetailRow(
            label: 'Safety locks',
            value:
                'P1 ${data.autoLock1 ? 'active' : 'clear'} · P2 ${data.autoLock2 ? 'active' : 'clear'}',
          ),
        ],
      ],
    ),
  );
}

class SensorHealth extends StatelessWidget {
  const SensorHealth({super.key, required this.data});
  final FarmSnapshot data;

  @override
  Widget build(BuildContext context) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Sensor health',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
              ),
            ),
            StatusPill(
              label: data.connected ? 'MQTT live' : 'Demo mode',
              color: data.connected
                  ? const Color(0xFF15966A)
                  : const Color(0xFFF59E0B),
            ),
          ],
        ),
        const SizedBox(height: 12),
        for (final sensor in [
          'Zone 1 moisture',
          'DHT22',
          'Rain sensor',
          'Tank level',
          'Flow sensor',
        ])
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(
              Icons.check_circle_rounded,
              color: Color(0xFF15966A),
              size: 20,
            ),
            title: Text(sensor),
            trailing: const Text(
              'Healthy',
              style: TextStyle(
                color: Color(0xFF15966A),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
      ],
    ),
  );
}

class MetricCard extends StatelessWidget {
  const MetricCard({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.note,
    required this.color,
  });
  final IconData icon;
  final String label;
  final String value;
  final String note;
  final Color color;

  @override
  Widget build(BuildContext context) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: color.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color),
            ),
            const Spacer(),
            const Icon(Icons.more_horiz_rounded, color: Color(0xFF9AABA4)),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          label,
          style: const TextStyle(
            color: Color(0xFF667870),
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(fontSize: 25, fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 3),
        Text(
          note,
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    ),
  );
}

class ChartCard extends StatelessWidget {
  const ChartCard({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        const SizedBox(height: 16),
        SizedBox(height: 210, child: child),
      ],
    ),
  );
}

class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.label, required this.color});
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .11),
      borderRadius: BorderRadius.circular(99),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w800,
            fontSize: 12,
          ),
        ),
      ],
    ),
  );
}

class InfoBanner extends StatelessWidget {
  const InfoBanner({
    super.key,
    required this.icon,
    required this.title,
    required this.text,
  });
  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: const Color(0xFFE7F3FF),
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: const Color(0xFFCFE5FA)),
    ),
    child: Row(
      children: [
        Icon(icon, color: const Color(0xFF3674C8), size: 28),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 3),
              Text(
                text,
                style: const TextStyle(color: Color(0xFF4E6780), height: 1.4),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class DetailRow extends StatelessWidget {
  const DetailRow({super.key, required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: const TextStyle(color: Color(0xFF667870))),
        ),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w800)),
      ],
    ),
  );
}

class ResponsiveGrid extends StatelessWidget {
  const ResponsiveGrid({
    super.key,
    required this.columns,
    required this.children,
  });
  final int columns;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const gap = 16.0;
      final safeColumns = math.min(columns, children.length);
      final width = (box.maxWidth - gap * (safeColumns - 1)) / safeColumns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: children
            .map((child) => SizedBox(width: width, child: child))
            .toList(),
      );
    },
  );
}

class ExpandedIf extends StatelessWidget {
  const ExpandedIf({
    super.key,
    required this.enabled,
    required this.child,
    this.flex = 1,
  });
  final bool enabled;
  final int flex;
  final Widget child;

  @override
  Widget build(BuildContext context) => enabled
      ? Expanded(flex: flex, child: child)
      : SizedBox(width: double.infinity, child: child);
}

class MoistureRing extends StatelessWidget {
  const MoistureRing({
    super.key,
    required this.value,
    required this.color,
    required this.size,
  });
  final int value;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Stack(
      alignment: Alignment.center,
      children: [
        SizedBox.square(
          dimension: size,
          child: CircularProgressIndicator(
            value: value / 100,
            strokeWidth: 9,
            strokeCap: StrokeCap.round,
            color: color,
            backgroundColor: const Color(0xFFE7EEEA),
          ),
        ),
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$value%',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: size * .22,
              ),
            ),
            Text(
              'moisture',
              style: TextStyle(
                fontSize: size * .1,
                color: const Color(0xFF667870),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class TrendChart extends StatelessWidget {
  const TrendChart({super.key, required this.seriesA, this.seriesB});
  final List<num> seriesA;
  final List<num>? seriesB;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _TrendPainter(seriesA, seriesB),
    child: const SizedBox.expand(),
  );
}

class _TrendPainter extends CustomPainter {
  const _TrendPainter(this.a, this.b);
  final List<num> a;
  final List<num>? b;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = const Color(0xFFE6ECE9)
      ..strokeWidth = 1;
    for (var i = 1; i < 5; i++) {
      final y = size.height * i / 5;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    drawLine(canvas, size, a, const Color(0xFF15966A));
    if (b != null) drawLine(canvas, size, b!, const Color(0xFF27A5DF));
  }

  void drawLine(Canvas canvas, Size size, List<num> values, Color color) {
    if (values.isEmpty) return;
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final point = Offset(
        values.length == 1
            ? size.width / 2
            : i * size.width / (values.length - 1),
        size.height - values[i] / 80 * size.height,
      );
      i == 0
          ? path.moveTo(point.dx, point.dy)
          : path.lineTo(point.dx, point.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _TrendPainter oldDelegate) =>
      oldDelegate.a != a || oldDelegate.b != b;
}

class BarChart extends StatelessWidget {
  const BarChart({super.key, required this.values});
  final List<num> values;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _BarPainter(values), child: const SizedBox.expand());
}

class _BarPainter extends CustomPainter {
  const _BarPainter(this.values);
  final List<num> values;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final maxValue = math.max(1, values.reduce(math.max)).toDouble();
    final step = size.width / values.length;
    for (var i = 0; i < values.length; i++) {
      final height = values[i] / maxValue * (size.height - 20);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          i * step + step * .2,
          size.height - height,
          step * .58,
          height,
        ),
        const Radius.circular(6),
      );
      canvas.drawRRect(
        rect,
        Paint()
          ..color = i == values.length - 1
              ? const Color(0xFF087A55)
              : const Color(0xFF72CDA6),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _BarPainter oldDelegate) =>
      oldDelegate.values != values;
}
