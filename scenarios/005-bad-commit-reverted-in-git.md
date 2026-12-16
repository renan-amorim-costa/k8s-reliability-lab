---
id: "005"
title: A bad release reaches main - roll back through Git
table_broke: "one release; no traffic to the bad pod"
table_recovered_by: "`git revert` + Argo CD automated sync"
table_recovery: "326s (polling)"
blast_radius: one release; zero user impact if the rollout keeps the old pods
detection: Argo CD health Progressing (Degraded after the progress deadline); new pod 0/1, readiness 404
recovered_by: git revert + Argo CD automated sync
recovery_seconds_warm: "326"
measurement: "time from git push of the revert (14:29:48Z) to Argo CD Synced + Healthy on the revert revision (14:35:14Z), default polling, no manual sync; Application status polled every 2 s, timestamps from operationState and controller logs"
status: measured
---

## The question

With GitOps, the rollback is a commit. Does the cluster follow a revert as
reliably as it followed the bad change, and do users notice anything in between?

## Why the bad change is a probe and not an image tag

The first draft broke the image tag (`9.99-does-not-exist`). It would not have
failed: the security pipeline reads the image name from
`apps/web-deployment.yaml`, builds it and pushes it to GHCR on every push to
`main`. CI would have *created* the missing tag about a minute after the push,
well before Argo CD polled, and the "bad" release would have rolled out fine.

So the bad change is the one from scenario 003, a readiness probe pointing at
a path that returns 404, but this time it arrives the way changes are supposed
to arrive: as a commit on `main`, applied by Argo CD, not by `kubectl patch`.

(Side effect worth fixing later: the same pipeline rebuilds and re-pushes
`1.30.6-patch1` on every push to `main`, so that tag is mutable. Pinning the
deployment by digest, or refusing to overwrite an existing tag, closes it.)

## What to do

```powershell
# the bad change, through Git like any other
#   readinessProbe path: /  ->  /does-not-exist   (edit, then:)
git commit -am "Bad release on purpose: readiness probe on a path that returns 404"
git push
kubectl -n argocd get application web           # wait for the new revision: Synced, Progressing
kubectl get pods -l app=web                     # 3 old 1/1 + 1 new 0/1
kubectl get endpoints web                       # still the 3 old addresses

# the rollback is a commit
git revert --no-edit HEAD
git push
$rev = git rev-parse HEAD; $t0 = Get-Date
# poll until Argo CD reports the revert revision Synced and Healthy
```

No `argocd app sync`, no refresh annotation: the number includes Argo CD's own
polling interval, because that is what a rollback costs with this setup.
A webhook from GitHub, or `argocd app sync web`, removes the wait.

## What the cluster did

2026-12-16, same cluster and Argo CD as scenario 004. Times are UTC.

| Time | Event |
|---|---|
| 14:25:15 | bad commit `fcaef22` pushed; the security pipeline ran on it and **passed** (39 s) |
| 14:28:48 | Argo CD notices it and starts an automated sync - **3 min 33 s** after the push |
| 14:29:18 | new pod `web-77bdfd8bf-v695t` at `0/1`, three old pods `1/1`, Service endpoints unchanged |
| 14:29:48 | revert `9fbc293` pushed |
| 14:30:53 | Argo CD refreshes and still resolves `main` to the bad commit |
| 14:35:13 | next refresh sees the revert |
| 14:35:14 | automated sync to `9fbc293` starts and finishes; Application `Synced` / `Healthy` |

```
NAME            DESIRED   CURRENT   READY
web-77bdfd8bf   0         0         0        <- the bad release, scaled away
web-7b5b5dbdd   3         3         3        <- never stopped serving
readinessProbe path: /
```

- **No user-facing impact observed.** The Service endpoints were the same three
  addresses before the bad sync, during it and after the revert. The bad pod
  never became Ready, so it never received traffic. This was checked at those
  points, not by a continuous load test - a request loop running through the
  whole window would make the claim stronger.
- **The rollback itself took about a second.** The old ReplicaSet was still
  3/3 ready, so undoing the release only meant scaling the bad one to zero.
- **Waiting for Git took 5 min 26 s.** From the revert push to Argo CD acting.
  The refresh at 14:30:53, a minute after the push, still saw the bad commit
  (the controller log shows `repo_ms: 0`, the revision came from cache); the
  next one came at 14:35:13. With the default settings, a GitOps rollback costs
  whatever the polling costs.
- **The ReplicaSet came back from scenario 003.** The bad pod belonged to
  `web-77bdfd8bf`, created 32 minutes earlier by `kubectl patch` in scenario 003.
  Same pod template, same hash, same ReplicaSet: Kubernetes reused it instead of
  creating a new one. Different route (Git instead of kubectl), identical
  object.

## Lesson

**A green pipeline is not a working release.** The security gate passed the
bad commit: it checks CVEs, secrets and manifest misconfiguration, and nothing
in it asks whether the application answers. The readiness probe did, inside the
cluster. A pipeline that should catch this needs a smoke test against a real
deployment (the roadmap item "CI that spins a real cluster").

**The health contract is what makes slow rollback acceptable.** Rollback here
took 5.5 minutes, and that was fine only because `maxUnavailable: 0` and the
readiness probe kept the bad version out of the Service the whole time.
Without them those minutes would have been an outage.

**In an incident, do not wait for the poll.** Revert in Git so the record is
right, then trigger the sync yourself (`argocd app sync web`, or the refresh
annotation) - or configure a GitHub webhook so Argo CD hears about the push in
seconds. Measured here with neither, on purpose, to see the default.

**Git is polled, the cluster is watched.** Scenario 004: a manual change was
undone in under a second. Scenario 005: a commit took 3.5 to 5.5 minutes to
arrive. Same tool, two very different clocks.
