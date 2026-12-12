import 'dart:math' as math;

// Generic startup estimates are used so growers do not need to enter
// agronomy-specific coefficients. Replace these with locally measured values
// if calibration data becomes available.
const double appDefaultCropDemandK = 10.0;
const double appDefaultCropUrgency = 0.5;

class CropProfile {
  const CropProfile({
    required this.id,
    required this.name,
    this.litresPerM2AtFullDeficit = appDefaultCropDemandK,
    this.urgency = appDefaultCropUrgency,
  });

  final String id;
  final String name;

  /// User-calibrated L/m² at 100 percentage points of soil-moisture deficit.
  final double? litresPerM2AtFullDeficit;

  /// User-configured crop urgency normalized to [0, 1].
  final double? urgency;

  double get effectiveK => litresPerM2AtFullDeficit ?? appDefaultCropDemandK;
  double get effectiveUrgency => urgency ?? appDefaultCropUrgency;

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'litres_per_m2': litresPerM2AtFullDeficit,
    'urgency': urgency,
  };

  factory CropProfile.fromMap(Map<String, Object?> row) => CropProfile(
    id: row['id'] as String,
    name: row['name'] as String,
    litresPerM2AtFullDeficit: (row['litres_per_m2'] as num?)?.toDouble(),
    urgency: (row['urgency'] as num?)?.toDouble(),
  );
}

class ZoneConfiguration {
  const ZoneConfiguration({
    required this.id,
    required this.name,
    required this.cropProfileId,
    required this.areaM2,
    required this.moistureTarget,
    required this.priority,
    required this.enabled,
  });

  final int id;
  final String name;
  final String cropProfileId;
  final double? areaM2;
  final double? moistureTarget;

  /// Normalized user priority [0, 1].
  final double? priority;
  final bool enabled;

  String get sensorName => 'Sensor $id';
  String get pumpName => 'Pump $id';

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'crop_profile_id': cropProfileId,
    'area_m2': areaM2,
    'moisture_target': moistureTarget,
    'priority': priority,
    'enabled': enabled ? 1 : 0,
  };

  factory ZoneConfiguration.fromMap(Map<String, Object?> row) =>
      ZoneConfiguration(
        id: row['id'] as int,
        name: row['name'] as String,
        cropProfileId: row['crop_profile_id'] as String,
        areaM2: (row['area_m2'] as num?)?.toDouble(),
        moistureTarget: (row['moisture_target'] as num?)?.toDouble(),
        priority: (row['priority'] as num?)?.toDouble(),
        enabled: row['enabled'] == 1,
      );
}

class TankSettings {
  const TankSettings({
    required this.capacityLitres,
    required this.reserveLitres,
    this.referenceTemperatureC = 25,
    this.temperatureCoefficient = 0.02,
    this.minimumTemperatureFactor = 0.8,
    this.maximumTemperatureFactor = 1.5,
    this.suspendOnRain = true,
  });

  final double? capacityLitres;
  final double? reserveLitres;
  final double referenceTemperatureC;
  final double temperatureCoefficient;
  final double minimumTemperatureFactor;
  final double maximumTemperatureFactor;
  final bool suspendOnRain;

  Map<String, Object?> toMap() => {
    'capacity_litres': capacityLitres,
    'reserve_litres': reserveLitres,
    'reference_temperature_c': referenceTemperatureC,
    'temperature_coefficient': temperatureCoefficient,
    'minimum_temperature_factor': minimumTemperatureFactor,
    'maximum_temperature_factor': maximumTemperatureFactor,
    'suspend_on_rain': suspendOnRain ? 1 : 0,
  };

  factory TankSettings.fromMap(Map<String, Object?> row) => TankSettings(
    capacityLitres: (row['capacity_litres'] as num?)?.toDouble(),
    reserveLitres: (row['reserve_litres'] as num?)?.toDouble(),
    referenceTemperatureC:
        (row['reference_temperature_c'] as num?)?.toDouble() ?? 25,
    temperatureCoefficient:
        (row['temperature_coefficient'] as num?)?.toDouble() ?? 0.02,
    minimumTemperatureFactor:
        (row['minimum_temperature_factor'] as num?)?.toDouble() ?? 0.8,
    maximumTemperatureFactor:
        (row['maximum_temperature_factor'] as num?)?.toDouble() ?? 1.5,
    suspendOnRain: row['suspend_on_rain'] != 0,
  );
}

class AllocationZoneInput {
  const AllocationZoneInput({
    required this.configuration,
    required this.crop,
    required this.currentMoisture,
    required this.previousWaterLitres,
  });

  final ZoneConfiguration configuration;
  final CropProfile? crop;
  final double? currentMoisture;
  final double previousWaterLitres;
}

class AllocationZoneResult {
  const AllocationZoneResult({
    required this.zoneId,
    required this.demandLitres,
    required this.priorityScore,
    required this.allocatedLitres,
    required this.runtimeSeconds,
  });

  final int zoneId;
  final double demandLitres;
  final double priorityScore;
  final double allocatedLitres;
  final double? runtimeSeconds;
}

class AllocationPlan {
  const AllocationPlan({
    required this.availableLitres,
    required this.usableLitres,
    required this.temperatureFactor,
    required this.zones,
    required this.suspended,
    required this.reason,
    required this.suspendOnRain,
  });

  final double? availableLitres;
  final double? usableLitres;
  final double? temperatureFactor;
  final List<AllocationZoneResult> zones;
  final bool suspended;
  final String? reason;
  final bool suspendOnRain;

  double get totalDemandLitres =>
      zones.fold(0, (sum, zone) => sum + zone.demandLitres);
  double get totalAllocatedLitres =>
      zones.fold(0, (sum, zone) => sum + zone.allocatedLitres);
  bool get ready => !suspended && usableLitres != null;
}

double clamp01(double value) => value.clamp(0.0, 1.0).toDouble();

double temperatureAdjustmentFactor(TankSettings tank, double temperatureC) =>
    (1 +
            tank.temperatureCoefficient *
                (temperatureC - tank.referenceTemperatureC))
        .clamp(tank.minimumTemperatureFactor, tank.maximumTemperatureFactor)
        .toDouble();

double? estimateZoneWaterDemand({
  required ZoneConfiguration zone,
  required CropProfile? crop,
  required double? currentMoisture,
  required double? temperatureC,
  required TankSettings tank,
}) {
  if (!zone.enabled ||
      crop == null ||
      zone.areaM2 == null ||
      zone.areaM2! <= 0 ||
      zone.moistureTarget == null ||
      currentMoisture == null ||
      temperatureC == null ||
      !temperatureC.isFinite) {
    return null;
  }
  final deficit = math.max(0.0, zone.moistureTarget! - currentMoisture);
  return crop.effectiveK *
      zone.areaM2! *
      deficit /
      100 *
      temperatureAdjustmentFactor(tank, temperatureC);
}

AllocationPlan calculateAllocation({
  required List<AllocationZoneInput> zones,
  required TankSettings tank,
  required double? waterLevelPercent,
  required double? temperatureC,
  required bool? rainDetected,
  required double? flowRateLitresPerMinute,
}) {
  if (zones.length != 2 ||
      zones[0].configuration.id != 1 ||
      zones[1].configuration.id != 2) {
    throw ArgumentError(
      'Allocation requires Zone 1 and Zone 2 in hardware order.',
    );
  }
  AllocationPlan suspended(
    String reason, {
    double? available,
    double? usable,
    double? factor,
  }) => AllocationPlan(
    availableLitres: available,
    usableLitres: usable,
    temperatureFactor: factor,
    zones: [
      for (final zone in zones)
        AllocationZoneResult(
          zoneId: zone.configuration.id,
          demandLitres: 0,
          priorityScore: 0,
          allocatedLitres: 0,
          runtimeSeconds: null,
        ),
    ],
    suspended: true,
    reason: reason,
    suspendOnRain: tank.suspendOnRain,
  );

  if (tank.capacityLitres == null ||
      tank.capacityLitres! <= 0 ||
      tank.reserveLitres == null ||
      tank.reserveLitres! < 0) {
    return suspended('Enter valid tank capacity and reserve settings.');
  }
  if (waterLevelPercent == null ||
      !waterLevelPercent.isFinite ||
      waterLevelPercent < 0 ||
      waterLevelPercent > 100) {
    return suspended('A valid current tank level is required.');
  }
  final available = tank.capacityLitres! * waterLevelPercent / 100;
  final usable = math.max(0.0, available - tank.reserveLitres!);
  if (rainDetected == null) {
    return suspended(
      'Rain status is unavailable.',
      available: available,
      usable: usable,
    );
  }
  if (tank.suspendOnRain && rainDetected) {
    return suspended(
      'Rain detected; rain policy suspends irrigation.',
      available: available,
      usable: usable,
    );
  }
  if (temperatureC == null || !temperatureC.isFinite) {
    return suspended(
      'A valid temperature reading is required.',
      available: available,
      usable: usable,
    );
  }

  final factor = temperatureAdjustmentFactor(tank, temperatureC);
  final calculated =
      <({AllocationZoneInput input, double demand, double score})>[];
  for (final input in zones) {
    final c = input.configuration;
    if (!c.enabled) {
      calculated.add((input: input, demand: 0, score: 0));
      continue;
    }
    final crop = input.crop;
    if (c.areaM2 == null ||
        c.areaM2! <= 0 ||
        c.moistureTarget == null ||
        c.moistureTarget! < 0 ||
        c.moistureTarget! > 100 ||
        c.priority == null ||
        c.priority! < 0 ||
        c.priority! > 1 ||
        input.currentMoisture == null ||
        input.currentMoisture! < 0 ||
        input.currentMoisture! > 100 ||
        crop == null ||
        crop.effectiveK < 0 ||
        crop.effectiveUrgency < 0 ||
        crop.effectiveUrgency > 1) {
      return suspended(
        'Complete Zone ${c.id} settings and calibrated crop profile.',
        available: available,
        usable: usable,
        factor: factor,
      );
    }
    final deficit = math.max(0.0, c.moistureTarget! - input.currentMoisture!);
    final demand = estimateZoneWaterDemand(
      zone: c,
      crop: crop,
      currentMoisture: input.currentMoisture,
      temperatureC: temperatureC,
      tank: tank,
    )!;
    final useUrgency = demand <= 0
        ? 0.0
        : clamp01(1 - input.previousWaterLitres / demand);
    final score =
        100 *
        (0.50 * (deficit / 100) +
            0.25 * crop.effectiveUrgency +
            0.15 * useUrgency +
            0.10 * c.priority!);
    calculated.add((input: input, demand: demand, score: score));
  }

  final results = <AllocationZoneResult>[];
  var remaining = usable;
  final ranked = [...calculated]
    ..sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0
          ? byScore
          : a.input.configuration.id.compareTo(b.input.configuration.id);
    });
  for (final item in ranked) {
    final allocation = math.min(item.demand, remaining);
    remaining -= allocation;
    results.add(
      AllocationZoneResult(
        zoneId: item.input.configuration.id,
        demandLitres: item.demand,
        priorityScore: item.score,
        allocatedLitres: allocation,
        runtimeSeconds:
            allocation > 0 &&
                flowRateLitresPerMinute != null &&
                flowRateLitresPerMinute > 0
            ? allocation / flowRateLitresPerMinute * 60
            : null,
      ),
    );
  }
  results.sort((a, b) => a.zoneId.compareTo(b.zoneId));
  return AllocationPlan(
    availableLitres: available,
    usableLitres: usable,
    temperatureFactor: factor,
    zones: results,
    suspended: false,
    reason: usable <= 0 ? 'Reserve protection leaves no usable water.' : null,
    suspendOnRain: tank.suspendOnRain,
  );
}

double deliveredLitres(double flowRateLitresPerMinute, double runtimeSeconds) =>
    flowRateLitresPerMinute * runtimeSeconds / 60;

String allocationCommandPayload(AllocationPlan plan) {
  if (!plan.ready || plan.suspended || plan.totalAllocatedLitres <= 0) {
    throw StateError('Allocation is not ready to execute.');
  }
  final zone1 = plan.zones.firstWhere((zone) => zone.zoneId == 1);
  final zone2 = plan.zones.firstWhere((zone) => zone.zoneId == 2);
  return '{"mode":"allocation","allocation1":${zone1.allocatedLitres.toStringAsFixed(3)},"allocation2":${zone2.allocatedLitres.toStringAsFixed(3)},"suspendOnRain":${plan.suspendOnRain}}';
}

bool canExecuteAllocation({
  required AllocationPlan? plan,
  required bool connected,
  required bool safeToRun,
  required bool raining,
  required bool stale,
  required bool busy,
}) =>
    plan != null &&
    plan.ready &&
    plan.totalAllocatedLitres > 0 &&
    connected &&
    safeToRun &&
    (!raining || !plan.suspendOnRain) &&
    !stale &&
    !busy;
