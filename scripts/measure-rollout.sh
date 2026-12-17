#!/usr/bin/env bash
# Counts the requests that fail while something happens to the web pods.
#
#   scripts/measure-rollout.sh [restart|kill|wait] [seconds]
#
# restart  rolls every pod (kubectl rollout restart), as a release does
#          (scenario 013); repeatable without a commit
# kill     deletes one pod, as a node drain or an eviction does (scenario 001)
# wait     only sends traffic; something else acts on the pods (an Argo CD sync)
#
# Traffic comes from a pod inside the cluster, through the Service, the same
# path a real client takes: one request every 0.2 s, 2 s timeout each.
# Prints every failed request and a one-line summary. Exit 1 if any request
# failed, or if too few were sent to mean anything. The smoke workflow runs
# restart on every pull request; kill is for measuring by hand, because it
# misses a missing preStop most of the time (scenario 016).
set -euo pipefail

mode="${1:-restart}"
secs="${2:-40}"
probe_image='curlimages/curl:8.24.0'
log="$(mktemp)"
trap 'rm -f "$log"' EXIT

case "$mode" in restart|kill|wait) ;; *) echo "unknown mode: $mode" >&2; exit 2 ;; esac

# a probe pod left over from an earlier run may have ended: it cannot be reused
if [ "$(kubectl get pod probe -o jsonpath='{.status.phase}' 2>/dev/null || true)" != Running ]; then
  kubectl delete pod probe --ignore-not-found >/dev/null
  kubectl run probe --image="$probe_image" --restart=Never --command -- sleep infinity >/dev/null
  kubectl wait --for=condition=Ready pod/probe --timeout=60s >/dev/null
fi

# rc is curl's exit code: 7 = connection refused, 28 = timed out
kubectl exec probe -- sh -c "
  end=\$((\$(date +%s) + $secs))
  while [ \$(date +%s) -lt \$end ]; do
    r=\$(curl -s -o /dev/null --max-time 2 -w '%{http_code} v=%header{x-config-version}' http://web/)
    rc=\$?
    echo \"\$(date -u +%T) \$r rc=\$rc\"
    sleep 0.2
  done" > "$log" &
traffic=$!

sleep 3
case "$mode" in
  restart)
    kubectl rollout restart deploy/web >/dev/null
    kubectl rollout status deploy/web --timeout=120s >/dev/null
    echo "rollout finished $(date -u +%T)"
    ;;
  kill)
    pod="$(kubectl get pods -l app=web -o jsonpath='{.items[0].metadata.name}')"
    kubectl delete pod "$pod" --wait=false >/dev/null
    echo "deleted $pod $(date -u +%T)"
    ;;
esac
wait "$traffic"

total=$(wc -l < "$log")
failed=$(grep -vc ' 200 ' "$log" || true)
grep -v ' 200 ' "$log" || true
echo "mode=$mode requests=$total failed=$failed versions: $(awk '{print $3}' "$log" | sort | uniq -c | tr -s ' ' | tr '\n' ' ')"

# a loop that never ran would report 0 failures; at one request per 0.2 s
# plus curl time, $secs seconds give well over 2 requests per second
if [ "$total" -lt $((secs * 2)) ]; then
  echo "too few requests ($total in ${secs}s): the measurement itself failed" >&2
  exit 1
fi
[ "$failed" -eq 0 ]
