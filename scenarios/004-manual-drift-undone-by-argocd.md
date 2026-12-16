---
id: "004"
title: Someone scales the deployment by hand - who notices?
blast_radius: two thirds of the capacity, silently
detection: Argo CD application status OutOfSync, then Synced
recovered_by: Argo CD self-heal (automated sync with selfHeal true)
recovery_seconds_warm: "TO MEASURE"
measurement: TO MEASURE - time from kubectl scale to 3 Ready replicas again
status: to-measure
---

## The question

A cluster changed by hand drifts away from what anyone reviewed. With Git as
the source of truth and Argo CD reconciling, does a manual change survive?

## What to do

```powershell
kubectl create namespace argocd
kubectl apply -n argocd --server-side -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl -n argocd rollout status deploy/argocd-repo-server
kubectl apply -f gitops/web-app.yaml
kubectl -n argocd get application web           # wait for Synced / Healthy

$t0 = Get-Date
kubectl scale deploy web --replicas=1           # the manual change
kubectl get deploy web -w                       # watch it come back to 3/3; Ctrl+C
"{0:N1}s" -f ((Get-Date) - $t0).TotalSeconds
kubectl -n argocd get application web -o jsonpath='{.status.operationState.message}'
```

## What the cluster did

TO FILL with the real output.

## Lesson

TO FILL.
