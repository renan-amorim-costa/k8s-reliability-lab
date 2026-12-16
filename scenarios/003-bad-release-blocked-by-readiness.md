---
id: "003"
title: A release that starts but cannot serve - does it take traffic?
table_broke: "one release; zero user impact"
table_recovered_by: "readiness probe + `maxUnavailable: 0`, then `rollout undo`"
table_recovery: "0.3s (undo)"
blast_radius: one release; zero user impact if the health contract holds
detection: kubectl rollout status deploy/web (stalls) + kubectl get endpoints web
recovered_by: readiness probe + rolling update with maxUnavailable 0, then kubectl rollout undo
recovery_seconds_warm: "0.3"
measurement: endpoints before, during and after the bad rollout; wall clock from rollout undo to rollout status complete (PowerShell Get-Date)
status: measured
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
kubectl patch deploy web --type=json --patch-file scenarios/003-bad-readiness.patch.json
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

Measured on 2026-12-16, kind v1.37.0, three nodes, image
`ghcr.io/renan-amorim-costa/k8s-reliability-lab-web:1.30.6-patch1`.

**First, the good release.** Applying the new manifest (health contract,
non-root, read-only root filesystem) replaced the three pods one at a time in
about 20 seconds: `1 out of 3 new replicas`, `2 out of 3`, then `1 old replicas
are pending termination`. With `maxUnavailable: 0` the Service never had fewer
than three ready backends. The endpoints moved to the named port:
`10.244.1.4:8080, 10.244.1.5:8080, 10.244.2.3:8080`.

**Then the bad release.** Readiness pointed at `/does-not-exist`:

| Check | Result |
|---|---|
| `kubectl rollout status --timeout=60s` | `error: timed out waiting for the condition` (stuck at `1 out of 3 new replicas`) |
| pods | three old `1/1 Running` + one new `0/1 Running` |
| endpoints | unchanged: the same three addresses, none from the new pod |
| events on the new pod | `Readiness probe failed: HTTP probe failed with statuscode: 404`, x21 over 93s |
| new pod restarts | `0` |

The rollout stopped itself after one pod: with `maxSurge: 1` and
`maxUnavailable: 0` it cannot remove an old pod until a new one is ready, and
the new one never was.

**The rollback.** `kubectl rollout undo deploy/web` to `rollout status`
complete: **0.3 s**. Nothing had to start: the old ReplicaSet was still running
all three pods, so undoing meant scaling the broken one down. History went from
revisions `1, 2, 3` to `1, 3, 4`: the good template came back as revision 4.

## Lessons

- **Readiness and liveness answer different questions, and here that mattered.**
  The bad pod failed readiness 21 times and was restarted zero times, because
  liveness checks `/` and nginx was healthy. Readiness says "do not send me
  traffic"; liveness says "I am stuck, restart me". Had both pointed at the
  broken path, the pod would have entered a restart loop on top of being out of
  rotation.
- **`maxUnavailable: 0` turns a bad release into a stalled release.** The
  failure stayed on one surge pod. Users saw nothing; the signal was a rollout
  that did not finish, which is why `rollout status` with a timeout belongs in
  a pipeline.
- **A rollback is fast when the old version never left.** 0.3 s is not the
  time to start pods; it is the time to stop routing to a broken one that never
  got traffic in the first place.
- **An imperative rollback drifts from the source of truth.** `kubectl` warned
  that the `last-applied-configuration` annotation was not updated. The cluster
  is fine; the record of how it got there is not. That is the gap scenario 005
  closes: with Argo CD, the rollback is a `git revert`.
