#!/usr/bin/env bash
# Runs run-command/apply.sh against a fake Azure CLI. Needs jq.
#
#   tests/run-command.sh
set -euo pipefail
cd "$(dirname "$0")/.."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/az" <<'AZ'
#!/usr/bin/env bash
case "$3" in
  invoke)
    cp manifest.yaml "$FAKE/applied.yaml"
    [ -n "${NO_ID:-}" ] || echo "command id: abc123, started at: None, status: Running"
    ;;
  result)
    [[ "$*" == *"-i abc123"* ]] || { echo "wrong command id: $*" >&2; exit 1; }
    # The first answer is always the CLI's sentence for a command that is still running.
    if [ -n "${NEVER:-}" ] || [ ! -e "$FAKE/polled" ]; then
      touch "$FAKE/polled"
      echo "command id: abc123, started at: None, status: Running"
    else
      echo "$RESULT"
    fi
    ;;
esac
AZ
chmod +x "$tmp/bin/az"

run() {
  rm -f "$tmp/polled" "$tmp/applied.yaml"
  code=0
  out=$(env PATH="$tmp/bin:$PATH" FAKE="$tmp" SUBSCRIPTION=sub RESOURCE_GROUP=rg CLUSTER=test \
    MANIFEST='kind: Test' POLL_SECONDS=0 "$@" bash run-command/apply.sh 2>&1) || code=$?
}
check() {
  if [ "$code" != "$2" ] || [[ "$out" != *"$3"* ]]; then
    echo "FAIL $1: exit $code, output: $out"
    exit 1
  fi
  echo "ok   $1"
}

run RESULT='{"provisioningState":"Succeeded","exitCode":0,"logs":"namespace/x created"}'
check "applies and prints the logs" 0 "namespace/x created"
[ "$(cat "$tmp/applied.yaml")" = "kind: Test" ] || { echo "FAIL the manifest wasn't sent"; exit 1; }

run RESULT='{"provisioningState":"Succeeded","exitCode":1,"logs":"error: invalid manifest"}'
check "fails when kubectl fails" 1 "error: invalid manifest"

run RESULT='{"provisioningState":"Failed","exitCode":null,"logs":null,"reason":"Unschedulable - 0/3 nodes are available: 1 Insufficient cpu"}'
check "shows why AKS couldn't run it" 1 "Insufficient cpu"

run NO_ID=1 RESULT=
check "fails without a command id" 1 "returned no command id"

run NEVER=1 TIMEOUT_SECONDS=0 RESULT=
check "stops waiting" 1 "still running"
