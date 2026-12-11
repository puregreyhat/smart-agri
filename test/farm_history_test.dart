import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_agri/farm_data.dart';
import 'package:smart_agri/farm_history.dart';
import 'package:smart_agri/mqtt_farm_service.dart';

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
}
