import 'dart:async';

class ZoneData {
  const ZoneData({
    required this.name,
    required this.crop,
    required this.moisture,
    required this.target,
    required this.litresNeeded,
    required this.colorValue,
    this.live = true,
  });

  final String name;
  final String crop;
  final int moisture;
  final int target;
  final double litresNeeded;
  final int colorValue;
  final bool live;

  ZoneData copyWith({int? moisture, bool? live}) => ZoneData(
    name: name,
    crop: crop,
    moisture: moisture ?? this.moisture,
    target: target,
    litresNeeded: litresNeeded,
    colorValue: colorValue,
    live: live ?? this.live,
  );
}

class FarmSnapshot {
  const FarmSnapshot({
    required this.zones,
    required this.temperature,
    required this.humidity,
    required this.rainProbability,
    required this.tankLevel,
    required this.flowRate,
    required this.deliveredToday,
    required this.dailyBudget,
    required this.pumpOn,
    this.pump1On = false,
    this.pump2On = false,
    this.solenoidOn = false,
    this.soilRaw = 0,
    this.waterLevelRaw = 0,
    this.flowPulses = 0,
    this.sampleIntervalMs = 2000,
    this.raining = false,
    this.rainPercent = 0,
    this.manualMode = false,
    this.allocationMode = false,
    this.allocationStatus = 'idle',
    this.allocatedLitres1 = 0,
    this.allocatedLitres2 = 0,
    this.zone1DeliveredLitres = 0,
    this.zone2DeliveredLitres = 0,
    this.safeToRun = false,
    this.autoLock1 = false,
    this.autoLock2 = false,
    this.hasTelemetry = false,
    this.dhtError = false,
    this.telemetryErrors = const [],
    this.connected = false,
    this.pumpControlAvailable = false,
    this.connectionMessage,
    this.lastUpdated,
  });

  final List<ZoneData> zones;
  final double temperature;
  final double humidity;
  final int rainProbability;
  final int tankLevel;
  final double flowRate;
  final double deliveredToday;
  final double dailyBudget;
  final bool pumpOn;
  final bool pump1On;
  final bool pump2On;
  final bool solenoidOn;
  final int soilRaw;
  final int waterLevelRaw;
  final int flowPulses;
  final int sampleIntervalMs;
  final bool raining;
  final int rainPercent;
  final bool manualMode;
  final bool allocationMode;
  final String allocationStatus;
  final double allocatedLitres1;
  final double allocatedLitres2;
  final double zone1DeliveredLitres;
  final double zone2DeliveredLitres;
  final bool safeToRun;
  final bool autoLock1;
  final bool autoLock2;
  final bool hasTelemetry;
  final bool dhtError;
  final List<String> telemetryErrors;
  final bool connected;
  final bool pumpControlAvailable;
  final String? connectionMessage;
  final DateTime? lastUpdated;

  FarmSnapshot copyWith({
    List<ZoneData>? zones,
    double? temperature,
    double? humidity,
    int? tankLevel,
    double? flowRate,
    double? deliveredToday,
    bool? pumpOn,
    bool? pump1On,
    bool? pump2On,
    bool? solenoidOn,
    int? soilRaw,
    int? waterLevelRaw,
    int? flowPulses,
    int? sampleIntervalMs,
    bool? raining,
    int? rainPercent,
    bool? manualMode,
    bool? allocationMode,
    String? allocationStatus,
    double? allocatedLitres1,
    double? allocatedLitres2,
    double? zone1DeliveredLitres,
    double? zone2DeliveredLitres,
    bool? safeToRun,
    bool? autoLock1,
    bool? autoLock2,
    bool? hasTelemetry,
    bool? dhtError,
    List<String>? telemetryErrors,
    bool? connected,
    bool? pumpControlAvailable,
    String? connectionMessage,
    bool clearConnectionMessage = false,
    DateTime? lastUpdated,
  }) => FarmSnapshot(
    zones: zones ?? this.zones,
    temperature: temperature ?? this.temperature,
    humidity: humidity ?? this.humidity,
    rainProbability: rainProbability,
    tankLevel: tankLevel ?? this.tankLevel,
    flowRate: flowRate ?? this.flowRate,
    deliveredToday: deliveredToday ?? this.deliveredToday,
    dailyBudget: dailyBudget,
    pumpOn: pumpOn ?? this.pumpOn,
    pump1On: pump1On ?? this.pump1On,
    pump2On: pump2On ?? this.pump2On,
    solenoidOn: solenoidOn ?? this.solenoidOn,
    soilRaw: soilRaw ?? this.soilRaw,
    waterLevelRaw: waterLevelRaw ?? this.waterLevelRaw,
    flowPulses: flowPulses ?? this.flowPulses,
    sampleIntervalMs: sampleIntervalMs ?? this.sampleIntervalMs,
    raining: raining ?? this.raining,
    rainPercent: rainPercent ?? this.rainPercent,
    manualMode: manualMode ?? this.manualMode,
    allocationMode: allocationMode ?? this.allocationMode,
    allocationStatus: allocationStatus ?? this.allocationStatus,
    allocatedLitres1: allocatedLitres1 ?? this.allocatedLitres1,
    allocatedLitres2: allocatedLitres2 ?? this.allocatedLitres2,
    zone1DeliveredLitres: zone1DeliveredLitres ?? this.zone1DeliveredLitres,
    zone2DeliveredLitres: zone2DeliveredLitres ?? this.zone2DeliveredLitres,
    safeToRun: safeToRun ?? this.safeToRun,
    autoLock1: autoLock1 ?? this.autoLock1,
    autoLock2: autoLock2 ?? this.autoLock2,
    hasTelemetry: hasTelemetry ?? this.hasTelemetry,
    dhtError: dhtError ?? this.dhtError,
    telemetryErrors: telemetryErrors ?? this.telemetryErrors,
    connected: connected ?? this.connected,
    pumpControlAvailable: pumpControlAvailable ?? this.pumpControlAvailable,
    connectionMessage: clearConnectionMessage
        ? null
        : connectionMessage ?? this.connectionMessage,
    lastUpdated: lastUpdated ?? this.lastUpdated,
  );
}

abstract interface class FarmService {
  bool get persistHistory;
  Stream<FarmSnapshot> get updates;
  Future<FarmSnapshot> read();
  Future<bool> setPump(int pump, bool running);
  Future<bool> setMode(bool manual);
  Future<bool> emergencyStop();
  Future<bool> runAllocation(String payload);
  Future<void> close();
}

class DemoFarmService implements FarmService {
  @override
  bool get persistHistory => false;

  FarmSnapshot _snapshot = FarmSnapshot(
    zones: const [
      ZoneData(
        name: 'Zone 1',
        crop: 'Tomato',
        moisture: 32,
        target: 25,
        litresNeeded: 0,
        colorValue: 0xFF15966A,
      ),
      ZoneData(
        name: 'Zone 2',
        crop: 'Chilli',
        moisture: 41,
        target: 25,
        litresNeeded: 0,
        colorValue: 0xFFF59E0B,
      ),
    ],
    temperature: 28,
    humidity: 52,
    rainProbability: 0,
    tankLevel: 80,
    flowRate: 0,
    deliveredToday: 0,
    dailyBudget: 0,
    pumpOn: false,
    safeToRun: true,
    connected: true,
    pumpControlAvailable: true,
    hasTelemetry: true,
    lastUpdated: DateTime.now(),
  );

  final _updates = StreamController<FarmSnapshot>.broadcast();

  @override
  Stream<FarmSnapshot> get updates => _updates.stream;

  @override
  Future<FarmSnapshot> read() async => _snapshot;

  @override
  Future<bool> setPump(int pump, bool running) async {
    _snapshot = _snapshot.copyWith(
      pump1On: pump == 1 ? running : _snapshot.pump1On,
      pump2On: pump == 2 ? running : _snapshot.pump2On,
      pumpOn: pump == 1
          ? running || _snapshot.pump2On
          : running || _snapshot.pump1On,
    );
    _updates.add(_snapshot);
    return true;
  }

  @override
  Future<bool> setMode(bool manual) async {
    _snapshot = _snapshot.copyWith(manualMode: manual);
    _updates.add(_snapshot);
    return true;
  }

  @override
  Future<bool> emergencyStop() async {
    _snapshot = _snapshot.copyWith(
      pump1On: false,
      pump2On: false,
      pumpOn: false,
    );
    _updates.add(_snapshot);
    return true;
  }

  @override
  Future<bool> runAllocation(String payload) async {
    _snapshot = _snapshot.copyWith(manualMode: false, allocationMode: true);
    _updates.add(_snapshot);
    return true;
  }

  @override
  Future<void> close() async => _updates.close();
}
