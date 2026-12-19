#!/usr/bin/env bash
# Inspect the packaged manifest and every DEX, including transitive dependencies.
set -euo pipefail

app_id=io.github.slawa19.audiobook_reader

read_version() {
  local version
  version="$(sed -n 's/^version:[[:space:]]*//p' "$PROJECT_ROOT/pubspec.yaml")"
  [[ $version =~ ^([0-9]+\.[0-9]+\.[0-9]+)\+([1-9][0-9]*)[[:space:]]*$ ]] || {
    echo "Invalid version in pubspec.yaml" >&2
    exit 2
  }
  expected_version_name=${EXPECTED_VERSION_NAME:-${BASH_REMATCH[1]}}
  expected_version_code=${EXPECTED_VERSION_CODE:-${BASH_REMATCH[2]}}
}

check_badging() {
  awk -v package="name='$app_id'" -v code="versionCode='$expected_version_code'" \
      -v version="versionName='$expected_version_name'" '
    { sub(/\r$/, "") }
    /^package:/ {
      packages++
      if ($2 == package && $3 == code && $4 == version) found = 1
    }
    /^uses-permission(-sdk-[0-9]+)?:/ { permissions++ }
    /com\.android\.vending\.BILLING|com\.google\.android\.gms\.permission\.AD_ID|ACCESS_ADSERVICES_/ {
      print "Forbidden permission: " $0
      forbidden = 1
    }
    END {
      if (packages != 1 || !found || !permissions) {
        print "Unexpected package, version or missing permissions. Expected " package, code, version
        exit 2
      }
      if (forbidden) exit 1
    }
  '
}

check_manifest() {
  # aapt2 lists each element followed by its attributes, then its child elements.
  # Finish the component before a nested intent-filter or meta-data can replace its name.
  awk -v app="$app_id" '
    function reject(message) { print message; invalid = 1 }
    function allowed(kind, name, permission) {
      if (kind == "activity")
        return name == ".MainActivity" || name == app ".MainActivity" ||
               name == "io.github.slawa19.audiobook_reader.MainActivity"
      if (kind == "service") return name == "com.ryanheise.audioservice.AudioService"
      if (kind == "receiver")
        return name == "com.ryanheise.audioservice.MediaButtonReceiver" ||
               (name == "androidx.profileinstaller.ProfileInstallReceiver" && permission == "android.permission.DUMP")
      return 0
    }
    function finish(    name, exported) {
      if (element == "application") {
        applications++
        if (attr["allowBackup"] != "false") reject("Expected allowBackup=false")
        if (attr["usesCleartextTraffic"] != "false") reject("Expected usesCleartextTraffic=false")
      }
      if (element !~ /^(activity|activity-alias|service|receiver|provider)$/) return
      name = attr["name"]
      exported = attr["exported"]
      if (element == "provider" && name == "androidx.core.content.FileProvider") {
        providers++
        if (attr["authorities"] != app ".fileprovider" || exported != "false")
          reject("Invalid FileProvider authority or export policy")
      }
      if (exported != "" && exported != "false" &&
          (exported != "true" || !allowed(element, name, attr["permission"])))
        reject("Unexpected exported " element ": " name)
    }
    { sub(/\r$/, "") }
    $1 == "E:" {
      finish()
      delete attr
      element = $2
      next
    }
    $1 == "A:" {
      line = $0
      if (!sub(/^[[:space:]]*A:[[:space:]]*(http:\/\/schemas.android.com\/apk\/res\/)?android:/, "", line)) next
      key = line
      sub(/[(=].*$/, "", key)
      sub(/^[^=]*=[[:space:]]*/, "", line)
      sub(/[[:space:]]+\(Raw: .*$/, "", line)
      sub(/^\(type 0x12\)[[:space:]]*/, "", line)
      gsub(/^"|"$/, "", line)
      if (line == "0x0") line = "false"
      if (line == "0xffffffff") line = "true"
      attr[key] = line
    }
    END {
      finish()
      if (applications != 1) reject("Expected one application")
      if (providers != 1) reject("Expected one FileProvider")
      if (invalid) exit 1
    }
  '
}

check_dex() {
  awk '
    /Class descriptor[[:space:]]*:/ { classes++ }
    /Lcom\/(google\/firebase|revenuecat|android\/billingclient|google\/android\/play\/core\/integrity|google\/android\/gms\/(analytics|measurement|ads))\// {
      if (!forbidden) print "Forbidden SDK descriptor: " $0
      forbidden = 1
    }
    END {
      if (!classes) { print "No DEX class descriptors found"; exit 2 }
      if (forbidden) exit 1
    }
  '
}

expect_status() {
  local expected=$1 check=$2 input=$3 status=0
  "$check" <<< "$input" >/dev/null || status=$?
  if [[ $status != "$expected" ]]; then
    echo "$check returned $status, expected $expected for: $input" >&2
    exit 1
  fi
}

self_test() {
  local expected_version_name=1.2.3 expected_version_code=42
  local internet="uses-permission: name='android.permission.INTERNET'"
  local package="package: name='$app_id' versionCode='42' versionName='1.2.3'"
  local clean="$package"$'\n'"$internet"
  local permission sdk kind
  check_badging <<< "$clean"
  check_dex <<< "  Class descriptor  : 'Lorg/example/App;'"
  expect_status 2 check_badging "${clean/$app_id/com.example.other}"
  expect_status 2 check_badging "${clean/$app_id/$app_id.fake}"
  expect_status 2 check_badging "${clean/42/420}"
  expect_status 2 check_badging "${clean/1.2.3/1.2.30}"
  expect_status 2 check_badging "$package"
  expect_status 2 check_dex ""

  local app='E: application (line=10)
    A: android:allowBackup(0x01010280)=(type 0x12)0x0
    A: http://schemas.android.com/apk/res/android:usesCleartextTraffic(0x010104ec)=false'
  local provider="E: provider
    A: android:name(0x01010003)=\"androidx.core.content.FileProvider\"
    A: android:exported(0x01010010)=false
    A: android:authorities(0x01010018)=\"$app_id.fileprovider\""
  local manifest="$app"$'\n'"$provider"
  local allowed='E: activity
    A: android:name(0x01010003)=".MainActivity" (Raw: ".MainActivity")
    A: android:exported(0x01010010)=(type 0x12)0xffffffff
    E: intent-filter
      E: action
        A: android:name="android.intent.action.MAIN"
  E: service
    A: android:name="com.ryanheise.audioservice.AudioService"
    A: android:exported=true
  E: receiver
    A: android:exported=true
    A: android:name="com.ryanheise.audioservice.MediaButtonReceiver"
  E: receiver
    A: android:name="androidx.profileinstaller.ProfileInstallReceiver"
    A: android:permission="android.permission.DUMP"
    A: android:exported=true'
  local good="$manifest"$'\n'"$allowed"
  check_manifest <<< "$good"
  check_manifest <<< "${good//$'\n'/$'\r\n'}"
  check_manifest <<< "${good/.MainActivity/$app_id.MainActivity}"
  expect_status 1 check_manifest "${manifest/allowBackup/ignored}"
  expect_status 1 check_manifest "${manifest/0x0$'\n'/0xffffffff$'\n'}"
  expect_status 1 check_manifest "${manifest/usesCleartextTraffic/ignored}"
  expect_status 1 check_manifest "${manifest/false/true}"
  expect_status 1 check_manifest "$app"
  expect_status 1 check_manifest "${manifest/.fileprovider/.other}"
  expect_status 1 check_manifest "${manifest/exported/ignored}"
  expect_status 1 check_manifest "${manifest/exported(0x01010010)=false/exported=true}"
  expect_status 1 check_manifest "${good/permission=/ignored=}"
  expect_status 1 check_manifest "${good/android.permission.DUMP/android.permission.INTERNET}"
  for kind in activity activity-alias service receiver provider; do
    expect_status 1 check_manifest "$good"$'\n'"E: $kind
      A: android:exported=true
      A: android:name=\"example.Unexpected\"
      E: meta-data
        A: android:name=\".MainActivity\""
  done

  for permission in com.android.vending.BILLING com.google.android.gms.permission.AD_ID \
      android.permission.ACCESS_ADSERVICES_TOPICS; do
    expect_status 1 check_badging "$clean"$'\n'"uses-permission: name='$permission'"
  done
  for sdk in google/firebase revenuecat android/billingclient google/android/play/core/integrity \
      google/android/gms/ads google/android/gms/analytics google/android/gms/measurement; do
    expect_status 1 check_dex "  Class descriptor  : 'Lcom/$sdk/Example;'"
  done
  echo "APK scanner self-test passed."
}

if [[ $# == 1 && $1 == --self-test ]]; then
  self_test
  exit 0
fi
if [[ $# == 2 && $2 == --allow-fake ]]; then
  app_id+=.fake
elif [[ $# != 1 ]]; then
  echo "Usage: bash scripts/verify-foss-apk.sh <apk> [--allow-fake] | --self-test" >&2
  exit 2
fi
apk=$1
[[ -s "$apk" && -f "$apk" ]] || { echo "Missing or empty APK: $apk" >&2; exit 2; }

source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_android
read_version
tools="$ANDROID_HOME/build-tools/$ANDROID_BUILD_TOOLS"
for tool in aapt2 dexdump; do
  [[ -x "$tools/$tool" ]] || { echo "Missing executable: $tools/$tool" >&2; exit 2; }
done

"$tools/aapt2" dump badging "$apk" | check_badging
"$tools/aapt2" dump xmltree "$apk" --file AndroidManifest.xml | check_manifest
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
unzip -Z1 "$apk" 'classes*.dex' > "$temp/entries"
grep -Fxq 'classes.dex' "$temp/entries" || { echo "Missing classes.dex" >&2; exit 1; }
while IFS= read -r entry; do
  [[ $entry =~ ^classes[0-9]*\.dex$ ]] || { echo "Unexpected DEX entry: $entry" >&2; exit 1; }
  echo "Checking $entry"
  unzip -p "$apk" "$entry" > "$temp/classes.dex"
  "$tools/dexdump" -f "$temp/classes.dex" | check_dex
done < "$temp/entries"
echo "Verified FOSS APK: $apk"
