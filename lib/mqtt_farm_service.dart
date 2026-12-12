import 'dart:async';
import 'dart:convert';

import 'package:mqtt_client/mqtt_client.dart';

import 'farm_data.dart';
import 'mqtt_transport.dart';

const waterTraceHost = '7a973b6283844a0da7918c06127281fd.s1.eu.hivemq.cloud';
const waterTraceTelemetryTopic = 'home/water/data';
const waterTraceCommandTopic = 'home/water/command';

FarmSnapshot applyTelemetry(FarmSnapshot current, Map<String, dynamic> json) {
  final fields = <String>{
    'waterLevel',
    'soilMoisture1',
    'soilMoisture2',
    'temperature',
    'humidity',
    'rainPercent',
    'rainDetected',
    'flowRate',
    'totalLitres',
    'pump1',
    'pump2',
    'manualMode',
    'mode',
    'safeToRun',
    'autoLock1',
    'autoLock2',
    'allocation1',
    'allocation2',
    'allocationStatus',
    'zone1DeliveredLitres',
    'zone2DeliveredLitres',
  };
  if (!json.keys.any(fields.contains)) return current;

  final errors = <String>[];
  bool percentValid(String key) =>
      _finiteNumber(json[key]) != null &&
      _finiteNumber(json[key])! >= 0 &&
      _finiteNumber(json[key])! <= 100;
  bool numberValid(String key) => _finiteNumber(json[key]) != null;
  bool nonnegativeValid(String key) =>
      numberValid(key) && _finiteNumber(json[key])! >= 0;
  bool boolValid(String key) => json[key] is bool;
  for (final key in [
    'waterLevel',
    'soilMoisture1',
    'soilMoisture2',
    'rainPercent',
  ]) {
    if (!percentValid(key)) errors.add(key);
  }
  for (final key in ['temperature', 'humidity']) {
    if (!numberValid(key)) errors.add(key);
  }
  for (final key in ['flowRate', 'totalLitres']) {
    if (!nonnegativeValid(key)) errors.add(key);
  }
  for (final key in [
    'rainDetected',
    'pump1',
    'pump2',
    'manualMode',
    'safeToRun',
    'autoLock1',
    'autoLock2',
  ]) {
    if (!boolValid(key)) errors.add(key);
  }
  if (json['mode'] != 'manual' &&
      json['mode'] != 'auto' &&
      json['mode'] != 'allocation') {
    errors.add('mode');
  }
  if (json.containsKey('allocationStatus') &&
      json['allocationStatus'] is! String) {
    errors.add('allocationStatus');
  }
  if (json['manualMode'] is bool &&
      (json['mode'] == 'manual') != (json['manualMode'] as bool)) {
    errors.add('mode/manualMode mismatch');
  }

  int? percentage(Object? value) {
    final number = _finiteNumber(value);
    if (number == null || number < 0 || number > 100) return null;
    return number.round();
  }

  final zones = [...current.zones];
  if (zones.length < 2) return current;
  final soil1 = percentage(json['soilMoisture1']);
  final soil2 = percentage(json['soilMoisture2']);
  zones[0] = zones[0].copyWith(moisture: soil1, live: soil1 != null);
  zones[1] = zones[1].copyWith(moisture: soil2, live: soil2 != null);

  final pump1 = _boolean(json['pump1']) ?? current.pump1On;
  final pump2 = _boolean(json['pump2']) ?? current.pump2On;
  final manual =
      _boolean(json['manualMode']) ??
      (json['mode'] == 'manual'
          ? true
          : json['mode'] == 'auto'
          ? false
          : json['mode'] == 'allocation'
          ? false
          : current.manualMode);
  final temp = _finiteNumber(json['temperature']);
  final humidity = _finiteNumber(json['humidity']);
  final flow = _finiteNumber(json['flowRate']);
  final litres = _finiteNumber(json['totalLitres']);

  return current.copyWith(
    zones: zones,
    temperature: temp ?? current.temperature,
    humidity: humidity ?? current.humidity,
    tankLevel: percentage(json['waterLevel']) ?? current.tankLevel,
    flowRate: flow != null && flow >= 0 ? flow : current.flowRate,
    deliveredToday: litres != null && litres >= 0
        ? litres
        : current.deliveredToday,
    pumpOn: pump1 || pump2,
    pump1On: pump1,
    pump2On: pump2,
    solenoidOn: _boolean(json['solenoid']) ?? current.solenoidOn,
    rainPercent: percentage(json['rainPercent']) ?? current.rainPercent,
    raining: _boolean(json['rainDetected']) ?? current.raining,
    manualMode: manual,
    allocationMode: json['mode'] == 'allocation',
    allocationStatus: json['allocationStatus'] is String
        ? json['allocationStatus'] as String
        : current.allocationStatus,
    allocatedLitres1:
        _finiteNumber(json['allocation1']) ?? current.allocatedLitres1,
    allocatedLitres2:
        _finiteNumber(json['allocation2']) ?? current.allocatedLitres2,
    zone1DeliveredLitres:
        _finiteNumber(json['zone1DeliveredLitres']) ??
        current.zone1DeliveredLitres,
    zone2DeliveredLitres:
        _finiteNumber(json['zone2DeliveredLitres']) ??
        current.zone2DeliveredLitres,
    safeToRun: _boolean(json['safeToRun']) ?? current.safeToRun,
    autoLock1: _boolean(json['autoLock1']) ?? current.autoLock1,
    autoLock2: _boolean(json['autoLock2']) ?? current.autoLock2,
    hasTelemetry: true,
    dhtError: errors.contains('temperature') || errors.contains('humidity'),
    telemetryErrors: errors,
    connected: true,
    pumpControlAvailable: true,
    connectionMessage: null,
    lastUpdated: DateTime.now(),
  );
}

double? _finiteNumber(Object? value) {
  if (value is! num) return null;
  final number = value.toDouble();
  return number.isFinite ? number : null;
}

bool? _boolean(Object? value) => value is bool ? value : null;

String pumpCommandPayload(int pump, bool running) {
  if (pump != 1 && pump != 2) throw RangeError.range(pump, 1, 2, 'pump');
  return jsonEncode({'pump$pump': running});
}

String modeCommandPayload(bool manual) => manual ? 'manual' : 'auto';
const emergencyStopPayload = '{"stop":true}';

class MqttFarmService implements FarmService {
  MqttFarmService({
    required this.host,
    required this.username,
    required this.password,
    this.telemetryTopic = waterTraceTelemetryTopic,
    this.commandTopic = waterTraceCommandTopic,
  });

  final String host;
  final String username;
  final String password;
  final String telemetryTopic;
  final String commandTopic;

  @override
  bool get persistHistory => true;

  static final FarmSnapshot _emptySnapshot = FarmSnapshot(
    zones: const [
      ZoneData(
        name: 'Zone 1',
        crop: 'Tomato',
        moisture: 0,
        target: 25,
        litresNeeded: 0,
        colorValue: 0xFF15966A,
        live: false,
      ),
      ZoneData(
        name: 'Zone 2',
        crop: 'Chilli',
        moisture: 0,
        target: 25,
        litresNeeded: 0,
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
    dailyBudget: 0,
    pumpOn: false,
    pumpControlAvailable: false,
    connectionMessage: 'Waiting for ESP32 telemetry',
  );

  final StreamController<FarmSnapshot> _updates = StreamController.broadcast();
  late final MqttClient _client;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage?>>>? _subscription;
  FarmSnapshot _snapshot = _emptySnapshot;
  Future<void>? _connectFuture;
  bool _clientCreated = false;
  bool _subscribed = false;
  bool _closed = false;
  Timer? _retryTimer;

  @override
  Stream<FarmSnapshot> get updates => _updates.stream;

  void _emit() {
    if (!_closed && !_updates.isClosed) _updates.add(_snapshot);
  }

  void _setConnection(bool connected, [String? message]) {
    _snapshot = _snapshot.copyWith(
      connected: connected,
      pumpControlAvailable: connected && _snapshot.hasTelemetry,
      connectionMessage: message,
      clearConnectionMessage: connected && message == null,
    );
    _emit();
  }

  @override
  Future<FarmSnapshot> read() async {
    if (_closed) return _snapshot;
    if (username.isEmpty || password.isEmpty) {
      _setConnection(false, 'Set MQTT credentials with --dart-define');
      return _snapshot;
    }
    await (_connectFuture ??= _connect());
    return _snapshot;
  }

  Future<void> _connect() async {
    final clientId = 'watertrace-${DateTime.now().microsecondsSinceEpoch}';
    try {
      if (!_clientCreated) {
        _client = createMqttClient(host, clientId)
          ..keepAlivePeriod = 20
          ..connectTimeoutPeriod = 8000
          ..autoReconnect = true
          ..connectionMessage = MqttConnectMessage()
              .withClientIdentifier(clientId)
              .startClean()
              .withWillQos(MqttQos.atMostOnce);
        _client.onConnected = _onConnected;
        _client.onDisconnected = _onDisconnected;
        _client.onSubscribed = (topic) {
          if (topic == telemetryTopic && !_snapshot.hasTelemetry) {
            _setConnection(
              true,
              'Subscribed to $telemetryTopic; waiting for telemetry',
            );
          }
        };
        _client.onSubscribeFail = (topic) {
          if (topic == telemetryTopic) {
            _subscribed = false;
            _setConnection(
              true,
              'HiveMQ rejected telemetry subscription for $telemetryTopic',
            );
          }
        };
        _client.onAutoReconnect = () =>
            _setConnection(false, 'Reconnecting to HiveMQ');
        _client.onAutoReconnected = _onConnected;
        _clientCreated = true;
      }
      _setConnection(false, 'Connecting to HiveMQ');
      await _client.connect(username, password);
      if (_client.connectionStatus?.state == MqttConnectionState.connected) {
        _onConnected();
      } else {
        _setConnection(false, 'Could not connect to HiveMQ');
        _connectFuture = null;
        _scheduleRetry();
      }
    } on Object catch (error) {
      _setConnection(false, 'MQTT connection failed: $error');
      try {
        _client.disconnect();
      } on Object {
        /* connection was not established */
      }
      _connectFuture = null;
      _scheduleRetry();
    }
  }

  void _onConnected() {
    if (_closed) return;
    _retryTimer?.cancel();
    _listenForMessages();
    _setConnection(
      true,
      _snapshot.hasTelemetry
          ? null
          : 'Connected; waiting for telemetry on $telemetryTopic',
    );
    if (_subscribed) return;
    try {
      final subscription = _client.subscribe(
        telemetryTopic,
        MqttQos.atLeastOnce,
      );
      if (subscription == null) {
        _setConnection(
          true,
          'Could not subscribe to telemetry topic $telemetryTopic',
        );
        return;
      }
      _subscribed = true;
    } on Object catch (error) {
      _setConnection(true, 'Telemetry subscription failed: $error');
    }
  }

  void _listenForMessages() {
    if (_subscription != null) return;
    final updates = _client.updates;
    if (updates == null) {
      _setConnection(true, 'MQTT connected but message stream is unavailable');
      return;
    }
    _subscription = updates.listen(
      _onMessages,
      onError: (_) {
        _setConnection(false, 'MQTT message stream error');
      },
    );
  }

  void _onDisconnected() {
    _setConnection(false, 'Disconnected from HiveMQ');
    _connectFuture = null;
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_closed || username.isEmpty || password.isEmpty) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(seconds: 5), () {
      if (_closed ||
          (_clientCreated &&
              _client.connectionStatus?.state ==
                  MqttConnectionState.connected)) {
        return;
      }
      _connectFuture ??= _connect();
    });
  }

  void _onMessages(List<MqttReceivedMessage<MqttMessage?>> messages) {
    for (final received in messages) {
      if (received.topic != telemetryTopic) continue;
      final message = received.payload;
      if (message is! MqttPublishMessage) continue;
      final payload = MqttPublishPayload.bytesToStringAsString(
        message.payload.message,
      );
      try {
        final decoded = jsonDecode(payload);
        if (decoded is! Map<String, dynamic>) continue;
        _snapshot = applyTelemetry(_snapshot, decoded);
        _emit();
      } on FormatException {
        _setConnection(true, 'Invalid telemetry JSON received');
      } on Object {
        _setConnection(true, 'Telemetry packet could not be parsed');
      }
    }
  }

  Future<bool> _publish(String command) async {
    if (_closed ||
        !_clientCreated ||
        !_snapshot.connected ||
        _client.connectionStatus?.state != MqttConnectionState.connected) {
      return false;
    }
    final builder = MqttClientPayloadBuilder()..addString(command);
    try {
      return _client.publishMessage(
            commandTopic,
            MqttQos.atLeastOnce,
            builder.payload!,
          ) >
          0;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> setPump(int pump, bool running) {
    if (pump != 1 && pump != 2) return Future.value(false);
    return _publish(pumpCommandPayload(pump, running));
  }

  @override
  Future<bool> setMode(bool manual) => _publish(modeCommandPayload(manual));

  @override
  Future<bool> emergencyStop() => _publish(emergencyStopPayload);

  @override
  Future<bool> runAllocation(String payload) => _publish(payload);

  @override
  Future<void> close() async {
    if (_closed) return;
    _retryTimer?.cancel();
    _closed = true;
    _retryTimer?.cancel();
    await _subscription?.cancel();
    if (_clientCreated) _client.disconnect();
    await _updates.close();
  }
}
