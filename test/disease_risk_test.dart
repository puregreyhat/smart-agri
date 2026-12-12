import 'package:flutter_test/flutter_test.dart';
import 'package:smart_agri/disease_risk.dart';
import 'package:smart_agri/weather_service.dart';

CropHealthContext context({
  double temperature = 20,
  double humidity = 95,
  bool rain = false,
  int rainChance = 0,
  List<HourlyWeather> forecast = const [],
}) => CropHealthContext(
  temperatureC: temperature,
  humidityPercent: humidity,
  currentMoisturePercent: 25,
  targetMoisturePercent: 45,
  rainDetected: rain,
  rainProbabilityPercent: rainChance,
  waterLevelPercent: 15,
  usableWaterLitres: 10,
  estimatedDemandLitres: 20,
  hourlyForecast: forecast,
  telemetryCurrent: true,
);

void main() {
  test('tomato late blight uses favorable humid temperature hours', () {
    final hours = List.generate(
      10,
      (index) => HourlyWeather(
        time: DateTime(2026, 1, 1, index),
        temperature: 20,
        humidity: 95,
        precipitationMm: 0,
        precipitationProbability: 0,
      ),
    );
    final result = assessCropDiseaseRisk(
      cropName: 'Tomato',
      context: context(forecast: hours),
    ).single;
    expect(result.diseaseName, 'Late blight');
    expect(result.level, DiseaseRiskLevel.high);
    expect(result.favorableForecastHours, 10);
    expect(
      result.factors,
      contains('Soil moisture is below this zone’s selected target.'),
    );
    expect(
      result.factors,
      contains('Usable tank water is below the estimated zone demand.'),
    );
  });

  test('chilli anthracnose responds to favorable heat, humidity and rain', () {
    final result = assessCropDiseaseRisk(
      cropName: 'Chilli',
      context: context(temperature: 28, humidity: 96, rain: true),
    ).single;
    expect(result.diseaseName, 'Anthracnose');
    expect(result.level, DiseaseRiskLevel.elevated);
    expect(result.factors, contains('Rain is detected or forecast locally.'));
  });

  test('unknown crops have no fabricated disease profile', () {
    expect(
      assessCropDiseaseRisk(cropName: 'Custom crop', context: context()),
      isEmpty,
    );
  });

  test('stale or missing ESP32 environment values are unavailable', () {
    final stale = CropHealthContext(
      temperatureC: 20,
      humidityPercent: 95,
      currentMoisturePercent: null,
      targetMoisturePercent: 45,
      rainDetected: null,
      rainProbabilityPercent: 0,
      waterLevelPercent: null,
      usableWaterLitres: null,
      estimatedDemandLitres: null,
      hourlyForecast: const [],
      telemetryCurrent: false,
    );
    final result = assessCropDiseaseRisk(
      cropName: 'Tomato',
      context: stale,
    ).single;
    expect(result.level, DiseaseRiskLevel.unavailable);
  });

  test('local hourly weather can inform risk while ESP32 is offline', () {
    final forecastOnly = CropHealthContext(
      temperatureC: null,
      humidityPercent: null,
      currentMoisturePercent: null,
      targetMoisturePercent: null,
      rainDetected: null,
      rainProbabilityPercent: 0,
      waterLevelPercent: null,
      usableWaterLitres: null,
      estimatedDemandLitres: null,
      hourlyForecast: [
        HourlyWeather(
          time: DateTime(2026, 1, 1, 12),
          temperature: 20,
          humidity: 95,
          precipitationMm: 0,
          precipitationProbability: 0,
        ),
      ],
      telemetryCurrent: false,
    );
    final result = assessCropDiseaseRisk(
      cropName: 'Tomato',
      context: forecastOnly,
    ).single;
    expect(result.level, DiseaseRiskLevel.watch);
    expect(result.favorableForecastHours, 1);
  });
}
