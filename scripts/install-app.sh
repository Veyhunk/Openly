#!/bin/bash
# Build on demand, install Openly.app into /Applications, restart it, and print machine-readable status.
set -eu

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_APP="$PROJECT_DIR/.build/Openly.app"
BUILD_BINARY="$BUILD_APP/Contents/MacOS/Openly"
INSTALL_APP="/Applications/Openly.app"
TEMP_APP="/Applications/.Openly.app.tmp.$$"
FORCE_BUILD=0
NO_BUILD=0
NO_LAUNCH=0

for argument in "$@"; do
  case "$argument" in
    --force) FORCE_BUILD=1 ;;
    --no-build) NO_BUILD=1 ;;
    --no-launch) NO_LAUNCH=1 ;;
    -h|--help)
      printf '%s\n' '用法：scripts/install-app.sh [--force] [--no-build] [--no-launch]'
      exit 0
      ;;
    *) printf 'OPENLY_INSTALL_STATUS=failed\nOPENLY_ERROR=unknown_argument:%s\n' "$argument"; exit 2 ;;
  esac
done

printf 'OPENLY_PROJECT=%s\n' "$PROJECT_DIR"
printf 'OPENLY_INSTALL_PATH=%s\n' "$INSTALL_APP"

needs_build() {
  [ "$FORCE_BUILD" -eq 1 ] && return 0
  [ -n "${OPENLY_ICON_BUILD_DIR:-}" ] && return 0
  [ -x "$BUILD_BINARY" ] || return 0
  if [ -n "${OPENLY_SIGNING_IDENTITY:-}" ] &&
     [ "$(cat "$PROJECT_DIR/.build/openly-signing-identity" 2>/dev/null || true)" != "$OPENLY_SIGNING_IDENTITY" ]; then
    return 0
  fi
  if find "$PROJECT_DIR/Assets/OpenlyIcon.icon" -type f \
      -newer "$BUILD_APP/Contents/Info.plist" -print -quit 2>/dev/null | grep . >/dev/null; then
    return 0
  fi
  if find "$PROJECT_DIR/Sources" "$PROJECT_DIR/BridgeHost" "$PROJECT_DIR/BrowserExtension" \
      "$PROJECT_DIR/SafariExtension" "$PROJECT_DIR/Package.swift" "$PROJECT_DIR/scripts/package-app.py" \
      "$PROJECT_DIR/scripts/package-browser-extensions.py" \
      -type f -newer "$BUILD_BINARY" -print -quit 2>/dev/null | grep . >/dev/null; then
    return 0
  fi
  return 1
}

if [ "$NO_BUILD" -eq 1 ]; then
  if [ ! -x "$BUILD_BINARY" ]; then
    printf 'OPENLY_INSTALL_STATUS=failed\nOPENLY_ERROR=release_artifact_missing\n'
    exit 3
  fi
  printf 'OPENLY_BUILD_ACTION=reused_forced\n'
elif needs_build; then
  printf 'OPENLY_BUILD_ACTION=compile_release\n'
  python3 "$PROJECT_DIR/scripts/package-app.py" release >/tmp/openly-install-package.$$.log 2>&1 || {
    cat /tmp/openly-install-package.$$.log
    rm -f /tmp/openly-install-package.$$.log
    printf 'OPENLY_INSTALL_STATUS=failed\nOPENLY_ERROR=release_build_failed\n'
    exit 4
  }
  cat /tmp/openly-install-package.$$.log
  rm -f /tmp/openly-install-package.$$.log
else
  printf 'OPENLY_BUILD_ACTION=reused_current\n'
fi

if [ ! -d "$BUILD_APP" ] || [ ! -x "$BUILD_BINARY" ]; then
  printf 'OPENLY_INSTALL_STATUS=failed\nOPENLY_ERROR=release_bundle_invalid\n'
  exit 5
fi

printf 'OPENLY_BUILD_APP=%s\n' "$BUILD_APP"

openly_pids() {
  ps ax -o pid= -o command= | awk -v self="$$" '
    $1 != self && ($0 ~ /\/Openly\.app\/Contents\//) { print $1 }
  '
}

stop_all_openly_processes() {
  local stopped=0 attempt pid remaining
  for attempt in 1 2 3 4 5 6; do
    remaining="$(openly_pids)"
    [ -z "$remaining" ] && break
    for pid in $remaining; do
      kill "$pid" 2>/dev/null || true
      stopped=$((stopped + 1))
    done
    sleep 0.5
  done
  remaining="$(openly_pids)"
  if [ -n "$remaining" ]; then
    for pid in $remaining; do kill -KILL "$pid" 2>/dev/null || true; done
    sleep 0.5
    remaining="$(openly_pids)"
  fi
  printf 'OPENLY_OLD_PROCESSES_STOPPED=%s\n' "$stopped"
  if [ -n "$remaining" ]; then
    printf 'OPENLY_PROCESS_STATUS=not_cleared\nOPENLY_INSTALL_STATUS=failed\nOPENLY_ERROR=old_processes_remain\n'
    exit 7
  fi
  printf 'OPENLY_ALL_PROCESSES_CLEARED=true\n'
}

# 清理所有安装版、项目构建版和桥接进程，避免旧进程继续持有旧代码和旧窗口。
stop_all_openly_processes

rm -rf "$TEMP_APP"
ditto "$BUILD_APP" "$TEMP_APP" || {
  printf 'OPENLY_INSTALL_STATUS=failed\nOPENLY_ERROR=copy_to_application_staging_failed\n'
  rm -rf "$TEMP_APP"
  exit 6
}
rm -rf "$INSTALL_APP"
mv "$TEMP_APP" "$INSTALL_APP"
printf 'OPENLY_APP_REPLACED=true\n'

refresh_openly_icon() {
  # ditto preserves old directory timestamps, which can leave the previous icon cached.
  touch "$INSTALL_APP" "$INSTALL_APP/Contents" "$INSTALL_APP/Contents/Info.plist"
  local lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  if [ -x "$lsregister" ]; then
    "$lsregister" -f "$INSTALL_APP" || printf 'OPENLY_ICON_REGISTRATION=failed\n' >&2
  fi
}

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INSTALL_APP/Contents/Info.plist" 2>/dev/null || true)"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INSTALL_APP/Contents/Info.plist" 2>/dev/null || true)"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INSTALL_APP/Contents/Info.plist" 2>/dev/null || true)"
printf 'OPENLY_INSTALLED_BUNDLE_ID=%s\n' "$bundle_id"
printf 'OPENLY_INSTALLED_VERSION=%s\n' "$version"
printf 'OPENLY_INSTALLED_BUILD=%s\n' "$build"

if [ "$NO_LAUNCH" -eq 1 ]; then
  refresh_openly_icon
  printf 'OPENLY_LAUNCH_ACTION=skipped\nOPENLY_PROCESS_STATUS=not_started\nOPENLY_MANUAL_PERMISSION_CHECK_REQUIRED=true\nOPENLY_PERMISSION_MESSAGE=请手动确认 Openly 的辅助功能权限；Chrome Profile 还需确认完全磁盘访问权限。\nOPENLY_INSTALL_STATUS=ok\n'
  exit 0
fi

printf 'OPENLY_LAUNCH_ACTION=start\n'
open "$INSTALL_APP"
for attempt in 1 2 3 4 5; do
  sleep 1
  if pgrep -f "$INSTALL_APP/Contents" >/dev/null 2>&1; then break; fi
done
if pgrep -f "$INSTALL_APP/Contents" >/dev/null 2>&1; then
  refresh_openly_icon
  printf 'OPENLY_PROCESS_STATUS=running\nOPENLY_MANUAL_PERMISSION_CHECK_REQUIRED=true\nOPENLY_PERMISSION_MESSAGE=请手动确认 Openly 的辅助功能权限；Chrome Profile 还需确认完全磁盘访问权限。\nOPENLY_INSTALL_STATUS=ok\n'
else
  printf 'OPENLY_PROCESS_STATUS=missing\nOPENLY_INSTALL_STATUS=failed\nOPENLY_ERROR=launch_process_not_found\n'
  exit 7
fi
