import 'package:flutter_test/flutter_test.dart';
import 'package:smart_agri/water_allocation.dart';

ZoneConfiguration zone(int id, {double priority = .5, bool enabled = true}) =>
    ZoneConfiguration(
      id: id,
      name: 'Zone $id',
      cropProfileId: 'crop',
      areaM2: 10,
      moistureTarget: 60,
      priority: priority,
      enabled: enabled,
    );

AllocationZoneInput input(
  int id, {
  double priority = .5,
  double moisture = 40,
  double previous = 0,
  bool enabled = true,
}) => AllocationZoneInput(
  configuration: zone(id, priority: priority, enabled: enabled),
  crop: const CropProfile(
    id: 'crop',
    name: 'Calibrated',
    litresPerM2AtFullDeficit: 10,
    urgency: .5,
  ),
  currentMoisture: moisture,
  previousWaterLitres: previous,
);

AllocationPlan plan({
  double capacity = 1000,
  double reserve = 100,
  double level = 50,
  double temperature = 25,
  bool? rain = false,
  double flow = 2,
  AllocationZoneInput? first,
  AllocationZoneInput? second,
}) => calculateAllocation(
  zones: [first ?? input(1), second ?? input(2)],
  tank: TankSettings(capacityLitres: capacity, reserveLitres: reserve),
  waterLevelPercent: level,
  temperatureC: temperature,
  rainDetected: rain,
  flowRateLitresPerMinute: flow,
);

void main() {
  test('computes available and reserve-protected water', () {
    final result = plan();
    expect(result.availableLitres, 500);
    expect(result.usableLitres, 400);
  });

  test('calculates deficit, crop demand, temperature factor, and runtime', () {
    final result = plan(temperature: 35, first: input(1, moisture: 40));
    expect(result.temperatureFactor, closeTo(1.2, 1e-9));
    expect(result.zones[0].demandLitres, closeTo(24, 1e-9));
    expect(result.zones[0].runtimeSeconds, closeTo(720, 1e-9));
  });

  test(
    'allocates limited water by score without exceeding demand or supply',
    () {
      final result = plan(
        capacity: 100,
        reserve: 0,
        level: 20,
        first: input(1, priority: .1, moisture: 40),
        second: input(2, priority: .9, moisture: 40),
      );
      expect(
        result.totalAllocatedLitres,
        lessThanOrEqualTo(result.usableLitres!),
      );
      expect(
        result.zones[0].allocatedLitres,
        lessThanOrEqualTo(result.zones[0].demandLitres),
      );
      expect(result.zones[1].allocatedLitres, greaterThan(0));
      expect(
        result.zones[1].priorityScore,
        greaterThan(result.zones[0].priorityScore),
      );
    },
  );

  test(
    'supports partial allocation and never exceeds the available amount',
    () {
      final result = plan(
        capacity: 100,
        reserve: 0,
        level: 10,
        first: input(1, priority: .9, moisture: 40),
        second: input(2, priority: .1, moisture: 40),
      );
      expect(result.zones[0].allocatedLitres, 10);
      expect(result.zones[1].allocatedLitres, 0);
      expect(result.totalAllocatedLitres, 10);
      expect(
        result.totalAllocatedLitres,
        lessThanOrEqualTo(result.usableLitres!),
      );
    },
  );

  test('rain suspends allocation and reports reason', () {
    final result = plan(rain: true);
    expect(result.suspended, isTrue);
    expect(result.totalAllocatedLitres, 0);
    expect(result.reason, contains('Rain detected'));
  });

  test('rain policy can be configured to allow allocation while raining', () {
    final result = calculateAllocation(
      zones: [input(1), input(2)],
      tank: const TankSettings(
        capacityLitres: 1000,
        reserveLitres: 0,
        suspendOnRain: false,
      ),
      waterLevelPercent: 50,
      temperatureC: 25,
      rainDetected: true,
      flowRateLitresPerMinute: 2,
    );
    expect(result.suspended, isFalse);
    expect(allocationCommandPayload(result), contains('"suspendOnRain":false'));
  });

  test('reserve protection can leave no usable water', () {
    final result = plan(capacity: 100, reserve: 60, level: 50);
    expect(result.availableLitres, 50);
    expect(result.usableLitres, 0);
    expect(result.totalAllocatedLitres, 0);
  });

  test('disabled zones receive no demand or allocation', () {
    final result = plan(first: input(1, enabled: false));
    expect(result.zones[0].demandLitres, 0);
    expect(result.zones[0].allocatedLitres, 0);
  });

  test('previous consumption reduces water-use urgency', () {
    final dry = plan(first: input(1, previous: 0));
    final watered = plan(first: input(1, previous: 100));
    expect(
      dry.zones[0].priorityScore,
      greaterThan(watered.zones[0].priorityScore),
    );
  });

  test('allocation command carries the two zone amounts', () {
    final result = plan();
    expect(allocationCommandPayload(result), contains('"mode":"allocation"'));
    expect(allocationCommandPayload(result), contains('"allocation1":'));
    expect(allocationCommandPayload(result), contains('"allocation2":'));
  });

  test('execution requires current MQTT and firmware water safety', () {
    final result = plan();
    bool allowed({
      bool connected = true,
      bool safe = true,
      bool raining = false,
    }) => canExecuteAllocation(
      plan: result,
      connected: connected,
      safeToRun: safe,
      raining: raining,
      stale: false,
      busy: false,
    );
    expect(allowed(), isTrue);
    expect(allowed(connected: false), isFalse);
    expect(allowed(safe: false), isFalse);
    expect(allowed(raining: true), isFalse);
  });
}
