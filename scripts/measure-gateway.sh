#!/usr/bin/env bash
# Sends traffic through the Gateway and counts who answered and how.
#
#   scripts/measure-gateway.sh split [requests]   back-to-back requests, then a count
#   scripts/measure-gateway.sh watch [seconds]    one request every 0.2 s, with a time
#                                                 on each, to see when a change lands
#
# The client is a pod inside the cluster: on kind the Gateway's LoadBalancer
# Service never gets an external address, so the pod calls the Envoy Service
# by its cluster DNS name. Each line is "time status version", where version
# is the X-Config-Version header: 2 is web, canary and canary-broken are the
# canary (scenario 018). Prints the count of every status and version pair.
set -euo pipefail

mode="${1:-split}"
n="${2:-1000}"
probe_image='curlimages/curl:8.24.0'
log="$(mktemp)"
trap 'rm -f "$log"' EXIT

case "$mode" in split|watch) ;; *) echo "unknown mode: $mode" >&2; exit 2 ;; esac

svc="$(kubectl get svc -n envoy-gateway-system \
  -l gateway.envoyproxy.io/owning-gateway-name=web,gateway.envoyproxy.io/owning-gateway-namespace=default \
  -o jsonpath='{.items[0].metadata.name}')"
url="http://$svc.envoy-gateway-system.svc.cluster.local/"

if [ "$(kubectl get pod probe -o jsonpath='{.status.phase}' 2>/dev/null || true)" != Running ]; then
  kubectl delete pod probe --ignore-not-found >/dev/null
  kubectl run probe --image="$probe_image" --restart=Never --command -- sleep infinity >/dev/null
  kubectl wait --for=condition=Ready pod/probe --timeout=60s >/dev/null
fi

if [ "$mode" = split ]; then
  kubectl exec probe -- sh -c "
    i=0
    while [ \$i -lt $n ]; do
      curl -s -o /dev/null --max-time 2 -w '%{http_code} v=%header{x-config-version}\n' $url
      i=\$((i+1))
    done" > "$log"
else
  kubectl exec probe -- sh -c "
    end=\$((\$(date +%s) + $n))
    while [ \$(date +%s) -lt \$end ]; do
      echo \"\$(date -u +%T) \$(curl -s -o /dev/null --max-time 2 -w '%{http_code} v=%header{x-config-version}' $url)\"
      sleep 0.2
    done" > "$log"
  cat "$log"
fi

echo "mode=$mode lines=$(wc -l < "$log") url=$url"
awk '{print $(NF-1), $NF}' "$log" | sort | uniq -c
