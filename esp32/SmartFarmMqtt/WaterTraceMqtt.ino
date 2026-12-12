#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <PubSubClient.h>
#include <DHT.h>

const char *WIFI_SSID = "POCOF6";
const char *WIFI_PASSWORD = "EDI12345";
const char *MQTT_HOST = "7a973b6283844a0da7918c06127281fd.s1.eu.hivemq.cloud";
const uint16_t MQTT_PORT = 8883;
const char *MQTT_USERNAME = "WATERTRACE";
const char *MQTT_PASSWORD = "WATERTRACE";
const char *TELEMETRY_TOPIC = "home/water/data";
const char *COMMAND_TOPIC = "home/water/command";

#define WATER_LEVEL 7
#define SOIL1 8
#define SOIL2 9
#define DHTPIN 10
#define FLOW_SENSOR 11
#define RAIN_DO 14
#define RAIN_AO 15
#define SOLENOID 12
#define PUMP1 13
#define PUMP2 16
#define RELAY_ON LOW
#define RELAY_OFF HIGH
#define DHTTYPE DHT22

const int SOIL_DRY = 30, SOIL_WET = 60, MIN_WATER = 20;
const float FLOW_CALIBRATION = 5.5;
const unsigned long SAMPLE_MS = 2000, RETRY_MS = 5000;
const unsigned long VALVE_OPEN_DELAY_MS = 1000;
const unsigned long MAX_PUMP_RUN_MS = 60000;

DHT dht(DHTPIN, DHTTYPE);
WiFiClientSecure secureClient;
PubSubClient mqtt(secureClient);
volatile unsigned long pulseCount = 0;
portMUX_TYPE mux = portMUX_INITIALIZER_UNLOCKED;

float totalLitres = 0;
bool desiredPump1 = false, desiredPump2 = false;
bool pump1Status = false, pump2Status = false, solenoidStatus = false;
bool manualMode = false;
bool allocationMode = false, autoLock1 = false, autoLock2 = false;
bool suspendAllocationOnRain = true;
float allocation1 = 0, allocation2 = 0;
float zone1DeliveredLitres = 0, zone2DeliveredLitres = 0;
String allocationStatus = "idle";
unsigned long pump1StartedAt = 0, pump2StartedAt = 0;
unsigned long valveOpenedAt = 0, lastSample = 0, lastRetry = 0;

void IRAM_ATTR countPulse() {
  portENTER_CRITICAL_ISR(&mux); pulseCount++; portEXIT_CRITICAL_ISR(&mux);
}

bool jsonBool(const String &body, const char *name, bool fallback) {
  String key = String("\"") + name + "\":";
  int at = body.indexOf(key);
  if (at < 0) return fallback;
  at += key.length();
  while (at < (int)body.length() && body[at] == ' ') at++;
  if (body.startsWith("true", at)) return true;
  if (body.startsWith("false", at)) return false;
  return fallback;
}

float jsonFloat(const String &body, const char *name, float fallback) {
  String key = String("\"") + name + "\":";
  int at = body.indexOf(key);
  if (at < 0) return fallback;
  at += key.length();
  while (at < (int)body.length() && body[at] == ' ') at++;
  int end = at;
  while (end < (int)body.length() && body[end] != ',' && body[end] != '}') end++;
  return body.substring(at, end).toFloat();
}

void applyCommand(const String &body) {
  String command = body;
  command.replace(" ", "");
  command.replace("\n", "");
  command.replace("\r", "");
  command.replace("\t", "");

  if (command.indexOf("\"stop\":true") >= 0 || command == "stop") {
    desiredPump1 = false; desiredPump2 = false;
    allocationMode = false; manualMode = true; allocationStatus = "emergency_stop";
    return;
  }
  if (command.indexOf("\"mode\":\"allocation\"") >= 0) {
    allocation1 = max(0.0f, jsonFloat(command, "allocation1", 0));
    allocation2 = max(0.0f, jsonFloat(command, "allocation2", 0));
    suspendAllocationOnRain = jsonBool(command, "suspendOnRain", true);
    zone1DeliveredLitres = 0; zone2DeliveredLitres = 0;
    desiredPump1 = false; desiredPump2 = false;
    allocationMode = true; manualMode = false; allocationStatus = "queued";
    autoLock1 = false; autoLock2 = false;
    return;
  }
  if (command.indexOf("\"mode\":\"auto\"") >= 0 || command == "auto" ||
      command.indexOf("\"manualMode\":false") >= 0) {
    manualMode = false; allocationMode = false;
    desiredPump1 = false; desiredPump2 = false;
    allocationStatus = "idle";
    Serial.println("Mode: AUTO");
    return;
  }
  if (command.indexOf("\"mode\":\"manual\"") >= 0 || command == "manual") {
    manualMode = true; allocationMode = false;
    desiredPump1 = false; desiredPump2 = false;
    allocationStatus = "idle";
    return;
  }
  manualMode = true;
  allocationMode = false;
  if (command.indexOf("\"pump1\":true") >= 0) autoLock1 = false;
  if (command.indexOf("\"pump2\":true") >= 0) autoLock2 = false;
  desiredPump1 = jsonBool(command, "pump1", desiredPump1);
  desiredPump2 = jsonBool(command, "pump2", desiredPump2);
  Serial.printf("Command: pump1=%s pump2=%s\n",
                desiredPump1 ? "ON" : "OFF", desiredPump2 ? "ON" : "OFF");
}

void mqttMessage(char *topic, byte *payload, unsigned int length) {
  if (strcmp(topic, COMMAND_TOPIC) != 0) return;
  String body;
  for (unsigned int i = 0; i < length; i++) body += (char)payload[i];
  applyCommand(body);
}

void connectMqtt() {
  if (WiFi.status() != WL_CONNECTED || mqtt.connected()) return;
  if (millis() - lastRetry < RETRY_MS) return;
  lastRetry = millis();
  String id = String("WaterTrace-") + String((uint32_t)ESP.getEfuseMac(), HEX);
  Serial.print("Connecting MQTT... ");
  if (mqtt.connect(id.c_str(), MQTT_USERNAME, MQTT_PASSWORD)) {
    Serial.println("connected"); mqtt.subscribe(COMMAND_TOPIC);
  } else Serial.printf("failed (%d)\n", mqtt.state());
}

void automaticTargets(int soil1, int soil2, int water, bool rain) {
  if (water < MIN_WATER || rain) { desiredPump1 = false; desiredPump2 = false; return; }
  if (soil1 < SOIL_DRY && !autoLock1) desiredPump1 = true;
  if (soil1 >= SOIL_WET) { desiredPump1 = false; autoLock1 = false; }
  if (soil2 < SOIL_DRY && !autoLock2) desiredPump2 = true;
  if (soil2 >= SOIL_WET) { desiredPump2 = false; autoLock2 = false; }
}

void updateAllocation(float flowRate, float elapsed, bool waterSafe, bool raining) {
  if (!allocationMode) return;
  if (!mqtt.connected()) {
    desiredPump1 = false; desiredPump2 = false; allocationMode = false;
    manualMode = true; allocationStatus = "mqtt_lost"; return;
  }
  if (!waterSafe || (raining && suspendAllocationOnRain)) {
    desiredPump1 = false; desiredPump2 = false; allocationMode = false;
    manualMode = true;
    allocationStatus = !waterSafe ? "low_water_stop" : "rain_suspended";
    return;
  }
  if (pump1Status) zone1DeliveredLitres += flowRate * elapsed / 60.0f;
  if (pump2Status) zone2DeliveredLitres += flowRate * elapsed / 60.0f;
  if (pump1Status && zone1DeliveredLitres >= allocation1) desiredPump1 = false;
  if (pump2Status && zone2DeliveredLitres >= allocation2) desiredPump2 = false;
  if (pump1Status && millis() - pump1StartedAt >= MAX_PUMP_RUN_MS) {
    desiredPump1 = false; autoLock1 = true;
  }
  if (pump2Status && millis() - pump2StartedAt >= MAX_PUMP_RUN_MS) {
    desiredPump2 = false; autoLock2 = true;
  }
  if (!desiredPump1 && !desiredPump2) {
    if (allocation1 > zone1DeliveredLitres && !autoLock1) desiredPump1 = true;
    else if (allocation2 > zone2DeliveredLitres && !autoLock2) desiredPump2 = true;
  }
  if (desiredPump1) { desiredPump2 = false; allocationStatus = "running_zone_1"; }
  else if (desiredPump2) { allocationStatus = "running_zone_2"; }
  else { allocationMode = false; allocationStatus = "complete_or_limited"; }
}

void applyRelays(bool safeToRun) {
  bool runPump1 = safeToRun && desiredPump1;
  bool runPump2 = safeToRun && desiredPump2;
  bool valveRequired = runPump1 || runPump2;
  if (valveRequired && !solenoidStatus) {
    digitalWrite(SOLENOID, RELAY_ON); solenoidStatus = true; valveOpenedAt = millis();
  }
  bool ready = solenoidStatus && millis() - valveOpenedAt >= VALVE_OPEN_DELAY_MS;
  bool wasPump1 = pump1Status, wasPump2 = pump2Status;
  pump1Status = runPump1 && ready; pump2Status = runPump2 && ready;
  if (pump1Status && !wasPump1) pump1StartedAt = millis();
  if (pump2Status && !wasPump2) pump2StartedAt = millis();
  digitalWrite(PUMP1, pump1Status ? RELAY_ON : RELAY_OFF);
  digitalWrite(PUMP2, pump2Status ? RELAY_ON : RELAY_OFF);
  if (!valveRequired) {
    digitalWrite(PUMP1, RELAY_OFF); digitalWrite(PUMP2, RELAY_OFF);
    digitalWrite(SOLENOID, RELAY_OFF);
    pump1Status = false; pump2Status = false; solenoidStatus = false;
  }
}

void publishTelemetry(int water, int soil1, int soil2, int rainPercent, bool rain,
                      float temperature, float humidity, float flowRate) {
  if (!mqtt.connected()) return;
  String payload = "{\"waterLevel\":" + String(water);
  payload += ",\"soilMoisture1\":" + String(soil1);
  payload += ",\"soilMoisture2\":" + String(soil2);
  payload += ",\"temperature\":" + (isnan(temperature) ? String("null") : String(temperature, 2));
  payload += ",\"humidity\":" + (isnan(humidity) ? String("null") : String(humidity, 2));
  payload += ",\"rainPercent\":" + String(rainPercent);
  payload += ",\"rainDetected\":" + String(rain ? "true" : "false");
  payload += ",\"flowRate\":" + String(flowRate, 2);
  payload += ",\"totalLitres\":" + String(totalLitres, 3);
  payload += ",\"pump1\":" + String(pump1Status ? "true" : "false");
  payload += ",\"pump2\":" + String(pump2Status ? "true" : "false");
  payload += ",\"solenoid\":" + String(solenoidStatus ? "true" : "false");
  payload += ",\"manualMode\":" + String(manualMode ? "true" : "false");
  payload += ",\"mode\":\"" + String(allocationMode ? "allocation" : (manualMode ? "manual" : "auto")) + "\"";
  // Keep tank safety separate from the rain policy. `safeToRun` means the
  // reservoir level clears MIN_WATER; rain suspension is reported separately.
  payload += ",\"safeToRun\":" +
             String(water >= MIN_WATER ? "true" : "false") + "}";
  payload.remove(payload.length() - 1);
  payload += ",\"autoLock1\":" + String(autoLock1 ? "true" : "false");
  payload += ",\"autoLock2\":" + String(autoLock2 ? "true" : "false");
  payload += ",\"allocation1\":" + String(allocation1, 3);
  payload += ",\"allocation2\":" + String(allocation2, 3);
  payload += ",\"zone1DeliveredLitres\":" + String(zone1DeliveredLitres, 3);
  payload += ",\"zone2DeliveredLitres\":" + String(zone2DeliveredLitres, 3);
  payload += ",\"allocationStatus\":\"" + allocationStatus + "\"}";
  mqtt.publish(TELEMETRY_TOPIC, payload.c_str(), true);
  Serial.println(payload);
}

void setup() {
  Serial.begin(115200);
  pinMode(PUMP1, OUTPUT); pinMode(PUMP2, OUTPUT); pinMode(SOLENOID, OUTPUT);
  digitalWrite(PUMP1, RELAY_OFF); digitalWrite(PUMP2, RELAY_OFF); digitalWrite(SOLENOID, RELAY_OFF);
  pinMode(WATER_LEVEL, INPUT); pinMode(SOIL1, INPUT); pinMode(SOIL2, INPUT);
  pinMode(RAIN_DO, INPUT); pinMode(RAIN_AO, INPUT); pinMode(FLOW_SENSOR, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(FLOW_SENSOR), countPulse, FALLING);
  analogReadResolution(12); dht.begin();
  WiFi.mode(WIFI_STA); WiFi.setAutoReconnect(true); WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  secureClient.setInsecure();
  mqtt.setServer(MQTT_HOST, MQTT_PORT); mqtt.setCallback(mqttMessage); mqtt.setBufferSize(1024);
  lastSample = millis();
}

void loop() {
  if (WiFi.status() != WL_CONNECTED || !mqtt.connected()) {
    if (pump1Status || pump2Status || desiredPump1 || desiredPump2) {
      desiredPump1 = false; desiredPump2 = false;
      if (allocationMode) allocationStatus = "mqtt_or_wifi_lost";
      allocationMode = false; manualMode = true;
      applyRelays(false);
    }
    connectMqtt();
  }
  if (mqtt.connected() && !mqtt.loop()) {
    desiredPump1 = false; desiredPump2 = false;
    if (allocationMode) allocationStatus = "mqtt_lost";
    allocationMode = false; manualMode = true;
    applyRelays(false);
  }
  unsigned long now = millis();
  if (now - lastSample < SAMPLE_MS) { delay(10); return; }
  float elapsed = (now - lastSample) / 1000.0; lastSample = now;
  int waterRaw = analogRead(WATER_LEVEL), soil1Raw = analogRead(SOIL1), soil2Raw = analogRead(SOIL2);
  int rainRaw = analogRead(RAIN_AO); bool raining = digitalRead(RAIN_DO) == LOW;
  int water = constrain(map(waterRaw, 0, 4095, 0, 100), 0, 100);
  int soil1 = constrain(map(soil1Raw, 4095, 0, 0, 100), 0, 100);
  int soil2 = constrain(map(soil2Raw, 4095, 0, 0, 100), 0, 100);
  int rainPercent = constrain(map(rainRaw, 4095, 0, 0, 100), 0, 100);
  float temperature = dht.readTemperature(), humidity = dht.readHumidity();
  portENTER_CRITICAL(&mux); unsigned long pulses = pulseCount; pulseCount = 0; portEXIT_CRITICAL(&mux);
  float flowRate = pulses / (FLOW_CALIBRATION * elapsed); totalLitres += (flowRate * elapsed) / 60.0;
  bool waterSafe = water >= MIN_WATER;
  bool rainAllowed = allocationMode && !suspendAllocationOnRain;
  bool irrigationPermitted = waterSafe && (!raining || rainAllowed);
  if (!raining && allocationStatus == "rain_suspended") allocationStatus = "idle";
  else if (raining && !allocationMode) allocationStatus = "rain_suspended";
  if (!irrigationPermitted && (desiredPump1 || desiredPump2)) {
    desiredPump1 = false; desiredPump2 = false;
    if (allocationMode) {
      allocationMode = false; manualMode = true;
      allocationStatus = !waterSafe ? "low_water_stop" : "rain_suspended";
    }
    else if (raining) allocationStatus = "rain_suspended";
  }
  if (pump1Status && millis() - pump1StartedAt >= MAX_PUMP_RUN_MS) {
    desiredPump1 = false; autoLock1 = true;
    if (allocationMode) allocationStatus = "zone_1_runtime_limit";
  }
  if (pump2Status && millis() - pump2StartedAt >= MAX_PUMP_RUN_MS) {
    desiredPump2 = false; autoLock2 = true;
    if (allocationMode) allocationStatus = "zone_2_runtime_limit";
  }
  if (!manualMode && !allocationMode) automaticTargets(soil1, soil2, water, raining);
  updateAllocation(flowRate, elapsed, waterSafe, raining);
  applyRelays(irrigationPermitted);
  publishTelemetry(water, soil1, soil2, rainPercent, raining, temperature, humidity, flowRate);
  delay(10);
}
