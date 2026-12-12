import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_agri/demo_page.dart';
import 'package:smart_agri/allocation_pages.dart';
import 'package:smart_agri/farm_data.dart';
import 'package:smart_agri/main.dart';
import 'package:smart_agri/mqtt_farm_service.dart';
import 'package:smart_agri/weather_service.dart';
import 'package:smart_agri/water_allocation.dart';

final testWeather = LocalWeather(
  location: 'Pune',
  region: 'Maharashtra',
  latitude: 18.5204,
  longitude: 73.8567,
  temperature: 29.5,
  apparentTemperature: 31.2,
  humidity: 61,
  windSpeed: 8.4,
  precipitation: 0,
  rainProbability: 72,
  weatherCode: 2,
  updatedAt: DateTime(2026),
);

Future<LocalWeather> loadTestWeather() async => testWeather;

void main() {
  test('telemetry maps the finalized WaterTrace ESP32 fields', () async {
    final initial = await DemoFarmService().read();
    final result = applyTelemetry(initial, {
      'waterLevel': 49,
      'soilMoisture1': 24,
      'soilMoisture2': 61,
      'temperature': 29.4,
      'humidity': 61.2,
      'rainPercent': 78,
      'rainDetected': true,
      'flowRate': 1.25,
      'totalLitres': 4.375,
      'pump1': true,
      'pump2': false,
      'manualMode': false,
      'mode': 'auto',
      'safeToRun': true,
      'autoLock1': true,
      'autoLock2': false,
    });

    expect(result.zones.first.moisture, 24);
    expect(result.zones.last.moisture, 61);
    expect(result.zones.last.live, isTrue);
    expect(result.tankLevel, 49);
    expect(result.raining, isTrue);
    expect(result.rainPercent, 78);
    expect(result.flowRate, 1.25);
    expect(result.deliveredToday, 4.375);
    expect(result.temperature, 29.4);
    expect(result.pump1On, isTrue);
    expect(result.pump2On, isFalse);
    expect(result.manualMode, isFalse);
    expect(result.autoLock1, isTrue);
    expect(result.connected, isTrue);
    expect(result.pumpControlAvailable, isTrue);
  });

  test('command payloads match the firmware handler', () {
    expect(pumpCommandPayload(1, true), '{"pump1":true}');
    expect(pumpCommandPayload(1, false), '{"pump1":false}');
    expect(pumpCommandPayload(2, true), '{"pump2":true}');
    expect(pumpCommandPayload(2, false), '{"pump2":false}');
    expect(modeCommandPayload(true), 'manual');
    expect(modeCommandPayload(false), 'auto');
    expect(emergencyStopPayload, '{"stop":true}');
  });

  test('allocation telemetry preserves execution status for the UI', () async {
    final initial = await DemoFarmService().read();
    final result = applyTelemetry(initial, {
      'mode': 'allocation',
      'manualMode': false,
      'allocationStatus': 'running_zone_2',
      'pump1': false,
      'pump2': true,
      'allocation1': 1.25,
      'allocation2': 2.5,
      'zone1DeliveredLitres': 0,
      'zone2DeliveredLitres': 0.5,
    });
    expect(result.allocationMode, isTrue);
    expect(result.allocationStatus, 'running_zone_2');
    expect(result.pump2On, isTrue);
    expect(result.allocatedLitres2, 2.5);
  });

  test('missing and invalid telemetry retains the last valid value', () async {
    final initial = await DemoFarmService().read();
    final valid = applyTelemetry(initial, {
      'waterLevel': 52,
      'soilMoisture1': 33,
      'soilMoisture2': 44,
      'temperature': 26.5,
      'humidity': 58.0,
      'pump1': true,
      'pump2': false,
    });
    final preserved = applyTelemetry(valid, {
      'waterLevel': 120,
      'soilMoisture1': -2,
      'temperature': null,
      'humidity': 'bad',
    });
    expect(preserved.zones.first.moisture, 33);
    expect(preserved.tankLevel, 52);
    expect(preserved.temperature, 26.5);
    expect(preserved.humidity, 58.0);
    expect(preserved.pump1On, isTrue);
    expect(preserved.dhtError, isTrue);
  });

  test('local weather parser uses the highest 24-hour rain chance', () {
    final result = parseLocalWeather(
      {
        'current': {
          'temperature_2m': 29.5,
          'apparent_temperature': 31.2,
          'relative_humidity_2m': 61,
          'wind_speed_10m': 8.4,
          'precipitation': 0,
          'weather_code': 2,
        },
        'hourly': {
          'precipitation_probability': [10, 42, 72, 31],
        },
      },
      {
        'locality': 'Pune',
        'city': 'Pune',
        'principalSubdivision': 'Maharashtra',
      },
      18.5204,
      73.8567,
    );

    expect(result.location, 'Pune');
    expect(result.rainProbability, 72);
    expect(result.condition, 'Partly cloudy');
  });

  testWidgets('home shows two zones and controls independent pumps', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      SmartAgriApp(service: DemoFarmService(), weatherLoader: loadTestWeather),
    );
    await tester.pumpAndSettle();

    expect(find.text('Good morning, Akash'), findsOneWidget);
    expect(find.text('Zone 1 · Tomato'), findsOneWidget);
    expect(find.text('Zone 2 · Chilli'), findsOneWidget);
    expect(find.text('Pump 1 · Zone 1'), findsOneWidget);
    expect(find.text('Pump 2 · Zone 2'), findsOneWidget);

    await tester.ensureVisible(find.text('Pump 1 · Zone 1'));
    await tester.tap(find.widgetWithText(OutlinedButton, 'Turn on').first);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Turn off'), findsOneWidget);
    await expectLater(
      find.byType(SmartAgriApp),
      matchesGoldenFile('goldens/home_desktop.png'),
    );
  });

  testWidgets('home adapts to a phone viewport', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      SmartAgriApp(service: DemoFarmService(), weatherLoader: loadTestWeather),
    );
    await tester.pumpAndSettle();

    expect(find.text('Good morning, Akash'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Zone management'), findsOneWidget);
    expect(find.text('Allocation'), findsOneWidget);
    expect(find.text('Irrigation'), findsOneWidget);
    expect(find.text('Analytics'), findsOneWidget);
    await expectLater(
      find.byType(SmartAgriApp),
      matchesGoldenFile('goldens/home_mobile.png'),
    );
  });

  testWidgets('zone form creates, assigns and saves a crop profile', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final snapshot = await DemoFarmService().read();
    var crops = <CropProfile>[];
    ZoneConfiguration? savedZone;
    const zones = [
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
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, refresh) => SingleChildScrollView(
              child: ZoneManagementPage(
                data: snapshot,
                zones: zones,
                crops: crops,
                tank: const TankSettings(
                  capacityLitres: null,
                  reserveLitres: null,
                ),
                onSaveZone: (value) async => savedZone = value,
                onSaveCrop: (value) async => refresh(() => crops = [value]),
                onSaveTank: (_) async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final addCrop = find.byTooltip('Add crop and assign it to this zone').first;
    await tester.ensureVisible(addCrop);
    await tester.tap(addCrop);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(0), 'Tomato');
    await tester.tap(find.widgetWithText(FilledButton, 'Save crop'));
    await tester.pumpAndSettle();
    expect(crops, hasLength(1));
    expect(crops.single.litresPerM2AtFullDeficit, appDefaultCropDemandK);
    expect(crops.single.urgency, appDefaultCropUrgency);
    expect(
      tester
          .widget<DropdownButtonFormField<String>>(
            find.byType(DropdownButtonFormField<String>).first,
          )
          .onChanged,
      isNotNull,
    );
    await tester.enterText(find.byType(TextField).first, 'North bed');
    final saveZone = find.widgetWithText(FilledButton, 'Save zone').first;
    await tester.ensureVisible(saveZone);
    await tester.tap(saveZone);
    await tester.pumpAndSettle();
    expect(savedZone?.name, 'North bed');
    expect(savedZone?.cropProfileId, crops.single.id);
  });

  testWidgets('demo explains and animates the two-zone system', (tester) async {
    tester.view.physicalSize = const Size(1180, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: DemoPage()));
    await tester.pump();

    expect(find.text('See every drop\nmake a decision.'), findsOneWidget);
    expect(find.text('Sugarcane'), findsOneWidget);
    expect(find.text('Pearl millet'), findsOneWidget);
    expect(find.text('1.8 L'), findsOneWidget);
    expect(find.text('0.5 L'), findsOneWidget);
    expect(find.text('Run irrigation demo'), findsOneWidget);
    await expectLater(
      find.byType(DemoPage),
      matchesGoldenFile('goldens/demo_desktop.png'),
    );

    await tester.tap(find.text('Run irrigation demo'));
    await tester.pump(const Duration(milliseconds: 4200));
    expect(find.text('Pump ON'), findsOneWidget);
    expect(find.text('Irrigating precisely'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('demo rain mode keeps the pump off', (tester) async {
    tester.view.physicalSize = const Size(1180, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: DemoPage()));
    await tester.tap(find.byType(Switch));
    await tester.pump();

    expect(find.text('Pump OFF'), findsOneWidget);
    expect(
      find.text('Rain is coming. Every drop stays in the tank.'),
      findsOneWidget,
    );
    expect(find.textContaining('keeps the pump OFF'), findsOneWidget);
  });

  testWidgets('/demo opens the system walkthrough', (tester) async {
    await tester.pumpWidget(
      SmartAgriApp(service: DemoFarmService(), weatherLoader: loadTestWeather),
    );
    await tester.pumpAndSettle();

    Navigator.of(tester.element(find.byType(FarmShell))).pushNamed('/demo');
    await tester.pumpAndSettle();

    expect(find.byType(DemoPage), findsOneWidget);
    expect(find.text('Run irrigation demo'), findsOneWidget);
  });

  testWidgets('desktop navigation opens every product screen', (tester) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      SmartAgriApp(service: DemoFarmService(), weatherLoader: loadTestWeather),
    );
    await tester.pumpAndSettle();

    for (final label in [
      'Dashboard',
      'Zone management',
      'Allocation',
      'Live data',
      'Irrigation',
      'Weather',
      'Analytics',
      'Crop profiles',
      'Alerts',
      'Settings',
    ]) {
      await tester.tap(find.text(label).first);
      await tester.pumpAndSettle();
      expect(find.text(label), findsWidgets);
    }
  });
}
