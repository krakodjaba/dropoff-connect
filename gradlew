#!/usr/bin/env sh
set -eu

APP_HOME=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
case "$(uname -s 2>/dev/null || true)" in
  MINGW*|MSYS*|CYGWIN*)
    if ! command -v powershell.exe >/dev/null 2>&1; then
      echo "ERROR: powershell.exe was not found. Run gradlew.bat from CMD or PowerShell." >&2
      exit 1
    fi
    PS_SCRIPT=$(cygpath -w "$APP_HOME/scripts/bootstrap-gradle.ps1")
    exec powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "$PS_SCRIPT" "$@"
    ;;
esac

PROPERTIES="$APP_HOME/gradle/wrapper/gradle-wrapper.properties"
DIST_URL=$(sed -n 's/^distributionUrl=//p' "$PROPERTIES" | sed 's/\\:/:/g' | head -n 1)
EXPECTED_SHA=$(sed -n 's/^distributionSha256Sum=//p' "$PROPERTIES" | head -n 1)
case "$DIST_URL" in
  https://services.gradle.org/distributions/gradle-*-bin.zip) ;;
  *) echo "ERROR: only the pinned official Gradle -bin URL is accepted." >&2; exit 1 ;;
esac
[ "${#EXPECTED_SHA}" -eq 64 ] || { echo "ERROR: missing/invalid distributionSha256Sum." >&2; exit 1; }
VERSION=${DIST_URL##*/gradle-}
VERSION=${VERSION%-bin.zip}

GRADLE_USER_HOME=${GRADLE_USER_HOME:-"$HOME/.gradle"}
CACHE_ROOT="$GRADLE_USER_HOME/dropoff-wrapper/dists"
INSTALL_DIR="$CACHE_ROOT/gradle-$VERSION"
GRADLE_BIN="$INSTALL_DIR/bin/gradle"
ARCHIVE="$CACHE_ROOT/gradle-$VERSION-bin.zip"
mkdir -p "$CACHE_ROOT"

if [ ! -x "$GRADLE_BIN" ]; then
  if [ ! -f "$ARCHIVE" ]; then
    PART="$ARCHIVE.part"
    rm -f "$PART"
    echo "Downloading Gradle $VERSION from the official Gradle distribution service..."
    if command -v curl >/dev/null 2>&1; then
      curl --fail --location --silent --show-error "$DIST_URL" --output "$PART"
    elif command -v wget >/dev/null 2>&1; then
      wget -q "$DIST_URL" -O "$PART"
    else
      echo "ERROR: curl or wget is required." >&2
      exit 1
    fi
    mv "$PART" "$ARCHIVE"
  fi

  if command -v sha256sum >/dev/null 2>&1; then
    ACTUAL_SHA=$(sha256sum "$ARCHIVE" | awk '{print $1}')
  elif command -v shasum >/dev/null 2>&1; then
    ACTUAL_SHA=$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')
  else
    echo "ERROR: sha256sum or shasum is required to verify Gradle." >&2
    exit 1
  fi
  if [ "$(printf '%s' "$ACTUAL_SHA" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$EXPECTED_SHA" | tr '[:upper:]' '[:lower:]')" ]; then
    rm -f "$ARCHIVE"
    echo "ERROR: Gradle distribution SHA-256 mismatch; archive deleted." >&2
    exit 1
  fi

  STAGE="$CACHE_ROOT/staging-$VERSION-$$"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  if ! command -v unzip >/dev/null 2>&1; then
    echo "ERROR: unzip is required." >&2
    exit 1
  fi
  unzip -q "$ARCHIVE" -d "$STAGE"
  [ -x "$STAGE/gradle-$VERSION/bin/gradle" ] || { rm -rf "$STAGE"; echo "ERROR: invalid Gradle archive." >&2; exit 1; }
  rm -rf "$INSTALL_DIR"
  mv "$STAGE/gradle-$VERSION" "$INSTALL_DIR"
  rm -rf "$STAGE"
fi

exec "$GRADLE_BIN" "$@"
