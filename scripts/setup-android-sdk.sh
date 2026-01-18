#!/usr/bin/env bash
set -euo pipefail

ANDROID_HOME=${ANDROID_HOME:-/opt/android-sdk}
export ANDROID_HOME
export ANDROID_SDK_ROOT="$ANDROID_HOME"

mkdir -p "$ANDROID_HOME/cmdline-tools"

SDK_ZIP_URL="https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip"
SDK_ZIP_PATH="$ANDROID_HOME/cmdline-tools/commandlinetools.zip"

tmp_dir=$(mktemp -d)
cleanup() {
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

if [ ! -d "$ANDROID_HOME/cmdline-tools/latest" ]; then
  echo "Downloading Android command line tools to $SDK_ZIP_PATH"
  curl -sSL "$SDK_ZIP_URL" -o "$SDK_ZIP_PATH"
  unzip -q "$SDK_ZIP_PATH" -d "$tmp_dir"
  mkdir -p "$ANDROID_HOME/cmdline-tools/latest"
  mv "$tmp_dir/cmdline-tools"/* "$ANDROID_HOME/cmdline-tools/latest/"
fi

export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"

INSTALL_ANDROID_EMULATOR=${INSTALL_ANDROID_EMULATOR:-false}

set +e
yes | sdkmanager --sdk_root="$ANDROID_HOME" --licenses >/dev/null
license_status=$?
set -e
if [ $license_status -ne 0 ] && [ $license_status -ne 141 ]; then
  exit $license_status
fi

sdk_packages=(
  "platform-tools"
  "platforms;android-28"
  "platforms;android-36"
  "build-tools;36.0.0"
)

if [ "$INSTALL_ANDROID_EMULATOR" = "true" ]; then
  sdk_packages+=(
    "emulator"
    "system-images;android-28;google_apis;x86_64"
    "system-images;android-36;google_apis;x86_64"
  )
fi

sdkmanager --sdk_root="$ANDROID_HOME" "${sdk_packages[@]}"

echo "Android SDK installed at $ANDROID_HOME"
