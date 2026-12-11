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

Do not add broker credentials to tracked source. Supply the account's current
credentials through compile-time defines. In PowerShell, set the environment
variables locally (do not commit them), then run:

```powershell
$env:MQTT_HOST = '7a973b6283844a0da7918c06127281fd.s1.eu.hivemq.cloud'
$env:MQTT_USERNAME = '<your HiveMQ username>'
$env:MQTT_PASSWORD = '<your HiveMQ password>'
flutter run --release -d <device-id> `
  --dart-define=MQTT_HOST=$env:MQTT_HOST `
  --dart-define=MQTT_USERNAME=$env:MQTT_USERNAME `
  --dart-define=MQTT_PASSWORD=$env:MQTT_PASSWORD
```

Compile-time defines are embedded in the application binary. They are suitable
for a controlled prototype, but are not a secret store for a publicly
distributed app. Use a broker proxy or short-lived scoped credentials before
public release.

## Telemetry contract

The app accepts the firmware fields `waterLevel`, `soilMoisture1`,
`soilMoisture2`, `temperature`, `humidity`, `rainPercent`, `rainDetected`,
`flowRate`, `totalLitres`, `pump1`, `pump2`, `manualMode`, `mode`, `safeToRun`,
`autoLock1`, and `autoLock2`. Missing or invalid fields are called out and do
not overwrite the last valid value. The supplied firmware publishes retained
telemetry.

## Commands

| Action | Payload |
|---|---|
| Pump 1 on/off | `{"pump1":true}` / `{"pump1":false}` |
| Pump 2 on/off | `{"pump2":true}` / `{"pump2":false}` |
| Manual mode | `manual` |
| Automatic mode | `auto` |
| Emergency stop | `{"stop":true}` |

The firmware interprets individual pump commands as manual control. `auto`
returns control to the firmware's automatic soil-moisture loop.

## Firmware limitations shown in the application

- The project requirement says stop below 20% tank level; supplied firmware
  currently uses `MIN_WATER = 1`. The app reports firmware `safeToRun` and flags
  the mismatch instead of claiming a 20% hardware interlock.
- Firmware soil thresholds are 25% to start and 60% to stop. Automatic pump
  runs are limited to 60 seconds and expose per-pump safety locks.
- Rain detection is displayed, but the supplied `automaticIrrigation()` does not
  use rain to inhibit watering.
- Priority ranking and tank-volume allocation are not implemented by the
  supplied firmware and are marked pending in the app.

## Local history

SQLite stores sensor samples and telemetry-confirmed pump, mode, safety,
connection, rain, and emergency-stop events on Android, iOS, macOS, Windows,
and Linux. The current web build has no SQLite browser storage adapter.
