---
id: "004"
title: Someone scales the deployment by hand - who notices?
table_broke: "two thirds of the capacity for ~3s"
table_recovered_by: "Argo CD self-heal (under 1s to act)"
table_recovery: "3.3s"
blast_radius: two thirds of the capacity, silently
detection: Argo CD application status OutOfSync, then Synced
recovered_by: Argo CD self-heal (automated sync with selfHeal true)
recovery_seconds_warm: "3.3"
measurement: "PowerShell loop polling readyReplicas/spec.replicas every 0.5 s from just before kubectl scale; attribution from the Application operationState and the Deployment managedFields"
status: measured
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
do {
  Start-Sleep -Milliseconds 500
  $r = kubectl get deploy web -o jsonpath='{.status.readyReplicas}/{.spec.replicas}'
  Write-Host ("{0,6:N1}s  ready/desired = {1}" -f ((Get-Date) - $t0).TotalSeconds, $r)
} until ($r -eq '3/3')

# who put it back?
$t0.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
kubectl -n argocd get application web -o jsonpath='{.status.operationState.startedAt} {.status.operationState.finishedAt} {.status.operationState.operation.initiatedBy.automated}'
kubectl get deploy web --show-managed-fields -o jsonpath='{range .metadata.managedFields[*]}{.manager}/{.operation}/{.time}  {end}'
```

## What the cluster did

2026-12-16. kind v1.37.0, three nodes; Argo CD from the `stable` install
manifest, all seven pods Running after about two minutes; Application `web`
Synced / Healthy before the test.

```
deployment.apps/web scaled
   0.8s  ready/desired = 1/3
   1.4s  ready/desired = 1/3
   2.0s  ready/desired = 1/3
   2.6s  ready/desired = 1/3
   3.3s  ready/desired = 3/3
```

- By the **first sample (0.8 s)** the desired count was already back at 3. The
  manual `replicas: 1` existed in the spec for less than a second, too short for
  the loop to see it.
- It was still enough to do damage: two of the three pods were already being
  terminated, so the service ran on **one replica** for about 3 seconds while
  their replacements went through the startup and readiness probes.
- **3.3 s** from the manual change to three ready replicas again.

Who put it back - the evidence, not the assumption:

```
$t0 (just before kubectl scale)       2026-12-16T14:23:15Z
Application operationState            startedAt 14:23:15Z  finishedAt 14:23:15Z  initiatedBy.automated true
                                      message: successfully synced (all tasks run)
Deployment managedFields              kubectl-client-side-apply/Update/14:00:51Z
                                      kubectl.exe/Update/14:03:42Z          (scenario 003's patch and undo)
                                      argocd-controller/Update/14:23:15Z    <- the self-heal
                                      kube-controller-manager/Update/14:23:18Z  (status: 3 ready)
```

An automated sync, started and finished in the same second as the manual
change, and the `argocd-controller` field manager writing the Deployment at
that second. The status write three seconds later is the controller manager
reporting the replicas ready, which matches the 3.3 s from the loop.
Timestamps have one-second resolution, so "under a second" is the honest
reading, not a precise number.

## Lesson

**Self-heal shortens the damage, it does not prevent it.** Argo CD undid the
change in under a second, but `kubectl scale` had already told the ReplicaSet
to delete two pods and that cannot be called back. For three seconds the
service ran on a third of its capacity. Against a manual change the real
protection is upstream - RBAC that does not give people write access to
production - and self-heal is the net under it.

**Drift detection is a watch, not a poll.** Git is polled (scenario 005 measures
that); the cluster is not. Argo CD reacted in the same second because it
watches the live objects. That asymmetry is the point: a change in Git can
wait minutes, a change in the cluster cannot.

**Prove who acted.** "It came back, so Argo did it" is an assumption. The
`managedFields` of the object name every writer and when; here they put
`argocd-controller` at the exact second. The same check finds the writer when
something changes a resource and nobody admits to it.

**Not measured, worth knowing:** if the replica count were owned by a
HorizontalPodAutoscaler, this same self-heal would fight the autoscaler on
every scale event. The usual fix is to leave `replicas` out of the manifest or
tell Argo CD to ignore that field (`ignoreDifferences`).
