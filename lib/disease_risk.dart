import 'weather_service.dart';

enum DiseaseRiskLevel { low, watch, elevated, high, unavailable }

class DiseaseRiskAssessment {
  const DiseaseRiskAssessment({
    required this.diseaseName,
    required this.scientificName,
    required this.level,
    required this.summary,
    required this.factors,
    required this.sourceName,
    required this.sourceUrl,
    this.favorableForecastHours = 0,
  });

  final String diseaseName;
  final String scientificName;
  final DiseaseRiskLevel level;
  final String summary;
  final List<String> factors;
  final String sourceName;
  final String sourceUrl;
  final int favorableForecastHours;
}

class CropHealthContext {
  const CropHealthContext({
    required this.temperatureC,
    required this.humidityPercent,
    required this.currentMoisturePercent,
    required this.targetMoisturePercent,
    required this.rainDetected,
    required this.rainProbabilityPercent,
    required this.waterLevelPercent,
    required this.usableWaterLitres,
    required this.estimatedDemandLitres,
    required this.hourlyForecast,
    required this.telemetryCurrent,
  });

  final double? temperatureC;
  final double? humidityPercent;
  final double? currentMoisturePercent;
  final double? targetMoisturePercent;
  final bool? rainDetected;
  final int? rainProbabilityPercent;
  final double? waterLevelPercent;
  final double? usableWaterLitres;
  final double? estimatedDemandLitres;
  final List<HourlyWeather> hourlyForecast;
  final bool telemetryCurrent;

  bool get waterShortfall =>
      usableWaterLitres != null &&
      estimatedDemandLitres != null &&
      usableWaterLitres! < estimatedDemandLitres!;

  bool get belowMoistureTarget =>
      currentMoisturePercent != null &&
      targetMoisturePercent != null &&
      currentMoisturePercent! < targetMoisturePercent!;
}

List<DiseaseRiskAssessment> assessCropDiseaseRisk({
  required String cropName,
  required CropHealthContext context,
}) {
  final crop = cropName.trim().toLowerCase();
  if (crop == 'tomato' || crop == 'tomatoes') {
    return [_tomatoLateBlight(context)];
  }
  if (crop == 'chilli' || crop == 'chili' || crop == 'pepper') {
    return [_chilliAnthracnose(context)];
  }
  return const [];
}

DiseaseRiskAssessment _tomatoLateBlight(CropHealthContext context) {
  const source = 'UC IPM Tomato Late Blight';
  const sourceUrl = 'https://ipm.ucanr.edu/agriculture/tomato/late-blight/';
  final favorableHours = context.hourlyForecast.where((hour) {
    final temperature = hour.temperature;
    final humidity = hour.humidity;
    return temperature != null &&
        humidity != null &&
        temperature >= 15.6 &&
        temperature <= 25.6 &&
        humidity > 90;
  }).length;
  final currentMatches =
      context.telemetryCurrent &&
      context.temperatureC != null &&
      context.humidityPercent != null &&
      context.temperatureC! >= 15.6 &&
      context.temperatureC! <= 25.6 &&
      context.humidityPercent! > 90;
  final rain =
      context.rainDetected == true ||
      (context.rainProbabilityPercent ?? 0) >= 50;
  final hasForecast = context.hourlyForecast.any(
    (hour) => hour.temperature != null && hour.humidity != null,
  );
  final factors = <String>[];
  if (currentMatches) {
    factors.add('Current temperature and humidity are in the favorable range.');
  }
  if (favorableHours > 0) {
    factors.add(
      '$favorableHours favorable hours in the local 24-hour forecast.',
    );
  }
  if (rain) factors.add('Rain is detected or forecast locally.');
  _addCropWaterContext(factors, context);

  final level = !context.telemetryCurrent && !hasForecast
      ? DiseaseRiskLevel.unavailable
      : favorableHours >= 10
      ? DiseaseRiskLevel.high
      : favorableHours > 0 || currentMatches
      ? DiseaseRiskLevel.watch
      : DiseaseRiskLevel.low;
  final summary = switch (level) {
    DiseaseRiskLevel.high => 'Forecast contains at least 10 favorable hours. Scout tomato plants for late blight symptoms.',
    DiseaseRiskLevel.watch => 'Some current or forecast conditions favor late blight. Check plants and keep monitoring.',
    DiseaseRiskLevel.low => 'Current and forecast readings do not match the selected late blight weather conditions.',
    _ => 'Current ESP32 readings and a local weather forecast are unavailable.',
  };
  return DiseaseRiskAssessment(
    diseaseName: 'Late blight',
    scientificName: 'Phytophthora infestans',
    level: level,
    summary: summary,
    factors: factors,
    sourceName: source,
    sourceUrl: sourceUrl,
    favorableForecastHours: favorableHours,
  );
}

DiseaseRiskAssessment _chilliAnthracnose(CropHealthContext context) {
  const source = 'Tamil Nadu Agricultural University, Chilli Diseases';
  const sourceUrl =
      'https://www.agritech.tnau.ac.in/crop_protection/chilli_phdiseases_2.html';
  // TNAU reports 28°C and 95% RH; match its whole-degree temperature value
  // instead of inventing a broader crop-specific temperature band.
  final favorableHours = context.hourlyForecast.where((hour) {
    final temperature = hour.temperature;
    final humidity = hour.humidity;
    return temperature != null &&
        humidity != null &&
        temperature.round() == 28 &&
        humidity >= 95;
  }).length;
  final currentMatches =
      context.telemetryCurrent &&
      context.temperatureC != null &&
      context.humidityPercent != null &&
      context.temperatureC!.round() == 28 &&
      context.humidityPercent! >= 95;
  final rain =
      context.rainDetected == true ||
      (context.rainProbabilityPercent ?? 0) >= 50;
  final hasForecast = context.hourlyForecast.any(
    (hour) => hour.temperature != null && hour.humidity != null,
  );
  final factors = <String>[];
  if (currentMatches) {
    factors.add(
      'Current temperature rounds to 28°C and humidity is at least 95%.',
    );
  }
  if (favorableHours > 0) {
    factors.add(
      '$favorableHours favorable hours in the local 24-hour forecast.',
    );
  }
  if (rain) factors.add('Rain is detected or forecast locally.');
  factors.add('Fruit growth stage is unknown; fruit-stage risk may differ.');
  _addCropWaterContext(factors, context);

  final favorableWeather = currentMatches || favorableHours > 0;
  final level = !context.telemetryCurrent && !hasForecast
      ? DiseaseRiskLevel.unavailable
      : favorableWeather && rain
      ? DiseaseRiskLevel.elevated
      : favorableWeather
      ? DiseaseRiskLevel.watch
      : DiseaseRiskLevel.low;
  final summary = switch (level) {
    DiseaseRiskLevel.elevated => 'Warm, very humid conditions coincide with rain. Scout chilli plants for anthracnose symptoms.',
    DiseaseRiskLevel.watch => 'Temperature and humidity match reported favorable conditions. Keep monitoring the crop.',
    DiseaseRiskLevel.low => 'Current and forecast readings do not match the selected anthracnose weather conditions.',
    _ => 'Current ESP32 readings and a local weather forecast are unavailable.',
  };
  return DiseaseRiskAssessment(
    diseaseName: 'Anthracnose',
    scientificName: 'Colletotrichum capsici',
    level: level,
    summary: summary,
    factors: factors,
    sourceName: source,
    sourceUrl: sourceUrl,
    favorableForecastHours: favorableHours,
  );
}

void _addCropWaterContext(List<String> factors, CropHealthContext context) {
  if (context.belowMoistureTarget) {
    factors.add('Soil moisture is below this zone’s selected target.');
  } else if (context.currentMoisturePercent != null &&
      context.targetMoisturePercent != null) {
    factors.add('Soil moisture is at or above this zone’s selected target.');
  }
  if (context.waterShortfall) {
    factors.add('Usable tank water is below the estimated zone demand.');
  }
  if (context.waterLevelPercent != null) {
    factors.add('Tank level is ${context.waterLevelPercent!.round()}%.');
  }
}

String diseaseRiskLabel(DiseaseRiskLevel level) => switch (level) {
  DiseaseRiskLevel.low => 'Low',
  DiseaseRiskLevel.watch => 'Watch',
  DiseaseRiskLevel.elevated => 'Elevated',
  DiseaseRiskLevel.high => 'High',
  DiseaseRiskLevel.unavailable => 'Unavailable',
};
