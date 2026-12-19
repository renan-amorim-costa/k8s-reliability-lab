#!/usr/bin/env bash
# Releases a version of front and reports what clients got while the Rollout
# decided on its own (scenario 019).
#
#   scripts/measure-canary.sh <v1|v2|broken|flaky> [traffic|silent]
#
# traffic  a pod inside the cluster sends requests through the Gateway the
#          whole time, about 15 per second (default)
# silent   no requests at all: what does the analysis say about a version
#          nobody called?
#
# The only command sent to the cluster is the release itself, a new config
# name in the Rollout. It then waits until the Rollout is Healthy, Degraded or
# Paused, and prints every change of weight, the analysis results and the
# count of every status and version. Times are seconds after the release.
set -euo pipefail

version="${1:-}"
mode="${2:-traffic}"
probe_image='curlimages/curl:8.24.0'
case "$version" in v1|v2|broken|flaky) ;; *) echo "version: v1, v2, broken or flaky" >&2; exit 2 ;; esac
case "$mode" in traffic|silent) ;; *) echo "mode: traffic or silent" >&2; exit 2 ;; esac

log="$(mktemp)"
traffic=''
stop_traffic() {
  # inside sh -c: Git Bash on Windows rewrites a bare /tmp argument
  kubectl exec probe -- sh -c 'touch /tmp/stop' || true
  if [ -n "$traffic" ]; then wait "$traffic" || true; traffic=''; fi
}
trap 'stop_traffic; rm -f "$log"' EXIT

get() { kubectl get rollout front -o jsonpath="{$1}"; }
now() { kubectl exec probe -- date +%s | tr -d '\r'; }

current="$(get '.spec.template.spec.volumes[1].configMap.name')"
[ "$current" != "front-$version" ] || { echo "front-$version is already the version in the Rollout" >&2; exit 2; }

if [ "$(kubectl get pod probe -o jsonpath='{.status.phase}' 2>/dev/null || true)" != Running ]; then
  kubectl delete pod probe --ignore-not-found --force --grace-period=0 >/dev/null 2>&1
  kubectl run probe --image="$probe_image" --restart=Never --command -- sleep infinity >/dev/null
  kubectl wait --for=condition=Ready pod/probe --timeout=60s >/dev/null
fi
svc="$(kubectl get svc -n envoy-gateway-system \
  -l gateway.envoyproxy.io/owning-gateway-name=web,gateway.envoyproxy.io/owning-gateway-namespace=default \
  -o jsonpath='{.items[0].metadata.name}')"
url="http://$svc.envoy-gateway-system.svc.cluster.local/"

kubectl exec probe -- sh -c 'rm -f /tmp/stop'
if [ "$mode" = traffic ]; then
  kubectl exec probe -- sh -c "
    while [ ! -e /tmp/stop ]; do
      echo \"\$(date +%s) \$(curl -s -o /dev/null --max-time 2 -H 'Host: front.lab' -w '%{http_code} v=%header{x-config-version}' $url)\"
      sleep 0.05
    done" > "$log" &
  traffic=$!
  sleep 5
fi

t0="$(now)"
echo "release front-$version, mode $mode"
kubectl patch rollout front --type=json -p \
  "[{\"op\":\"replace\",\"path\":\"/spec/template/spec/volumes/1/configMap/name\",\"value\":\"front-$version\"}]" >/dev/null
generation="$(get '.metadata.generation')"

last=''
deadline=$((t0 + 420))
while :; do
  state="$(kubectl get rollout front -o jsonpath='{.status.observedGeneration}|{.status.phase}|{.status.canary.weights.canary.weight}|{.status.message}')"
  IFS='|' read -r seen phase weight message <<< "$state"
  if [ "${phase}|${weight}" != "$last" ]; then
    echo "+$(( $(now) - t0 ))s  $phase  canary weight ${weight:-0}%  $message"
    last="${phase}|${weight}"
  fi
  if [ "$seen" = "$generation" ]; then
    case "$phase" in Healthy|Degraded|Paused) break ;; esac
  fi
  [ "$(now)" -lt "$deadline" ] || { echo "no decision in 420 s" >&2; exit 1; }
done

revision="$(kubectl get rollout front -o jsonpath='{.metadata.annotations.rollout\.argoproj\.io/revision}')"
kubectl get analysisrun --sort-by=.metadata.creationTimestamp -o jsonpath='{range .items[*]}{.metadata.annotations.rollout\.argoproj\.io/revision} {.metadata.name}: {.status.phase}, answers: {.status.metricResults[0].measurements[*].value} {.status.metricResults[0].measurements[*].message}{"\n"}{end}' |
  awk -v r="$revision" '$1 == r { $1 = "analysis"; print }'

if [ "$mode" = traffic ]; then
  sleep 5                           # requests after the decision
  stop_traffic
  awk -v t0="$t0" '
    { n++; key = $2 " " $3; c[key]++
      if ($2 != 200) { bad++; if (!first) first = $1; last = $1 } }
    END {
      for (k in c) printf "%7d  %s\n", c[k], k
      if (bad) printf "requests=%d failed=%d (%.1f%%), first failure +%ds, last +%ds\n", n, bad, 100*bad/n, first-t0, last-t0
      else     printf "requests=%d failed=0\n", n
    }' "$log"
  [ "$(wc -l < "$log")" -gt 100 ] || { echo "too few requests: the measurement itself failed" >&2; exit 1; }
fi
