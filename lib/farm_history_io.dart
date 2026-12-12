import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'farm_data.dart';
import 'water_allocation.dart';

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
      version: 2,
      onCreate: (db, version) async {
        await _createSchema(db);
        await _createAllocationSchema(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 1) await _createSchema(db);
        if (oldVersion < 2) await _createAllocationSchema(db);
      },
    );
  }

  Future<void> _createAllocationSchema(DatabaseExecutor db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS crop_profiles (
      id TEXT PRIMARY KEY, name TEXT NOT NULL, litres_per_m2 REAL, urgency REAL,
      updated_at_ms INTEGER NOT NULL)''');
    await db.execute(
      '''CREATE TABLE IF NOT EXISTS zone_configurations (
      id INTEGER PRIMARY KEY CHECK(id IN (1,2)), name TEXT NOT NULL,
      crop_profile_id TEXT NOT NULL, area_m2 REAL, moisture_target REAL,
      priority REAL, enabled INTEGER NOT NULL DEFAULT 0, updated_at_ms INTEGER NOT NULL)''',
    );
    await db.execute('''CREATE TABLE IF NOT EXISTS tank_settings (
      id INTEGER PRIMARY KEY CHECK(id=1), capacity_litres REAL, reserve_litres REAL,
      reference_temperature_c REAL NOT NULL, temperature_coefficient REAL NOT NULL,
      minimum_temperature_factor REAL NOT NULL, maximum_temperature_factor REAL NOT NULL,
      suspend_on_rain INTEGER NOT NULL, updated_at_ms INTEGER NOT NULL)''');
    await db.execute('''CREATE TABLE IF NOT EXISTS allocation_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT, timestamp_ms INTEGER NOT NULL,
      water_level REAL, temperature REAL, available_litres REAL, usable_litres REAL,
      total_demand_litres REAL NOT NULL, total_allocated_litres REAL NOT NULL,
      rain_detected INTEGER NOT NULL, status TEXT NOT NULL, reason TEXT)''');
    await db.execute('''CREATE TABLE IF NOT EXISTS allocation_zone_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT, allocation_id INTEGER NOT NULL,
      zone_id INTEGER NOT NULL, demand_litres REAL NOT NULL, priority_score REAL NOT NULL,
      allocated_litres REAL NOT NULL, runtime_seconds REAL,
      FOREIGN KEY(allocation_id) REFERENCES allocation_history(id))''');
    await db.execute('''CREATE TABLE IF NOT EXISTS water_consumption_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT, timestamp_ms INTEGER NOT NULL,
      zone_id INTEGER NOT NULL, allocated_litres REAL NOT NULL,
      delivered_litres REAL NOT NULL, difference_litres REAL NOT NULL,
      flow_rate REAL, runtime_seconds REAL, allocation_id INTEGER)''');
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('zone_configurations', {
      'id': 1,
      'name': 'Zone 1',
      'crop_profile_id': '',
      'enabled': 0,
      'updated_at_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.insert('zone_configurations', {
      'id': 2,
      'name': 'Zone 2',
      'crop_profile_id': '',
      'enabled': 0,
      'updated_at_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.insert('tank_settings', {
      'id': 1,
      'reference_temperature_c': 25,
      'temperature_coefficient': 0.02,
      'minimum_temperature_factor': 0.8,
      'maximum_temperature_factor': 1.5,
      'suspend_on_rain': 1,
      'updated_at_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.execute(
      'CREATE INDEX IF NOT EXISTS allocations_time_idx ON allocation_history(timestamp_ms)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS consumption_time_idx ON water_consumption_history(timestamp_ms)',
    );
  }

  Future<List<CropProfile>> loadCropProfiles() async => (await _db.query(
    'crop_profiles',
    orderBy: 'name',
  )).map(CropProfile.fromMap).toList();
  Future<List<ZoneConfiguration>> loadZoneConfigurations() async =>
      (await _db.query(
        'zone_configurations',
        orderBy: 'id',
      )).map(ZoneConfiguration.fromMap).toList();
  Future<TankSettings> loadTankSettings() async {
    final rows = await _db.query('tank_settings', where: 'id = 1', limit: 1);
    return TankSettings.fromMap(rows.single);
  }

  Future<void> saveCropProfile(CropProfile value) => _db.insert(
    'crop_profiles',
    {...value.toMap(), 'updated_at_ms': DateTime.now().millisecondsSinceEpoch},
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  Future<void> saveZoneConfiguration(ZoneConfiguration value) => _db.insert(
    'zone_configurations',
    {...value.toMap(), 'updated_at_ms': DateTime.now().millisecondsSinceEpoch},
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  Future<void> saveTankSettings(TankSettings value) =>
      _db.insert('tank_settings', {
        'id': 1,
        ...value.toMap(),
        'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
  Future<int> recordAllocation(
    AllocationPlan plan, {
    required double? waterLevel,
    required double? temperature,
    required bool rainDetected,
  }) async {
    return _db.transaction((txn) async {
      final id = await txn.insert('allocation_history', {
        'timestamp_ms': DateTime.now().millisecondsSinceEpoch,
        'water_level': waterLevel,
        'temperature': temperature,
        'available_litres': plan.availableLitres,
        'usable_litres': plan.usableLitres,
        'total_demand_litres': plan.totalDemandLitres,
        'total_allocated_litres': plan.totalAllocatedLitres,
        'rain_detected': rainDetected ? 1 : 0,
        'status': plan.suspended ? 'suspended' : 'preview',
        'reason': plan.reason,
      });
      for (final zone in plan.zones) {
        await txn.insert('allocation_zone_history', {
          'allocation_id': id,
          'zone_id': zone.zoneId,
          'demand_litres': zone.demandLitres,
          'priority_score': zone.priorityScore,
          'allocated_litres': zone.allocatedLitres,
          'runtime_seconds': zone.runtimeSeconds,
        });
      }
      return id;
    });
  }

  Future<void> recordWaterConsumption({
    required int zoneId,
    required double allocatedLitres,
    required double deliveredLitres,
    required double? flowRate,
    required double? runtimeSeconds,
    int? allocationId,
  }) => _db.insert('water_consumption_history', {
    'timestamp_ms': DateTime.now().millisecondsSinceEpoch,
    'zone_id': zoneId,
    'allocated_litres': allocatedLitres,
    'delivered_litres': deliveredLitres,
    'difference_litres': deliveredLitres - allocatedLitres,
    'flow_rate': flowRate,
    'runtime_seconds': runtimeSeconds,
    'allocation_id': allocationId,
  });

  Future<void> updateAllocationStatus(int id, String status) => _db.update(
    'allocation_history',
    {'status': status},
    where: 'id = ?',
    whereArgs: [id],
  );

  Future<List<Map<String, Object?>>> recentAllocations({int limit = 100}) => _db
      .query('allocation_history', orderBy: 'timestamp_ms DESC', limit: limit);

  Future<List<Map<String, Object?>>> recentWaterConsumption({
    int limit = 100,
  }) => _db.query(
    'water_consumption_history',
    orderBy: 'timestamp_ms DESC',
    limit: limit,
  );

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

  Future<double> previousWaterLitres(int zoneId) async {
    final rows = await _db.rawQuery(
      'SELECT COALESCE(SUM(delivered_litres), 0) AS total FROM water_consumption_history WHERE zone_id = ? AND timestamp_ms >= ?',
      [
        zoneId,
        DateTime.now()
            .subtract(const Duration(hours: 24))
            .millisecondsSinceEpoch,
      ],
    );
    return (rows.single['total'] as num?)?.toDouble() ?? 0;
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
