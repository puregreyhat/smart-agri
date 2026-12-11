# AquaCrop

A responsive Flutter prototype for a two-zone smart irrigation system with one shared water pump. It runs on Web, Android, iOS, macOS, and Windows from one Dart codebase.

## Run

```sh
flutter pub get
flutter run -d chrome
```

Use any installed Flutter device instead of `chrome` for desktop or mobile.

Open `/demo` (on Flutter Web this is normally `/#/demo`) for the interactive
two-zone system walkthrough. It compares high-demand sugarcane with low-demand
pearl millet, animates the shared pump and water paths, and demonstrates the
rain-delay decision.

## Verify

```sh
flutter analyze
flutter test
flutter build web
```

## Current prototype

- A calm Home screen for daily use and a detailed Dashboard for technical data
- Two displayed crop zones; Zone 1 uses the physical soil probe and Zone 2 is clearly marked as demo-only until a second probe is added
- One shared pump with working simulated start/stop control
- Automatic/manual modes, weather forecast, charts, planning, alerts, crop profiles, and settings
- Responsive sidebar navigation on desktop and bottom navigation on mobile
- DHT22, raw soil ADC, raw water-level ADC, rain state, and 2.5-second flow-pulse readings matching the supplied ESP32-S3 sketch
- Optional HiveMQ live mode with native TLS and browser WebSocket transports

## Connect the hardware later

`lib/farm_data.dart` contains the small `FarmService` boundary. Copy `.env.example` to the Git-ignored `.env` and set the MQTT values. Flutter reads `MQTT_HOST`, `MQTT_USERNAME`, and `MQTT_PASSWORD` through compile-time defines; the local `lib/local_secrets.dart` remains a fallback. See [MQTT_SETUP.md](MQTT_SETUP.md) for the topics and payload.

The supplied ESP32 firmware is a separate Arduino/C++ project. It currently reads one soil probe, a DHT22, rain state, water level, and flow pulses but only prints to Serial. It must publish the documented telemetry JSON before the app can receive live data. It also needs relay handling before the website can safely control the pump.

## Telegram alerts

The Dart Telegram service subscribes to the same HiveMQ telemetry and keeps the bot token out of Flutter web builds. It supports `/start`, `/status`, `/alerts_on`, `/alerts_off`, `/settings`, and `/help`, and automatically registers those commands with Telegram.

The Telegram service reads `.env` values from the process environment; its token is never passed to Flutter. With `.env` filled in, start the bot from a shell with:

```sh
set -a
. ./.env
set +a
dart run bin/telegram_bot.dart --check
```

When every check succeeds, start the bot service from the same sourced shell:

```sh
dart run bin/telegram_bot.dart
```

For Flutter, source the same file and pass only the MQTT settings as compile-time defines:

```sh
set -a
. ./.env
set +a
flutter run -d chrome \
  --dart-define="MQTT_HOST=$MQTT_HOST" \
  --dart-define="MQTT_USERNAME=$MQTT_USERNAME" \
  --dart-define="MQTT_PASSWORD=$MQTT_PASSWORD"
```

Then open a private chat with the bot and send `/start`. The first private chat is saved as the bot owner in the ignored `.telegram_bot_state.json` file. The service alerts once when soil moisture falls below 35%, the tank falls below 20%, temperature reaches 38°C, or rain is detected. It will not repeat an alert until that condition clears and occurs again.

Do not put the Telegram token in Dart source, Flutter build arguments, or ESP32 firmware. Revoke any token that has been pasted into chat and run the service with the replacement token.
