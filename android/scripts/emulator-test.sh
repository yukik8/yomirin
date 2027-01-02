#!/usr/bin/env bash
# エミュレータ(か開発用の端末)で、通しのテストを回す(#78)。読書アプリの代わりは Chrome。使い方: android/scripts/emulator-test.sh <serial> [テストのクラス]
# 開発版(.debug)を入れ直すので、その中の記録は消える。ふだん使う版の記録には触らない。
set -euo pipefail
serial="${1:?adb devices に出る名前を渡してください(例: emulator-5554)}"
class="${2:-}"
cd "$(dirname "$0")/.."
adb="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
id=io.github.yukik8.yomirin.debug
out=app/build/outputs/apk

./gradlew --max-workers=2 -q :app:assembleDebug :app:assembleDebugAndroidTest
"$adb" -s "$serial" uninstall "$id" >/dev/null 2>&1 || true
"$adb" -s "$serial" install -r "$out/debug/app-debug.apk" >/dev/null
"$adb" -s "$serial" install -r "$out/androidTest/debug/app-debug-androidTest.apk" >/dev/null
# 本人が設定の画面で出す許可
"$adb" -s "$serial" shell appops set "$id" GET_USAGE_STATS allow
"$adb" -s "$serial" shell appops set "$id" SYSTEM_ALERT_WINDOW allow
"$adb" -s "$serial" shell pm grant "$id" android.permission.POST_NOTIFICATIONS
# 前の回が画面を消したまま終わっていると、どの画面も前に出ない
"$adb" -s "$serial" shell input keyevent WAKEUP
"$adb" -s "$serial" shell wm dismiss-keyguard
"$adb" -s "$serial" logcat -c
"$adb" -s "$serial" shell am instrument -w ${class:+-e class "$class"} "$id.test/androidx.test.runner.AndroidJUnitRunner" | tee /tmp/yomirin-android-test.$$
"$adb" -s "$serial" logcat -d -s FLOW:I yomirin:I | sed 's/^[0-9-]* //' | grep -v beginning || true
ok=0; grep -q '^OK (' /tmp/yomirin-android-test.$$ || ok=1
rm -f /tmp/yomirin-android-test.$$
exit $ok
