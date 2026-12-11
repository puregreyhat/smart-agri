import 'dart:async';
import 'dart:convert';

import 'package:mqtt_client/mqtt_client.dart';

import 'farm_data.dart';
import 'mqtt_transport.dart';

FarmSnapshot applyTelemetry(FarmSnapshot current, Map<String, dynamic> json) {
  final soilRaw = _integer(json['soilRaw']);
  final waterRaw = _integer(json['waterLevelRaw']);
  final soilMoisture =
      _integerOrNull(json['soilMoisture1']) ??
      _integerOrNull(json['soilMoisture']) ??
      (((2050 - soilRaw) / (2050 - 1000)) * 100).round().clamp(0, 100);
  final soilMoisture2 = _integerOrNull(json['soilMoisture2']);
  final waterLevel =
      _integerOrNull(json['waterLevel']) ??
      (waterRaw / 3000 * 100).round().clamp(0, 100);
  final pump1On = json['pump1'] is bool
      ? json['pump1'] as bool
      : current.pump1On;
  final pump2On = json['pump2'] is bool
      ? json['pump2'] as bool
      : current.pump2On;
  final zones = [...current.zones];
  zones[0] = zones[0].copyWith(moisture: soilMoisture, live: true);
  zones[1] = zones[1].copyWith(
    moisture: soilMoisture2 ?? zones[1].moisture,
    live: soilMoisture2 != null,
  );
  return current.copyWith(
    zones: zones,
    temperature: _number(json['temperature'], fallback: current.temperature),
    humidity: _number(json['humidity'], fallback: current.humidity),
    tankLevel: waterLevel,
    soilRaw: soilRaw,
    waterLevelRaw: waterRaw,
    flowRate: _number(json['flowRate'], fallback: current.flowRate),
    deliveredToday: _number(
      json['totalLitres'],
      fallback: current.deliveredToday,
    ),
    flowPulses: _integer(json['flowPulses']),
    sampleIntervalMs: _integer(json['intervalMs'], fallback: 2000),
    raining: json['rainDetected'] == true || json['raining'] == true,
    pumpOn: json['pumpOn'] is bool
        ? json['pumpOn'] as bool
        : pump1On || pump2On,
    pump1On: pump1On,
    pump2On: pump2On,
    solenoidOn: json['solenoid'] is bool
        ? json['solenoid'] as bool
        : current.solenoidOn,
    connected: true,
    pumpControlAvailable: true,
    lastUpdated: DateTime.now(),
  );
}

int _integer(Object? value, {int fallback = 0}) =>
    value is num ? value.round() : fallback;

int? _integerOrNull(Object? value) => value is num ? value.round() : null;

double _number(Object? value, {double fallback = 0}) =>
    value is num && value.isFinite ? value.toDouble() : fallback;

class MqttFarmService implements FarmService {
  MqttFarmService({
    required this.host,
    required this.username,
    required this.password,
    this.telemetryTopic = 'home/water/data',
    this.commandTopic = 'home/water/command',
  });

  final String host;
  final String username;
  final String password;
  final String telemetryTopic;
  final String commandTopic;

  static const _emptySnapshot = FarmSnapshot(
    zones: [
      ZoneData(
        name: 'Zone 1',
        crop: 'Tomato',
        moisture: 0,
        target: 45,
        litresNeeded: 0.8,
        colorValue: 0xFF15966A,
      ),
      ZoneData(
        name: 'Zone 2',
        crop: 'Chilli',
        moisture: 0,
        target: 48,
        litresNeeded: 0.5,
        colorValue: 0xFFF59E0B,
        live: false,
      ),
    ],
    temperature: 0,
    humidity: 0,
    rainProbability: 0,
    tankLevel: 0,
    flowRate: 0,
    deliveredToday: 0,
    dailyBudget: 8,
    pumpOn: false,
    pumpControlAvailable: false,
  );

  final _updates = StreamController<FarmSnapshot>.broadcast();
  late final MqttClient _client;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage?>>>? _subscription;
  FarmSnapshot _snapshot = _emptySnapshot;

  @override
  Stream<FarmSnapshot> get updates => _updates.stream;

  @override
  Future<FarmSnapshot> read() async {
    final clientId = 'aquacrop-${DateTime.now().millisecondsSinceEpoch}';
    _client = createMqttClient(host, clientId)
      ..keepAlivePeriod = 20
      ..connectTimeoutPeriod = 5000
      ..autoReconnect = true
      ..connectionMessage = MqttConnectMessage()
          .withClientIdentifier(clientId)
          .startClean()
          .withWillQos(MqttQos.atMostOnce);

    try {
      await _client.connect(username, password);
      if (_client.connectionStatus?.state != MqttConnectionState.connected) {
        return _snapshot;
      }
      _snapshot = _snapshot.copyWith(
        connected: true,
        pumpControlAvailable: false,
      );
      _client.subscribe(telemetryTopic, MqttQos.atMostOnce);
      _subscription = _client.updates?.listen(_onMessages);
    } on Object {
      _client.disconnect();
    }
    return _snapshot;
  }

  void _onMessages(List<MqttReceivedMessage<MqttMessage?>> messages) {
    final message = messages.first.payload;
    if (message is! MqttPublishMessage) return;
    final payload = MqttPublishPayload.bytesToStringAsString(
      message.payload.message,
    );
    try {
      final json = jsonDecode(payload) as Map<String, dynamic>;
      _snapshot = applyTelemetry(_snapshot, json);
      _updates.add(_snapshot);
    } on Object {
      // Ignore malformed packets; the next 2.5-second reading can recover.
    }
  }

  @override
  Future<FarmSnapshot> setPump(bool running) async {
    if (!_snapshot.pumpControlAvailable) return _snapshot;
    final payload = MqttClientPayloadBuilder()
      ..addString(
        jsonEncode({
          'mode': 'manual',
          'manualMode': true,
          'pump1': running,
          'pump2': running,
          'solenoid': running,
        }),
      );
    _client.publishMessage(commandTopic, MqttQos.atLeastOnce, payload.payload!);
    _snapshot = _snapshot.copyWith(
      pumpOn: running,
      pump1On: running,
      pump2On: running,
      solenoidOn: running,
    );
    return _snapshot;
  }

  @override
  Future<void> close() async {
    await _subscription?.cancel();
    _client.disconnect();
    await _updates.close();
  }
}
