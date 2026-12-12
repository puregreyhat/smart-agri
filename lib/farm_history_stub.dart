import 'farm_data.dart';
import 'water_allocation.dart';

class FarmHistoryStore {
  FarmHistoryStore({String? databaseDirectory});
  bool get supported => false;
  Future<void> open() async {}
  Future<void> recordTelemetry(FarmSnapshot snapshot) async {}
  Future<void> recordEvent(String type, String title, String details) async {}
  Future<List<CropProfile>> loadCropProfiles() async => [];
  Future<List<ZoneConfiguration>> loadZoneConfigurations() async => [];
  Future<TankSettings> loadTankSettings() async =>
      const TankSettings(capacityLitres: null, reserveLitres: null);
  Future<void> saveCropProfile(CropProfile value) async {}
  Future<void> saveZoneConfiguration(ZoneConfiguration value) async {}
  Future<void> saveTankSettings(TankSettings value) async {}
  Future<int> recordAllocation(
    AllocationPlan plan, {
    required double? waterLevel,
    required double? temperature,
    required bool rainDetected,
  }) async => 0;
  Future<void> recordWaterConsumption({
    required int zoneId,
    required double allocatedLitres,
    required double deliveredLitres,
    required double? flowRate,
    required double? runtimeSeconds,
    int? allocationId,
  }) async {}
  Future<void> updateAllocationStatus(int id, String status) async {}
  Future<List<Map<String, Object?>>> recentAllocations({
    int limit = 100,
  }) async => [];
  Future<List<Map<String, Object?>>> recentWaterConsumption({
    int limit = 100,
  }) async => [];
  Future<double> previousWaterLitres(int zoneId) async => 0;
  Future<List<Map<String, Object?>>> recentReadings({int limit = 100}) async =>
      [];
  Future<List<Map<String, Object?>>> recentEvents({int limit = 100}) async =>
      [];
  Future<List<Map<String, Object?>>> readingsSince(DateTime since) async => [];
  Future<List<Map<String, Object?>>> eventsSince(DateTime since) async => [];
  Future<void> close() async {}
}
