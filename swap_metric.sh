#!/bin/bash
# swap_metric.sh - publish swap-in and swap-out (MB since the last run) as OCI custom metrics.
# Run from root's cron every 5 minutes:  */5 * * * * /usr/local/bin/swap_metric.sh
# Needs the OCI CLI and permission to post metrics, for example a policy like:
#   allow dynamic-group <dbhosts> to use metrics in compartment <name> where target.metrics.namespace='custom_dbhost'
# Test without posting:  sudo DRYRUN=1 ./swap_metric.sh   (run it twice: the first run only saves a baseline)

PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/root/bin
COMPARTMENT_OCID="ocid1.compartment.oc1..replace_me"
REGION="uk-london-1"
NAMESPACE="custom_dbhost"
AUTH="--auth instance_principal"      # or leave empty to use ~/.oci/config
STATE=${STATE:-/var/lib/swap_metric/state}   # a root-only folder, never /tmp or /var/tmp
OCI=${OCI:-oci}

DRYRUN=${DRYRUN:-0}
[ "$DRYRUN" = 1 ] && STATE="$STATE.dryrun"   # a test must not move the live baseline
mkdir -p -m 700 "$(dirname "$STATE")" || exit 1

read -r IN OUT < <(awk '/^pswpin /{i=$2} /^pswpout /{o=$2} END{print i, o}' /proc/vmstat)
BOOT=$(cat /proc/sys/kernel/random/boot_id)
PAGE_KB=$(( $(getconf PAGESIZE) / 1024 ))
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)

save() { echo "$BOOT $IN $OUT" > "$STATE.new" && mv -f "$STATE.new" "$STATE"; }

PBOOT=; PIN=; POUT=
[ -f "$STATE" ] && read -r PBOOT PIN POUT < "$STATE"
# No baseline, or one that is not two plain numbers: start again instead of posting a false spike.
if ! [[ "$PIN" =~ ^[0-9]+$ && "$POUT" =~ ^[0-9]+$ ]]; then save && echo "Baseline saved."; exit; fi
if [ "$PBOOT" != "$BOOT" ]; then PIN=0; POUT=0; fi   # the counters restart at 0 on a reboot

IN_MB=$(awk -v d=$((IN - PIN)) -v p="$PAGE_KB" 'BEGIN{printf "%.2f", d*p/1024}')
OUT_MB=$(awk -v d=$((OUT - POUT)) -v p="$PAGE_KB" 'BEGIN{printf "%.2f", d*p/1024}')
HOST=$(hostname -s)

point() {  # name value
  printf '{"namespace":"%s","compartmentId":"%s","name":"%s","dimensions":{"host":"%s"},"datapoints":[{"timestamp":"%s","value":%s}]}' \
    "$NAMESPACE" "$COMPARTMENT_OCID" "$1" "$HOST" "$NOW" "$2"
}
JSON="[$(point SwapInMB "$IN_MB"),$(point SwapOutMB "$OUT_MB")]"

if [ "$DRYRUN" = 1 ]; then echo "$JSON"; save; exit; fi
if ! [[ "$COMPARTMENT_OCID" =~ ^ocid1\.(compartment|tenancy)\.oc[0-9]+\.\.[a-z0-9]{20,}$ ]]; then echo "Set COMPARTMENT_OCID first." >&2; exit 1; fi

F=$(mktemp) || exit 1
trap 'rm -f "$F"' EXIT
echo "$JSON" > "$F"
# shellcheck disable=SC2086
REPLY_JSON=$(timeout 60 "$OCI" monitoring metric-data post --metric-data "file://$F" \
    --endpoint "https://telemetry-ingestion.$REGION.oraclecloud.com" $AUTH) || { echo "Post failed; the next run will include this interval." >&2; exit 1; }
# The call can succeed while individual metrics are rejected, so check the count too.
if ! grep -Eq '"failed-metrics-count": *0([^0-9]|$)' <<< "$REPLY_JSON"; then
  echo "OCI did not accept every metric: $REPLY_JSON" >&2; exit 1
fi
save   # only now, so a failed post loses nothing
