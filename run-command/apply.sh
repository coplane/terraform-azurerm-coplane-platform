#!/usr/bin/env bash
# Applies $MANIFEST with kubectl through AKS run command. Needs the Azure CLI and jq.
set -euo pipefail

# CI signs the CLI in here, just before it's needed: its sign-in from GitHub's token
# can't be refreshed, and this runs late in a cluster's first apply. An engineer is
# already signed in with az login.
if [ -n "${AZURE_CLI_LOGIN:-}" ]; then "$AZURE_CLI_LOGIN"; fi

cluster=(--subscription "$SUBSCRIPTION" -g "$RESOURCE_GROUP" -n "$CLUSTER")
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
printf '%s' "$MANIFEST" > "$dir/manifest.yaml"
cd "$dir"

# When invoke waits for a command that can't start, the CLI hides Azure's reason behind
# "Operation returned an invalid status 'OK'". Fetching the result separately returns it.
started=$(az aks command invoke "${cluster[@]}" --command "kubectl apply -f manifest.yaml" --file manifest.yaml --no-wait)
id=$(sed -n 's/^command id: \([[:alnum:]]*\),.*/\1/p' <<<"$started")
[ -n "$id" ] || { echo "error: az aks command invoke returned no command id: $started" >&2; exit 1; }

deadline=$((SECONDS + ${TIMEOUT_SECONDS:-600}))
while :; do
  # The CLI prints a sentence instead of JSON until the command finishes.
  result=$(az aks command result "${cluster[@]}" -i "$id" -o json)
  state=$(jq -r '.provisioningState // empty' <<<"$result" 2>/dev/null || true)
  case "$state" in Succeeded | Failed) break ;; esac
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "error: command $id on $CLUSTER is still running. Check it with: az aks command result ${cluster[*]} -i $id" >&2
    exit 1
  fi
  sleep "${POLL_SECONDS:-5}"
done

if [ "$state" = Failed ]; then
  echo "error: AKS couldn't run the command on $CLUSTER: $(jq -r '.reason // "no reason given"' <<<"$result")" >&2
  echo "It runs in a pod on the app nodes. If they are full, the pool needs room to add a node (app_node_pool.max_count and the subscription's vCPU quota). Then apply again." >&2
  exit 1
fi
jq -r '.logs // empty' <<<"$result"
[ "$(jq -r .exitCode <<<"$result")" = 0 ]
