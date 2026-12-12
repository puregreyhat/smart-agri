import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:smart_agri/farm_data.dart';
import 'package:smart_agri/farm_history.dart';
import 'package:smart_agri/mqtt_farm_service.dart';
import 'package:smart_agri/water_allocation.dart';

void main() {
  test(
    'SQLite keeps telemetry and events after closing and reopening',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'watertrace-history-',
      );
      final demo = DemoFarmService();
      final snapshot = applyTelemetry(await demo.read(), {
        'waterLevel': 63,
        'soilMoisture1': 22,
        'soilMoisture2': 58,
        'temperature': 27.4,
        'humidity': 64.1,
        'rainPercent': 12,
        'rainDetected': false,
        'flowRate': 1.2,
        'totalLitres': 3.456,
        'pump1': true,
        'pump2': false,
        'manualMode': false,
        'mode': 'auto',
        'safeToRun': true,
        'autoLock1': false,
        'autoLock2': false,
      });
      await demo.close();

      try {
        final first = FarmHistoryStore(databaseDirectory: directory.path);
        await first.open();
        await first.recordTelemetry(snapshot);
        await first.recordEvent(
          'irrigation',
          'Automatic irrigation started',
          'Pump 1 confirmed on.',
        );
        await first.close();

        final reopened = FarmHistoryStore(databaseDirectory: directory.path);
        await reopened.open();
        final readings = await reopened.readingsSince(
          DateTime.now().subtract(const Duration(minutes: 1)),
        );
        final events = await reopened.eventsSince(
          DateTime.now().subtract(const Duration(minutes: 1)),
        );
        expect(readings, hasLength(1));
        expect(readings.single['water_level'], 63);
        expect(readings.single['soil_1'], 22);
        expect(readings.single['total_litres'], 3.456);
        expect(readings.single['pump_1'], 1);
        expect(events, hasLength(1));
        expect(events.single['event_type'], 'irrigation');
        await reopened.close();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'SQLite persists zone, crop, tank, allocation and actual water history',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'watertrace-allocation-',
      );
      try {
        final store = FarmHistoryStore(databaseDirectory: directory.path);
        await store.open();
        await store.saveCropProfile(
          const CropProfile(
            id: 'custom-1',
            name: 'Custom crop',
            litresPerM2AtFullDeficit: 8,
            urgency: .7,
          ),
        );
        await store.saveZoneConfiguration(
          const ZoneConfiguration(
            id: 1,
            name: 'North bed',
            cropProfileId: 'custom-1',
            areaM2: 12,
            moistureTarget: 55,
            priority: .8,
            enabled: true,
          ),
        );
        await store.saveTankSettings(
          const TankSettings(capacityLitres: 500, reserveLitres: 50),
        );
        const allocation = AllocationPlan(
          availableLitres: 250,
          usableLitres: 200,
          temperatureFactor: 1,
          zones: [
            AllocationZoneResult(
              zoneId: 1,
              demandLitres: 30,
              priorityScore: 70,
              allocatedLitres: 30,
              runtimeSeconds: 900,
            ),
            AllocationZoneResult(
              zoneId: 2,
              demandLitres: 25,
              priorityScore: 60,
              allocatedLitres: 25,
              runtimeSeconds: 750,
            ),
          ],
          suspended: false,
          reason: null,
          suspendOnRain: true,
        );
        final allocationId = await store.recordAllocation(
          allocation,
          waterLevel: 50,
          temperature: 25,
          rainDetected: false,
        );
        await store.updateAllocationStatus(allocationId, 'requested');
        await store.recordWaterConsumption(
          zoneId: 1,
          allocatedLitres: 30,
          deliveredLitres: 29,
          flowRate: 2,
          runtimeSeconds: 870,
          allocationId: allocationId,
        );
        await store.close();

        final reopened = FarmHistoryStore(databaseDirectory: directory.path);
        await reopened.open();
        expect((await reopened.loadCropProfiles()).single.name, 'Custom crop');
        expect(
          (await reopened.loadZoneConfigurations()).first.name,
          'North bed',
        );
        expect((await reopened.loadTankSettings()).capacityLitres, 500);
        expect(
          (await reopened.recentAllocations()).single['status'],
          'requested',
        );
        expect(
          (await reopened.recentWaterConsumption()).single['difference_litres'],
          -1,
        );
        await reopened.close();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test('SQLite v1 migration preserves existing sensor rows', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final directory = await Directory.systemTemp.createTemp(
      'watertrace-migration-',
    );
    try {
      final legacy = await openDatabase(
        path.join(directory.path, 'water_trace_history.db'),
        version: 1,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE sensor_readings (id INTEGER PRIMARY KEY, timestamp_ms INTEGER NOT NULL)',
          );
          await db.insert('sensor_readings', {'id': 17, 'timestamp_ms': 1234});
          await db.execute(
            'CREATE TABLE event_history (id INTEGER PRIMARY KEY, timestamp_ms INTEGER NOT NULL, event_type TEXT NOT NULL, title TEXT NOT NULL, details TEXT NOT NULL)',
          );
        },
      );
      await legacy.close();
      final store = FarmHistoryStore(databaseDirectory: directory.path);
      await store.open();
      expect((await store.recentReadings()).single['id'], 17);
      expect((await store.loadZoneConfigurations()).length, 2);
      await store.close();
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
