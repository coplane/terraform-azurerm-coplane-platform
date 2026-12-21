#!/usr/bin/env bash
# Runs sync/sync.sh against two local registries, in the image the CronJobs use. Needs Docker.
#
#   tests/sync.sh
set -euo pipefail
cd "$(dirname "$0")/.."

registry=registry:2@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373
image=$(sed -n 's/^ *sync_image *= *"\(.*\)"$/\1/p' sync.tf)
# Names unique to this run, so cleanup only touches what the run started. The registries are
# reached by their network aliases, source and target.
run=sync-test-$$
net=$run
trap 'docker rm -f "$run-source" "$run-target" >/dev/null 2>&1; docker network rm "$net" >/dev/null 2>&1' EXIT
docker network create "$net" >/dev/null
start() {
  docker run -d --rm --name "$run-$1" --network "$net" --network-alias "$1" \
    -e REGISTRY_STORAGE_DELETE_ENABLED=true "$registry" >/dev/null
}
start source
start target

# regctl in the sync image, configured for plain-HTTP registries, with sync.sh at /sync.
regctl() {
  docker run --rm -i --network "$net" -v "$PWD/sync:/sync:ro" -e REGCTL_CONFIG=/tmp/regctl.json \
    -e SOURCE=source:5000 -e TARGET=target:5000 -e MODE="${MODE:-apps}" -e PREFIX="${PREFIX:-apps/}" -e CONFIG="${CONFIG:-}" \
    --entrypoint sh "$image" -c 'regctl registry set source:5000 --tls disabled >/dev/null &&
      regctl registry set target:5000 --tls disabled >/dev/null && "$@"' sh "$@"
}
sync() { regctl sh /sync/sync.sh; }
put() { echo "$2" | regctl regctl artifact put --artifact-type application/vnd.coplane.test "$1" >/dev/null; }
digest() { regctl regctl image digest "$1" 2>/dev/null || echo missing; }
# A system chart: its config holds the chart's metadata, as Helm's does, with the charts it names.
system() {
  CONFIG="{\"name\":\"system\",\"version\":\"${1##*:}\"${2+,\"annotations\":{\"coplane.com/charts\":\"$2\"\}}}" \
    regctl sh -c 'printf %s "$CONFIG" > /tmp/config.json && echo "$0" | regctl artifact put --artifact-type application/vnd.coplane.test \
      --config-type application/vnd.cncf.helm.config.v1+json --config-file /tmp/config.json "$1" >/dev/null' "$1" "$1"
}
# Points tag $2 at the image $1 already names, within one registry.
tag() { regctl regctl image copy "$1" "${1%:*}:$2" >/dev/null; }
kept() { local d; d=$(digest "$1"); echo "${1%:*}:abcdef0-${d:7:12}"; }

passed=0
check() {
  if [ "$2" = "$3" ]; then passed=$((passed + 1)); else echo "FAIL: $1: got '$2', want '$3'"; exit 1; fi
}
until regctl regctl repo ls source:5000 >/dev/null 2>&1 && regctl regctl repo ls target:5000 >/dev/null 2>&1; do sleep 1; done

# Apps: a release is the kept tag plus the environment tag.
release() { put "source:5000/apps/$1:tmp" "$2"; tag "source:5000/apps/$1:tmp" "$(kept "source:5000/apps/$1:tmp" | cut -d: -f3)"; tag "source:5000/apps/$1:tmp" "$3"; }
release invoices v1 staging
release invoices v1 prod
release ledger v1 staging
sync >/dev/null
for ref in apps/invoices:staging apps/invoices:prod apps/ledger:staging; do
  check "first sync copies $ref by digest" "$(digest "target:5000/$ref")" "$(digest "source:5000/$ref")"
done
check "the kept tag comes along" "$(digest "$(kept source:5000/apps/invoices:prod | sed 's/^source/target/')")" "$(digest source:5000/apps/invoices:prod)"
check "history isn't copied" "$(regctl regctl tag ls target:5000/apps/invoices | grep -c tmp || true)" 0

check "an unchanged run copies nothing" "$(sync | grep -c 'copied' || true)" 0

release invoices v2 staging
check "a moved tag is copied" "$(sync | grep -c 'copied apps/invoices:staging')" 1
check "it now matches" "$(digest target:5000/apps/invoices:staging)" "$(digest source:5000/apps/invoices:staging)"
check "prod didn't move" "$(digest target:5000/apps/invoices:prod)" "$(digest source:5000/apps/invoices:prod)"

# A broken release in one app doesn't stop another app's.
release ledger v2 staging
release invoices v3 staging
broken=$(regctl regctl manifest get source:5000/apps/ledger:staging --format '{{range .Layers}}{{.Digest}}{{end}}')
regctl regctl blob delete "source:5000/apps/ledger" "$broken"
set +e; out=$(sync 2>&1); status=$?; set -e
check "a failed copy fails the run" "$status" 1
check "other apps still sync" "$(digest target:5000/apps/invoices:staging)" "$(digest source:5000/apps/invoices:staging)"
check "the failure names the app" "$(grep -c 'error: copying apps/ledger' <<<"$out")" 1
release ledger v3 staging

# An unreachable target fails the run instead of looking up to date.
docker stop "$run-target" >/dev/null
set +e; sync >/dev/null 2>&1; status=$?; set -e
check "an unreachable target fails the run" "$status" 1
start target
until regctl regctl repo ls target:5000 >/dev/null 2>&1; do sleep 1; done
sync >/dev/null
check "an empty target recovers in one run" "$(digest target:5000/apps/ledger:staging)" "$(digest source:5000/apps/ledger:staging)"

# Platform: the newest system version is the release, and names each chart's version.
export MODE=platform PREFIX=lz/
check "nothing published yet is fine" "$(sync)" "sync: nothing published yet
sync: up to date with source:5000"
put source:5000/lz/app:0.1.0 a1
put source:5000/lz/certs:0.1.0 c1
system source:5000/lz/system:0.1.0 "app=0.1.0,certs=0.1.0"
put source:5000/apps/other:0.9.0 x
sync >/dev/null
check "a chart reaches the target" "$(digest target:5000/lz/app:0.1.0)" "$(digest source:5000/lz/app:0.1.0)"
check "system reaches the target" "$(digest target:5000/lz/system:0.1.0)" "$(digest source:5000/lz/system:0.1.0)"
check "repositories outside the prefix are left alone" "$(digest target:5000/apps/other:0.9.0)" missing

put source:5000/lz/app:0.10.0 a2
system source:5000/lz/system:0.10.0 "app=0.10.0,certs=0.1.0"
put source:5000/lz/app:0.11.0 a3
sync >/dev/null
check "the version system names is copied" "$(digest target:5000/lz/app:0.10.0)" "$(digest source:5000/lz/app:0.10.0)"
check "a version no system names yet waits" "$(digest target:5000/lz/app:0.11.0)" missing
check "system follows" "$(digest target:5000/lz/system:0.10.0)" "$(digest source:5000/lz/system:0.10.0)"

put source:5000/lz/certs:0.12.0 c2
broken=$(regctl regctl manifest get source:5000/lz/certs:0.12.0 --format '{{range .Layers}}{{.Digest}}{{end}}')
regctl regctl blob delete source:5000/lz/certs "$broken"
system source:5000/lz/system:0.12.0 "app=0.11.0,certs=0.12.0"
set +e; out=$(sync 2>&1); status=$?; set -e
check "a failed chart fails the run" "$status" 1
check "system waits for a chart that failed" "$(digest target:5000/lz/system:0.12.0)" missing
check "the other charts still copy" "$(digest target:5000/lz/app:0.11.0)" "$(digest source:5000/lz/app:0.11.0)"

system source:5000/lz/system:0.13.0
set +e; out=$(sync 2>&1); status=$?; set -e
check "a system without its chart list fails the run" "$status:$(grep -c "doesn't name its charts" <<<"$out")" "1:1"

system source:5000/lz/system:0.14.0 "app=0.11.0,../certs=0.1.0"
set +e; out=$(sync 2>&1); status=$?; set -e
check "an invalid chart name fails the run" "$status:$(grep -c 'invalid chart' <<<"$out")" "1:1"
check "and holds system" "$(digest target:5000/lz/system:0.14.0)" missing

echo "tests/sync.sh: $passed passed"
