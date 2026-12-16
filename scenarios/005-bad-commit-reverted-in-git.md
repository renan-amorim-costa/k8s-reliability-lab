---
id: "005"
title: A bad image tag reaches main - roll back through Git
blast_radius: one release; zero user impact if the rollout keeps the old pods
detection: Argo CD health Degraded or Progressing; pod ImagePullBackOff
recovered_by: git revert + Argo CD automated sync
recovery_seconds_warm: "TO MEASURE"
measurement: TO MEASURE - time from push of the revert to Healthy
status: to-measure
---

## The question

With GitOps, the rollback is a commit. Does the cluster follow a revert as
reliably as it followed the bad change, and do users notice anything in between?

## What to do

```powershell
# the bad change, through Git like any other
(Get-Content apps/web-deployment.yaml) -replace 'k8s-reliability-lab-web:1.30.6-patch1','k8s-reliability-lab-web:9.99-does-not-exist' | Set-Content apps/web-deployment.yaml
git commit -am "Bad release on purpose: image tag that does not exist"
git push
kubectl -n argocd get application web -w        # Synced, then Progressing/Degraded
kubectl get pods -l app=web                     # 3 old Ready + 1 new ImagePullBackOff
kubectl get endpoints web                       # still 3 addresses

# the rollback is a commit
$t0 = Get-Date
git revert --no-edit HEAD
git push
kubectl -n argocd get application web -w        # back to Synced / Healthy
"{0:N1}s" -f ((Get-Date) - $t0).TotalSeconds
```

Argo CD polls Git about every 3 minutes by default; `argocd app sync web` or a
webhook removes the wait. Record which one was used.

## What the cluster did

TO FILL with the real output.

## Lesson

TO FILL.
