# Tela Android Workspace

This repository contains the base Android workspace for the Tela project.

## Android compatibility target

- **Minimum supported OS:** Android 9 (API 28)
- **Target OS range:** Android 9 through Android 16 (API 28–36)
- **Compile/target SDK:** Android 16 / API 36

This matches the request for backwards compatibility across Android 9–16 devices commonly in use from Mexico through Chile.

## Android SDK setup for local development

Set the Android SDK root to match the container default:

```bash
export ANDROID_HOME=/opt/android-sdk
export ANDROID_SDK_ROOT=/opt/android-sdk
```

Install the SDK toolchain, emulator binaries, and required API levels:

```bash
./scripts/setup-android-sdk.sh
```
