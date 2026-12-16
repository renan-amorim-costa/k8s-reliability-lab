---
id: "005"
title: A bad release reaches main - roll back through Git
blast_radius: one release; zero user impact if the rollout keeps the old pods
detection: Argo CD health Progressing (Degraded after the progress deadline); new pod 0/1, readiness 404
recovered_by: git revert + Argo CD automated sync
recovery_seconds_warm: "TO MEASURE"
measurement: TO MEASURE - time from push of the revert to Argo CD Synced + Healthy on the revert revision (default polling, no manual sync)
status: to-measure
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

TO FILL with the real output.

## Lesson

TO FILL.
