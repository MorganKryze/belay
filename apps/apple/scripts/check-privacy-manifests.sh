#!/bin/sh
# Each Apple target carries a privacy manifest that tracks nothing and collects nothing: data goes
# only to the instance the person picks, run by its operator. Each manifest also gives a reason for
# every required-reason API its target's sources use, found here by a search of those sources and
# of the local package they link. External packages (GRDB) ship their own manifest.
#
# Usage: check-privacy-manifests.sh <apps/apple>
set -eu

root="$1"
failed=0

refuse() {
  echo "privacy manifests: $1" >&2
  failed=1
}

# category|reason codes allowed|pattern of the API in Swift sources
apis='NSPrivacyAccessedAPICategoryUserDefaults|CA92.1|UserDefaults|@AppStorage
NSPrivacyAccessedAPICategoryFileTimestamp|C617.1|creationDate|[mM]odificationDate|attributesOfItem|getattrlist|(^|[^a-zA-Z_])(f|l)?stat(at)?\(
NSPrivacyAccessedAPICategoryDiskSpace|E174.1 85F4.1|volumeAvailableCapacity|volumeTotalCapacity|systemFreeSize|systemSize|statv?fs|fstatv?fs
NSPrivacyAccessedAPICategorySystemBootTime|35F9.1|systemUptime|mach_absolute_time
NSPrivacyAccessedAPICategoryActiveKeyboards|3EC4.1 54BD.1|activeInputModes'

check() {
  manifest="$root/$1/PrivacyInfo.xcprivacy"
  shift
  if [ ! -f "$manifest" ]; then
    refuse "no manifest at $manifest"
    return
  fi
  plutil -lint -s "$manifest" || { refuse "$manifest does not parse"; return; }
  [ "$(plutil -extract NSPrivacyTracking raw -o - "$manifest" 2>/dev/null)" = "false" ] ||
    refuse "$manifest does not say NSPrivacyTracking false"
  [ "$(plutil -extract NSPrivacyTrackingDomains raw -o - "$manifest" 2>/dev/null)" = "0" ] ||
    refuse "$manifest must list no tracking domain"
  [ "$(plutil -extract NSPrivacyCollectedDataTypes raw -o - "$manifest" 2>/dev/null)" = "0" ] ||
    refuse "$manifest must list no collected data type"
  declared=$(plutil -extract NSPrivacyAccessedAPITypes raw -o - "$manifest" 2>/dev/null || echo 0)
  echo "$apis" | while IFS='|' read -r category allowed patterns; do
    pattern=$(echo "$patterns" | tr -d '\n')
    used=no
    for dir in "$@"; do
      [ -d "$root/$dir" ] || continue
      if grep -rqE "$pattern" --include='*.swift' "$root/$dir"; then used=yes; fi
    done
    [ "$used" = yes ] || continue
    i=0
    found=no
    while [ "$i" -lt "$declared" ]; do
      if [ "$(plutil -extract "NSPrivacyAccessedAPITypes.$i.NSPrivacyAccessedAPIType" raw -o - "$manifest")" = "$category" ]; then
        reasons=$(plutil -extract "NSPrivacyAccessedAPITypes.$i.NSPrivacyAccessedAPITypeReasons" raw -o - "$manifest" 2>/dev/null || echo 0)
        j=0
        while [ "$j" -lt "$reasons" ]; do
          code=$(plutil -extract "NSPrivacyAccessedAPITypes.$i.NSPrivacyAccessedAPITypeReasons.$j" raw -o - "$manifest")
          case " $allowed " in
            *" $code "*) found=yes ;;
            *) echo "privacy manifests: $manifest gives $code for $category, allowed: $allowed" >&2; exit 1 ;;
          esac
          j=$((j + 1))
        done
      fi
      i=$((i + 1))
    done
    [ "$found" = yes ] || { echo "privacy manifests: $manifest gives no reason for $category" >&2; exit 1; }
  done || failed=1
}

check Belay Belay Shared BelayCore/Sources
check BelayWatch BelayWatch Shared BelayCore/Sources
check BelayActivity BelayActivity Shared BelayCore/Sources/BelayActivity

[ "$failed" -eq 0 ] || exit 1
echo "privacy manifests: ok"
