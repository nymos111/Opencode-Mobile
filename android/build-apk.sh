#!/usr/bin/env bash
# Сборка APK без Gradle: aapt (v1) + javac + d8 + apksigner.
# Подходит для машин, где нет официального Android SDK или Gradle.
#
#   ./build-apk.sh
#   ANDROID_JAR=/path/android.jar D8_JAR=/path/d8.jar ./build-apk.sh
#
# Скрипт сам ищет android.jar и d8.jar в sdk/, ANDROID_HOME/ANDROID_SDK_ROOT,
# ~/Android/Sdk и /usr/lib/android-sdk. Нужны: JDK 17, aapt, apksigner,
# zipalign (пакеты Debian/Ubuntu), zip.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="$HERE/app/src/main"
OUT="$HERE/build"
VERSION="${VERSION:-1.4}"
VERSION_CODE="${VERSION_CODE:-5}"

AAPT="${AAPT:-aapt}"
APKSIGNER="${APKSIGNER:-apksigner}"
ZIPALIGN="${ZIPALIGN:-zipalign}"
JAVAC="${JAVAC:-javac}"
JAVA="${JAVA:-java}"
KEYTOOL="${KEYTOOL:-keytool}"

max_line() {
  # Последняя строка stdin (без tail: в некоторых Android-окружениях tail на пайпе подвисает).
  awk 'NF { last = $0 } END { print last }'
}

find_android_jar() {
  if [ -n "${ANDROID_JAR:-}" ]; then printf '%s\n' "$ANDROID_JAR"; return; fi
  local cand root f
  local files
  for root in "$HERE/sdk" "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "${HOME:-}/Android/Sdk" "/usr/lib/android-sdk"; do
    [ -n "$root" ] || continue
    if [ -f "$root/android.jar" ]; then printf '%s\n' "$root/android.jar"; return; fi
    for cand in "$root/platforms/android-34/android.jar" "$root/platforms/android-35/android.jar" "$root/platforms/android-33/android.jar"; do
      [ -f "$cand" ] && { printf '%s\n' "$cand"; return; }
    done
    files="$(printf '%s\n' "$root"/platforms/android-*/android.jar 2>/dev/null || true)"
    cand="$(printf '%s\n' "$files" | while IFS= read -r f; do [ -f "$f" ] && printf '%s\n' "$f"; done | max_line)"
    [ -n "$cand" ] && { printf '%s\n' "$cand"; return; }
  done
}

find_d8_jar() {
  if [ -n "${D8_JAR:-}" ]; then printf '%s\n' "$D8_JAR"; return; fi
  local cand root f
  local files
  for root in "$HERE/sdk" "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "${HOME:-}/Android/Sdk" "/usr/lib/android-sdk"; do
    [ -n "$root" ] || continue
    if [ -f "$root/d8.jar" ]; then printf '%s\n' "$root/d8.jar"; return; fi
    files="$(printf '%s\n' "$root"/build-tools/*/lib/d8.jar 2>/dev/null || true)"
    cand="$(printf '%s\n' "$files" | while IFS= read -r f; do [ -f "$f" ] && printf '%s\n' "$f"; done | sort -V | max_line)"
    [ -n "$cand" ] && { printf '%s\n' "$cand"; return; }
  done
}

ANDROID_JAR="${ANDROID_JAR:-$(find_android_jar || true)}"
D8_JAR="${D8_JAR:-$(find_d8_jar || true)}"
KEYSTORE="${KEYSTORE:-$HERE/debug.keystore}"

for pair in "ANDROID_JAR:$ANDROID_JAR" "D8_JAR:$D8_JAR"; do
  name="${pair%%:*}"; val="${pair#*:}"
  [ -n "$val" ] && [ -f "$val" ] || {
    echo "Не найден $name. Установи Android SDK или задай $name=/path/to/file" >&2
    exit 1
  }
done

rm -rf "$OUT"
mkdir -p "$OUT/gen" "$OUT/classes" "$OUT/dex"

# aapt v1 требует package в манифесте, а Gradle — namespace. Держим исходник
# без package и подставляем его только для ручной сборки.
sed 's|<manifest |<manifest package="ai.opencode.pad" |' \
  "$APP/AndroidManifest.xml" > "$OUT/AndroidManifest.xml"

echo "== ресурсы и R.java =="
"$AAPT" package -f -m \
  -J "$OUT/gen" \
  -M "$OUT/AndroidManifest.xml" \
  -S "$APP/res" \
  -I "$ANDROID_JAR" \
  --version-code "$VERSION_CODE" --version-name "$VERSION" \
  --min-sdk-version 24 --target-sdk-version 34

echo "== javac =="
# Пути без пробелов, поэтому обычное разбиение по словам безопасно.
SRC="$(find "$OUT/gen" "$APP/java" -name '*.java')"
"$JAVAC" -encoding UTF-8 -source 11 -target 11 -Xlint:-options \
  -classpath "$ANDROID_JAR" -d "$OUT/classes" $SRC

echo "== d8 =="
"$JAVA" -cp "$D8_JAR" com.android.tools.r8.D8 \
  --lib "$ANDROID_JAR" --min-api 24 --release \
  --output "$OUT/dex" $(find "$OUT/classes" -name '*.class')

echo "== package =="
"$AAPT" package -f \
  -M "$OUT/AndroidManifest.xml" \
  -S "$APP/res" \
  -I "$ANDROID_JAR" \
  --version-code "$VERSION_CODE" --version-name "$VERSION" \
  --min-sdk-version 24 --target-sdk-version 34 \
  -F "$OUT/base.apk"
(cd "$OUT/dex" && zip -q -u "$OUT/base.apk" classes.dex)

echo "== align + sign =="
"$ZIPALIGN" -f 4 "$OUT/base.apk" "$OUT/aligned.apk"

if [ ! -f "$KEYSTORE" ]; then
  "$KEYTOOL" -genkeypair -keystore "$KEYSTORE" -alias androiddebugkey \
    -storepass android -keypass android -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=OpenCode Mobile Debug, O=Android, C=US" >/dev/null 2>&1
fi

"$APKSIGNER" sign \
  --ks "$KEYSTORE" --ks-key-alias androiddebugkey \
  --ks-pass pass:android --key-pass pass:android \
  --out "$HERE/OpenCodeMobile-$VERSION.apk" "$OUT/aligned.apk"

"$APKSIGNER" verify "$HERE/OpenCodeMobile-$VERSION.apk"
echo
echo "Готово: $HERE/OpenCodeMobile-$VERSION.apk"
