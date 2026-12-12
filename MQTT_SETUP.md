# WATER-TRACE MQTT setup

The Flutter app and the supplied ESP32-S3 firmware use this MQTT contract:

| Setting | Value |
|---|---|
| Broker | `7a973b6283844a0da7918c06127281fd.s1.eu.hivemq.cloud` |
| Native MQTT over TLS | `8883` |
| MQTT over WebSocket (web build) | `8884`, `/mqtt` |
| Telemetry topic | `home/water/data` |
| Command topic | `home/water/command` |

Native clients subscribe to telemetry on connect and reconnect. Commands are
sent only while MQTT is connected. Pump status and mode remain telemetry-driven;
a successful publish is shown as a sent request, not as a completed hardware
operation.

## Configure credentials

Do not add broker credentials to tracked source. Copy
`mqtt.local.example.json` to the ignored `mqtt.local.json`, fill in the current
HiveMQ credentials, and keep that local file untracked. Run:

```powershell
Copy-Item mqtt.local.example.json mqtt.local.json
flutter run --release -d <device-id> --dart-define-from-file=mqtt.local.json
```

Use the same `--dart-define-from-file=mqtt.local.json` option with
`flutter build apk --release` when building an installable APK.

Compile-time defines are embedded in the application binary. They are suitable
for a controlled prototype, but are not a secret store for a publicly
distributed app. Use a broker proxy or short-lived scoped credentials before
public release.

## Telemetry contract

The app accepts the firmware fields `waterLevel`, `soilMoisture1`,
`soilMoisture2`, `temperature`, `humidity`, `rainPercent`, `rainDetected`,
`flowRate`, `totalLitres`, `pump1`, `pump2`, `manualMode`, `mode`, `safeToRun`,
`autoLock1`, and `autoLock2`. Allocation firmware additionally publishes
`allocationStatus`, `allocation1`, `allocation2`, `zone1DeliveredLitres` and
`zone2DeliveredLitres`. Missing or invalid fields are called out and do not
overwrite the last valid value. The supplied firmware publishes retained
telemetry.

## Commands

| Action | Payload |
|---|---|
| Pump 1 on/off | `{"pump1":true}` / `{"pump1":false}` |
| Pump 2 on/off | `{"pump2":true}` / `{"pump2":false}` |
| Manual mode | `manual` |
| Automatic mode | `auto` |
| Emergency stop | `{"stop":true}` |
| Run app-calculated allocation | `{"mode":"allocation","allocation1":<litres>,"allocation2":<litres>,"suspendOnRain":true}` |

The firmware interprets individual pump commands as manual control. `auto`
returns control to the firmware's automatic soil-moisture loop.

Allocation mode takes the two calculated litre amounts and runs the zones
sequentially. Telemetry reports `allocationStatus`, `allocation1`,
`allocation2`, `zone1DeliveredLitres` and `zone2DeliveredLitres`. The shared
flow sensor measures the active zone. Emergency stop, water-level safety,
configured rain suspension, MQTT-loss shutdown and the 60-second per-pump run
limit stay on the ESP32.

## Allocation model

SQLite stores two zone configurations, custom crop profiles, tank settings,
allocation previews/requests and per-zone delivered-water records. The app
uses area, crop name, low/medium/high priority and low/medium/high moisture
target. It starts with generic crop estimates (`K = 10`, urgency `0.5`) so
farmers do not need to enter those technical values. These are software
defaults, not validated crop recommendations. Temperature adjustment uses
the requested defaults (25°C, 0.02 coefficient, 0.8–1.5 clamp).

The normalized water-use urgency is calculated as
`clamp(1 - prior-24-hour delivered litres / current demand, 0, 1)`; this is an
explicit application heuristic because the project gives no exact formula for
that score component. Priority weights follow the requested 50/25/15/10 mix.

The checked-in firmware sketch currently uses `MIN_WATER = 20`, soil auto
thresholds of 30% start / 60% stop, a 60-second pump limit, and suspends both
automatic and allocation irrigation during rain. The previously supplied
final hardware sketch used `MIN_WATER = 1` and a 25% start threshold, and did
not contain the checked-in sketch's solenoid output. Verify which sketch and
wiring are on the ESP32-S3 before flashing or relying on these values. The app
reports hardware telemetry; its 20% allocation reserve is separately set in
Tank Settings and is not a replacement for firmware water safety.

## Local history

SQLite stores sensor samples and telemetry-confirmed pump, mode, safety,
connection, rain, and emergency-stop events on Android, iOS, macOS, Windows,
and Linux. The current web build has no SQLite browser storage adapter.
