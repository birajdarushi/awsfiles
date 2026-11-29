#!/usr/bin/env bash
# check_iphone.sh - read identity, activation and battery data from a USB-connected iPhone.
# Needs: macOS or Linux, libimobiledevice (brew install libimobiledevice).
# Usage: ./check_iphone.sh [--claim 100] [--imei 35XXXXXXXXXXXXX] [--serial XXXXXXXXXXX] [--out report.txt]
#   --claim   battery health % the seller states (default 100)
#   --imei / --serial   values printed on the box or SIM tray; compared with what the phone reports
set -u

CLAIM=100; BOX_IMEI=""; BOX_SERIAL=""; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --claim)  CLAIM="${2:-100}"; shift 2;;
    --imei)   BOX_IMEI="${2:-}"; shift 2;;
    --serial) BOX_SERIAL="${2:-}"; shift 2;;
    --out)    OUT="${2:-}"; shift 2;;
    -h|--help) sed -n '2,7p' "$0"; exit 0;;
    *) echo "Unknown option: $1"; exit 2;;
  esac
done

if [ -t 1 ]; then R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; B=$'\033[1m'; Z=$'\033[0m'; else R=; G=; Y=; B=; Z=; fi
PASS=0; WARN=0; FAIL=0; LOG=""
say()  { printf '%s\n' "$1"; LOG="$LOG$(printf '%s' "$1" | sed $'s/\033\\[[0-9;]*m//g')"$'\n'; }
ok()   { PASS=$((PASS+1)); say "  ${G}PASS${Z}  $1"; }
warn() { WARN=$((WARN+1)); say "  ${Y}WARN${Z}  $1"; }
bad()  { FAIL=$((FAIL+1)); say "  ${R}FAIL${Z}  $1"; }
info() { say "        $1"; }
head1(){ say ""; say "${B}$1${Z}"; }

for c in idevice_id ideviceinfo idevicepair idevicediagnostics; do
  command -v "$c" >/dev/null 2>&1 || { echo "Missing $c. Install with: brew install libimobiledevice"; exit 1; }
done

# value of a "Key: value" line from ideviceinfo output
iv() { printf '%s\n' "$INFO" | awk -v k="$1" -F': ' '$1==k{sub(/^[^:]*: /,""); print; exit}'; }
# first numeric/string value after <key>NAME</key> in a plist XML dump
pk() { printf '%s\n' "$BATT" | awk -v k="$1" '
  $0 ~ "<key>"k"</key>" { getline; gsub(/<[^>]*>/,""); gsub(/[ \t\r]/,""); print; exit }'; }

luhn_ok() { # 15-digit IMEI check digit
  local s="$1" sum=0 i d n=${#1}
  [ "$n" -eq 15 ] || return 1
  case "$s" in *[!0-9]*) return 1;; esac
  for ((i=0;i<n;i++)); do
    d=${s:$((n-1-i)):1}
    if [ $((i%2)) -eq 1 ]; then d=$((d*2)); [ $d -gt 9 ] && d=$((d-9)); fi
    sum=$((sum+d))
  done
  [ $((sum%10)) -eq 0 ]
}

head1 "1. Connection"
UDID="$(idevice_id -l 2>/dev/null | head -n1)"
if [ -z "$UDID" ]; then
  bad "No iPhone found. Use the original cable, unlock the phone and tap Trust, then run again."
  exit 1
fi
ok "iPhone detected"
if ! idevicepair validate >/dev/null 2>&1; then
  idevicepair pair >/dev/null 2>&1
  if ! idevicepair validate >/dev/null 2>&1; then
    bad "Not paired. Unlock the phone, tap Trust, enter the passcode, then run again."
    exit 1
  fi
fi
ok "Paired with this computer"

INFO="$(ideviceinfo 2>/dev/null)"
[ -n "$INFO" ] || { bad "Could not read device info."; exit 1; }

head1 "2. Identity"
PT="$(iv ProductType)"; PV="$(iv ProductVersion)"; MN="$(iv ModelNumber)"; RG="$(iv RegionInfo)"
SN="$(iv SerialNumber)"; IMEI="$(iv InternationalMobileEquipmentIdentity)"; ACT="$(iv ActivationState)"
info "Model id:   ${PT:-?}   iOS ${PV:-?}"
info "Model no.:  ${MN:-?}${RG:+ $RG}"
info "Serial:     ${SN:-?}"
info "IMEI:       ${IMEI:-?}"

if [ -n "$MN" ]; then
  case "${MN:0:1}" in
    M) ok "Model number starts with M: sold new through retail";;
    F) warn "Model number starts with F: refurbished unit. Price it accordingly.";;
    N) warn "Model number starts with N: Apple replacement unit (swapped under warranty).";;
    P) warn "Model number starts with P: personalised/engraved unit.";;
    *) warn "Unrecognised model number prefix '${MN:0:1}'.";;
  esac
fi
if [ -n "$IMEI" ]; then
  if luhn_ok "$IMEI"; then ok "IMEI passes its check-digit test"; else bad "IMEI fails its check-digit test: possible fake or tampered device"; fi
fi
if [ -n "$BOX_IMEI" ]; then
  if [ "$BOX_IMEI" = "$IMEI" ]; then ok "IMEI matches the one you supplied"; else bad "IMEI differs from the one you supplied ($BOX_IMEI vs ${IMEI:-none})"; fi
else info "(Pass --imei with the box/SIM-tray number to compare.)"; fi
if [ -n "$BOX_SERIAL" ]; then
  if [ "$BOX_SERIAL" = "$SN" ]; then ok "Serial matches the one you supplied"; else bad "Serial differs from the one you supplied ($BOX_SERIAL vs ${SN:-none})"; fi
else info "(Pass --serial with the box number to compare.)"; fi

head1 "3. Activation"
info "ActivationState: ${ACT:-?}"
case "$ACT" in
  Activated) ok "Phone reports Activated. Erase it in front of the seller and check it does not ask for their Apple ID.";;
  Unactivated) warn "Not activated (freshly erased). Set it up and confirm no Apple ID prompt appears.";;
  "") warn "Activation state not readable.";;
  *) warn "Unusual activation state: $ACT";;
esac
PP="$(iv PasswordProtected)"; [ -n "$PP" ] && info "Passcode set: $PP"
CAP="$(iv TelephonyCapability)"; SIM="$(iv SIMStatus)"
[ -n "$SIM" ] && info "SIM status: $SIM"

head1 "4. Battery"
BATT="$(idevicediagnostics ioregentry AppleSmartBattery 2>/dev/null)"
CYC="$(pk CycleCount)"; DES="$(pk DesignCapacity)"
FULL="$(pk NominalChargeCapacity)"; [ -z "$FULL" ] && FULL="$(pk AppleRawMaxCapacity)"
BSN="$(pk Serial)"
if [ -z "$CYC" ] && [ -z "$DES" ]; then
  warn "Could not read battery data (needs iOS 'Trust' and an unlocked phone). Read Settings > Battery manually."
else
  info "Cycle count:          ${CYC:-?}"
  info "Design capacity:      ${DES:-?} mAh"
  info "Full charge capacity: ${FULL:-?} mAh"
  [ -n "$BSN" ] && info "Battery serial:       $BSN"

  # generation: iPhone15,4 and later are the 1000-cycle batteries (iPhone 15 and newer)
  MAJ="${PT#iPhone}"; MAJ="${MAJ%%,*}"; MIN="${PT#*,}"
  LIM=500
  case "$MAJ" in ''|*[!0-9]*) :;; *) if [ "$MAJ" -ge 16 ] || { [ "$MAJ" -eq 15 ] && [ "${MIN:-0}" -ge 4 ]; }; then LIM=1000; fi;; esac

  REAL=""
  if [ -n "$DES" ] && [ -n "$FULL" ] && [ "$DES" -gt 0 ] 2>/dev/null; then
    REAL="$(awk -v f="$FULL" -v d="$DES" 'BEGIN{printf "%.1f", f/d*100}')"
    info "Measured health:      ${REAL}%  (seller claims ${CLAIM}%)"
    if awk -v r="$REAL" -v c="$CLAIM" 'BEGIN{d=r-c; if(d<0)d=-d; exit !(d>3)}'; then
      bad "Measured health ${REAL}% does not match the claimed ${CLAIM}%"
    else ok "Measured health matches the claim (${REAL}% vs ${CLAIM}%)"; fi
  else
    warn "Capacity figures unavailable, so health could not be measured"
  fi

  if [ -n "$CYC" ]; then
    H="${REAL:-$CLAIM}"
    EXP="$(awk -v c="$CYC" -v l="$LIM" 'BEGIN{e=100-20*c/l; if(e<0)e=0; printf "%d", e+0.5}')"
    if awk -v c="$CYC" -v l="$LIM" -v h="$H" 'BEGIN{exit !(c>l*0.1 && h>=98)}'; then
      bad "$CYC cycles but ${H}% health. A genuine battery at that count reads about ${EXP}%. Counter not reset (non-genuine battery) or figures unreliable."
    elif awk -v c="$CYC" -v h="$H" 'BEGIN{exit !(c<=30 && h>=95)}'; then
      ok "$CYC cycles with ${H}% health looks like a genuinely fresh battery"
    elif awk -v h="$H" -v e="$EXP" 'BEGIN{exit !(h<e-8)}'; then
      warn "Health ${H}% is lower than the ~${EXP}% expected for $CYC cycles: wearing faster than normal"
    else
      ok "$CYC cycles with ${H}% health is in the expected range (~${EXP}%)"
    fi
  fi
fi

head1 "Summary"
say "  ${G}${PASS} pass${Z}   ${Y}${WARN} warn${Z}   ${R}${FAIL} fail${Z}"
say ""
say "${B}Still to check by hand (a cable cannot see these):${Z}"
say "  - Settings > General > About > Parts and Service History: battery, display, cameras say Genuine"
say "  - Find My / Activation Lock: erase the phone in front of the seller, no Apple ID prompt on setup"
say "  - Settings > General > VPN & Device Management: no Remote Management"
say "  - IMEI blocklist or finance status (carrier or an IMEI checker)"
say "  - Screen colors and touch, speaker, mics, every camera lens, Face ID, buttons, SIM and signal, liquid indicator, frame"
say "  Use the inspection sheet for these and enter the numbers above in its battery section."

if [ -n "$OUT" ]; then printf '%s' "$LOG" > "$OUT" && echo "Report saved to $OUT"; fi
[ "$FAIL" -eq 0 ]
