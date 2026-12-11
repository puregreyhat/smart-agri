import 'farm_data.dart';

class FarmHistoryStore {
  FarmHistoryStore({String? databaseDirectory});
  bool get supported => false;
  Future<void> open() async {}
  Future<void> recordTelemetry(FarmSnapshot snapshot) async {}
  Future<void> recordEvent(String type, String title, String details) async {}
  Future<List<Map<String, Object?>>> recentReadings({int limit = 100}) async =>
      [];
  Future<List<Map<String, Object?>>> recentEvents({int limit = 100}) async =>
      [];
  Future<List<Map<String, Object?>>> readingsSince(DateTime since) async => [];
  Future<List<Map<String, Object?>>> eventsSince(DateTime since) async => [];
  Future<void> close() async {}
}
