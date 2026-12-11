import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'farm_data.dart';

class FarmHistoryStore {
  FarmHistoryStore({this.databaseDirectory});

  bool get supported => true;
  final String? databaseDirectory;
  Database? _database;

  Future<void> open() async {
    if (_database != null) return;
    if (Platform.isWindows || Platform.isLinux) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    final root = databaseDirectory ?? await getDatabasesPath();
    _database = await openDatabase(
      path.join(root, 'water_trace_history.db'),
      version: 1,
      onCreate: (db, version) => _createSchema(db),
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 1) await _createSchema(db);
      },
    );
  }

  Future<void> _createSchema(DatabaseExecutor db) async {
    await db.execute('''
          CREATE TABLE IF NOT EXISTS sensor_readings (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp_ms INTEGER NOT NULL,
            water_level INTEGER NOT NULL,
            soil_1 INTEGER NOT NULL,
            soil_2 INTEGER NOT NULL,
            temperature REAL,
            humidity REAL,
            rain_percent INTEGER NOT NULL,
            rain_detected INTEGER NOT NULL,
            flow_rate REAL NOT NULL,
            total_litres REAL NOT NULL,
            pump_1 INTEGER NOT NULL,
            pump_2 INTEGER NOT NULL,
            manual_mode INTEGER NOT NULL,
            safe_to_run INTEGER NOT NULL,
            auto_lock_1 INTEGER NOT NULL,
            auto_lock_2 INTEGER NOT NULL
          )
        ''');
    await db.execute('''
          CREATE TABLE IF NOT EXISTS event_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp_ms INTEGER NOT NULL,
            event_type TEXT NOT NULL,
            title TEXT NOT NULL,
            details TEXT NOT NULL
          )
        ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS readings_time_idx ON sensor_readings(timestamp_ms)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS events_time_idx ON event_history(timestamp_ms)',
    );
  }

  Database get _db =>
      _database ?? (throw StateError('History store is not open'));

  Future<void> recordTelemetry(FarmSnapshot value) async {
    if (!value.hasTelemetry) return;
    final soil1 = value.zones.isNotEmpty ? value.zones[0].moisture : 0;
    final soil2 = value.zones.length > 1 ? value.zones[1].moisture : 0;
    await _db.insert('sensor_readings', {
      'timestamp_ms':
          (value.lastUpdated ?? DateTime.now()).millisecondsSinceEpoch,
      'water_level': value.tankLevel,
      'soil_1': soil1,
      'soil_2': soil2,
      'temperature': value.temperature,
      'humidity': value.humidity,
      'rain_percent': value.rainPercent,
      'rain_detected': value.raining ? 1 : 0,
      'flow_rate': value.flowRate,
      'total_litres': value.deliveredToday,
      'pump_1': value.pump1On ? 1 : 0,
      'pump_2': value.pump2On ? 1 : 0,
      'manual_mode': value.manualMode ? 1 : 0,
      'safe_to_run': value.safeToRun ? 1 : 0,
      'auto_lock_1': value.autoLock1 ? 1 : 0,
      'auto_lock_2': value.autoLock2 ? 1 : 0,
    });
  }

  Future<void> recordEvent(String type, String title, String details) async {
    await _db.insert('event_history', {
      'timestamp_ms': DateTime.now().millisecondsSinceEpoch,
      'event_type': type,
      'title': title,
      'details': details,
    });
  }

  Future<List<Map<String, Object?>>> recentReadings({int limit = 100}) =>
      _db.query('sensor_readings', orderBy: 'timestamp_ms DESC', limit: limit);

  Future<List<Map<String, Object?>>> recentEvents({int limit = 100}) =>
      _db.query('event_history', orderBy: 'timestamp_ms DESC', limit: limit);

  Future<List<Map<String, Object?>>> readingsSince(DateTime since) => _db.query(
    'sensor_readings',
    where: 'timestamp_ms >= ?',
    whereArgs: [since.millisecondsSinceEpoch],
    orderBy: 'timestamp_ms ASC',
  );

  Future<List<Map<String, Object?>>> eventsSince(DateTime since) => _db.query(
    'event_history',
    where: 'timestamp_ms >= ?',
    whereArgs: [since.millisecondsSinceEpoch],
    orderBy: 'timestamp_ms DESC',
  );

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
