---
id: "003"
title: A release that starts but cannot serve - does it take traffic?
blast_radius: one release; zero user impact if the health contract holds
detection: kubectl rollout status deploy/web (stalls) + kubectl get endpoints web
recovered_by: readiness probe + rolling update with maxUnavailable 0, then kubectl rollout undo
recovery_seconds_warm: "TO MEASURE"
measurement: TO MEASURE - endpoints count during the bad rollout, time from undo to rollout complete
status: to-measure
---

## The question

Scenarios 001 and 002 had no readiness probe, so "Ready" meant "the process
started". This one adds the health contract (`apps/web-deployment.yaml`) and
asks: when a release starts but cannot serve, does the Service keep sending it
traffic?

## What to do

```powershell
kubectl apply -f apps/
kubectl rollout status deploy/web
kubectl get endpoints web                       # 3 addresses

# the bad release: readiness now checks a path that does not exist
kubectl patch deploy web --type=json -p='[{"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/path","value":"/does-not-exist"}]'
kubectl rollout status deploy/web --timeout=60s # expected: it does not complete
kubectl get pods -l app=web                     # expected: 3 old Ready + 1 new 0/1
kubectl get endpoints web                       # expected: still the 3 old addresses
kubectl describe pod <new-pod>                  # Readiness probe failed: HTTP probe failed with statuscode: 404

# back out
$t0 = Get-Date
kubectl rollout undo deploy/web
kubectl rollout status deploy/web
"{0:N1}s" -f ((Get-Date) - $t0).TotalSeconds
```

## What the cluster did

TO FILL with the real output.

## Lesson

TO FILL.
