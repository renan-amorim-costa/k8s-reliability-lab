# Troubleshooting runbook

What to look at, in which order, when something is wrong. Every entry comes
from a failure that was caused and measured in this repository, and links to
it. The commands assume the namespace `default` and the service `web`.

## The first two minutes

1. **What does a user get?** Ask through the Gateway, the way users
   come in, not in the pod.

   ```bash
   bash scripts/measure-gateway.sh split 100     # status and version of 100 answers
   ```

2. **What changed?** Most failures here began with a release, a config or a
   hand-made change.

   ```bash
   kubectl rollout history deploy/web
   kubectl -n argocd get application web -o jsonpath='{.status.sync.status} {.status.health.status} {.status.sync.revision}{"\n"}'
   kubectl get events --sort-by=.lastTimestamp | tail -20
   ```

3. **If a release did it, go back first and investigate after.** Going back
   takes seconds; finding out why does not.

   ```bash
   git revert <commit> && git push               # the way that lasts: Argo CD applies main
   kubectl rollout undo deploy/web               # only without GitOps: Argo CD would undo it
   ```

4. **Follow the request until it stops:** Gateway, route, Service, endpoints,
   pod.

   ```bash
   kubectl get httproute web -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
   kubectl get endpointslices -l kubernetes.io/service-name=web
   kubectl get pods -l app=web -o wide
   ```

## Find the symptom

| What you see | Go to |
|---|---|
| a new pod `0/1 Running`, the rollout does not finish | [Running, not Ready](#running-not-ready) |
| a pod stuck in `ContainerCreating` | [ContainerCreating](#containercreating) |
| a pod stuck in `Pending` | [Pending](#pending) |
| restarts going up, `CrashLoopBackOff` | [Restarting](#restarting) |
| everything green, users get errors | [Green and broken](#green-and-broken) |
| a few errors at every release | [Errors only during releases](#errors-only-during-releases) |
| the config changed, the behaviour did not | [Old config still served](#old-config-still-served) |
| a fix applied by hand disappears | [Manual change undone](#manual-change-undone) |
| merged, but not in the cluster | [Merged, not running](#merged-not-running) |
| the tag is right, the behaviour is not | [Which image is running](#which-image-is-running) |
| a canary stopped, went back or will not move | [Canary stopped](#canary-stopped) |
| `kubectl get secrets` fails, the API is not ready | [Secrets unreadable](#secrets-unreadable) |
| a queue grows, or one consumer never rests | [Queue stuck](#queue-stuck) |

## Pods

### Running, not Ready

```bash
kubectl describe pod <pod> | sed -n '/^Events/,$p'
```

`Readiness probe failed` with a status code means the process is up and the
page it is asked for is wrong. Users are safe while the old pods are there
(`maxUnavailable: 0`). Go back, then fix the probe or the page.
[003](../scenarios/003-bad-release-blocked-by-readiness.md)

### ContainerCreating

Same command. `secret "..." not found` or `configmap "..." not found` means a
volume has nothing to mount. For a Secret that comes through Git, ask its
SealedSecret:

```bash
kubectl get sealedsecret web-basic-auth -o jsonpath='{.status.conditions[*].message}{"\n"}'
```

Empty means it was opened. `no key could decrypt secret` is the controller's key: restore it from the
backup. The pod recovers by itself at the kubelet's next try, 76 s here.
[015](../scenarios/015-secret-through-gitops.md)

### Pending

The scheduler says why, node by node, in the events. `didn't match
PersistentVolume's node affinity` means the pod's volume lives on a node that
is away: bring the node back (`kubectl uncordon <node>`). Deleting the claim
"to unblock it" deletes the data.
[017](../scenarios/017-the-data-outlives-the-pod.md)

### Restarting

```bash
kubectl logs <pod> --previous                  # what the dead container said
kubectl get pod <pod> -o jsonpath='{.status.containerStatuses[0].lastState.terminated.reason} {.status.containerStatuses[0].lastState.terminated.exitCode}{"\n"}'
```

`OOMKilled` is the memory limit. The wait between restarts grows on its own:
5 s, then 17, then 29 for the same crash. Downtime that grows is not a crash
that got worse. [017](../scenarios/017-the-data-outlives-the-pod.md)

## Traffic

### Green and broken

Pods Ready, rollout finished, route accepted, users with errors. Ready means
the probe passed, and the probe checks one page. Count real answers by
version:

```bash
bash scripts/measure-gateway.sh split 1000
```

- **500 with a version header:** that version is broken. Take it out of the
  route, or go back.
- **500 with no version header:** the Gateway answered, no pod was called. Read
  the route's conditions (step 4 above): `BackendNotFound` is a wrong name.

[018](../scenarios/018-a-canary-takes-its-share-of-the-failures.md)

### Errors only during releases

```bash
bash scripts/measure-rollout.sh restart 40     # this restarts every pod
```

Connections refused or timed out while pods are replaced: they stop before the
Service forgets them. Check that the `preStop` sleep is still there:

```bash
kubectl get deploy web -o jsonpath='{.spec.template.spec.containers[0].lifecycle}{"\n"}'
```

[013](../scenarios/013-rolling-update-drops-requests.md),
[016](../scenarios/016-ci-injects-the-failure.md)

## Config, Git and images

### Old config still served

The file in the pod can be new while the process runs the old one. Compare
what is served with what is mounted:

```bash
kubectl exec deploy/web -- sh -c 'grep X-Config-Version /etc/nginx/conf.d/default.conf'
bash scripts/measure-gateway.sh split 20       # the v= column is what is served
```

If they differ, the pods need a rollout. If it happens at every change, the
ConfigMap has lost the hash in its name.
[012](../scenarios/012-config-change-never-reached-nginx.md)

### Manual change undone

Argo CD did it, in under a second, and it is right to. Change Git. In an
emergency, turn automatic sync off first, and write down that it is off.
[004](../scenarios/004-manual-drift-undone-by-argocd.md)

### Merged, not running

```bash
git rev-parse origin/main
kubectl -n argocd get application web -o jsonpath='{.status.sync.revision}{"\n"}'
```

Different: Argo CD has not looked yet. It asks Git every few minutes, and a
revert once waited 5 min 26 s. Do not wait:

```bash
kubectl -n argocd annotate application web argocd.argoproj.io/refresh=normal --overwrite
```

Same, and still wrong: the problem is in the manifests, not in the delivery.
[005](../scenarios/005-bad-commit-reverted-in-git.md)

### Which image is running

A tag can point to a new image; a digest cannot. Read the digest:

```bash
kubectl get pods -l app=web -o jsonpath='{range .items[*]}{.metadata.name} {.status.containerStatuses[0].imageID}{"\n"}{end}'
bash scripts/check-pin.sh                      # the manifest against the registry
```

[009](../scenarios/009-one-tag-ten-images.md)

## Canary stopped

```bash
kubectl get rollout front -o jsonpath='{.status.phase} {.status.message}{"\n"}'
kubectl get analysisrun --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].status.phase} {.items[-1:].status.metricResults[0].measurements[*].value}{"\n"}'
```

| It says | It means | Do |
|---|---|---|
| `Failed`, values at or over 0.05 | the new version fails users | nothing is urgent, users are on the old one; fix the version |
| `Error`, no values | the canary got no requests, or Prometheus did not answer | check both; the version was not judged |
| `Inconclusive`, `NaN` | requests stopped during the release | decide: bring traffic back and retry, or abort |

[019](../scenarios/019-a-broken-canary-rolls-itself-back.md)

## Secrets unreadable

```bash
kubectl get --raw '/readyz?verbose' | grep -v ok
```

`StorageReadError` after a change of the encryption key: one Secret written
with another key is enough to keep the API server unready. Put the right key
back first. An object that no key opens has to leave etcd directly, the last
resort. [014](../scenarios/014-secret-stored-in-plain-text.md)

## Queue stuck

```bash
node messaging/queue-depth.js 100 0            # exit code 2 = over the limit, 1 = could not check
```

Messages in the dead-letter queue: they were given up on, with a reason; read
one before sending it back. One consumer busy and nothing done: the same
message is coming back forever, so check that failures use `basic.reject`,
not `basic.nack`. [006](../scenarios/006-poison-message-dead-lettered.md)

## After it is over

- The time it started, was noticed, was mitigated and ended. The gap between
  the first two is usually the largest.
- What would have noticed it sooner? If the answer is "a user", a check is
  missing.
- Turn the failure into a test, and see the test fail once with the defect in.
  [016](../scenarios/016-ci-injects-the-failure.md) has one that never could.
