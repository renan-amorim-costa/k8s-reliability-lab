#!/usr/bin/env bash
# Counts the requests that fail while the web Deployment rolls out.
#
#   scripts/measure-rollout.sh [restart|wait] [seconds]
#
# restart  triggers the rollout itself (kubectl rollout restart), so the
#          measurement can be repeated without a commit
# wait     only sends traffic; something else rolls the pods (an Argo CD sync)
#
# Traffic comes from a pod inside the cluster, through the Service, the same
# path a real client takes: one request every 0.2 s, 2 s timeout each.
# Prints every failed request and a one-line summary. Exit 1 if any failed.
set -euo pipefail

mode="${1:-restart}"
secs="${2:-40}"
probe_image='curlimages/curl:8.24.0'
log="$(mktemp)"
trap 'rm -f "$log"' EXIT

if ! kubectl get pod probe >/dev/null 2>&1; then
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
if [ "$mode" = restart ]; then
  kubectl rollout restart deploy/web >/dev/null
  kubectl rollout status deploy/web --timeout=120s >/dev/null
  echo "rollout finished $(date -u +%T)"
fi
wait "$traffic"

total=$(wc -l < "$log")
failed=$(grep -vc ' 200 ' "$log" || true)
grep -v ' 200 ' "$log" || true
echo "requests=$total failed=$failed versions: $(awk '{print $3}' "$log" | sort | uniq -c | tr -s ' ' | tr '\n' ' ')"
[ "$failed" -eq 0 ]
