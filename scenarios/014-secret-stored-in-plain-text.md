---
id: "014"
title: A Secret is stored in plain text - and once encrypted, the key can take the API down
table_broke: "every Secret, Argo CD's included"
table_recovered_by: "encryption at rest in the cluster definition, key outside Git, every Secret rewritten"
table_recovery: "5 of 6 in plain text before, 0 after; API unready until the bad object was removed"
blast_radius: every Secret in the cluster, including the ones nobody created by hand (Argo CD's admin password and TLS key)
detection: reading etcd directly (etcdctl) and comparing the stored bytes with the value
recovered_by: encryption at rest (aescbc) in the cluster definition, key generated outside Git; every existing Secret rewritten
recovery_seconds_warm: "n/a"
measurement: "kind v1.37.0 lab cluster and a throwaway cluster created from the versioned definition; etcdctl on the stored keys; in-cluster traffic pod during an API server crash; gitleaks v8.30.1 on five Secret manifests; 2026-12-16"
status: measured
---

## The question

Kubernetes calls the object a Secret, and `kubectl get secret -o yaml` shows
the value in base64, which looks like it is hidden. Where is the value
actually stored, and who can read it?

## What happened

**1. The value sits in etcd as it was typed.** A Secret was created with
`api-token=s3cr3t-014-before-encryption` and read straight from etcd:

```
/registry/secrets/lab-secrets/demo-014
k8s ... v1 Secret ... demo-014 ... lab-secrets ... api-token s3cr3t-014-before-encryption Opaque
```

Not even base64: the base64 only exists in the API and in YAML, as a way to
carry bytes in text. Anyone who can read etcd, a copy of its data directory
or an etcd backup, reads every Secret.

**2. Encryption at rest turned on.** An `EncryptionConfiguration` with an
`aescbc` provider (random 32-byte key) and `identity` as the fallback was
written to the control-plane node, and the API server started with
`--encryption-provider-config`. Then:

| Secret | In etcd | Through the API |
|---|---|---|
| `demo-014-after`, created after the change | `k8s:enc:aescbc:v1:key1:` followed by ciphertext; the value does not appear | base64 of the value |
| `demo-014`, created before | still in plain text | base64 of the value |

Encryption applies when an object is written. Turning it on does not touch
what is already stored. Through the API both look the same: anyone allowed to
`get` a Secret reads it, encrypted at rest or not.

Across the whole cluster, before and after rewriting every Secret with
`kubectl get secrets -A -o json | kubectl replace -f -`:

| | Plain text | Encrypted |
|---|---|---|
| Before the rewrite | 5 | 1 |
| After the rewrite | 0 | 6 |

Four of the five were Argo CD's: `argocd-initial-admin-secret` (the admin
password), `argocd-secret` (the admin password hash, the server's TLS private
key and `server.secretkey`), `argocd-redis` and `argocd-notifications-secret`. Nobody wrote
those by hand; they were exposed all the same. Argo CD stayed Synced and
Healthy after the rewrite.

**3. Into the cluster definition, without the key in Git.**
`cluster/encryption-config.sh` writes the config with a fresh key to
`cluster/.local/`, which `.gitignore` excludes, and never overwrites an
existing one. `cluster/kind-cluster.yaml` mounts that directory into the
control-plane node and passes the flag to the API server through a kubeadm
patch. A throwaway cluster created from that definition came up in 33 s with
the flag set, and every Secret in it was encrypted from the first write -
2 of 2, counting the bootstrap token kubeadm creates. Nothing to rewrite.

The lab cluster itself was changed by hand on the node, as in step 2; the
definition is what a new cluster gets.

**4. Does the application notice the API server going down?** Enabling
encryption restarts the API server, so the API server was stopped on purpose
(`crictl stop`) with traffic running through the Service from a pod that only
wrote to its own log:

| | |
|---|---|
| API unreachable | 19:29:14.04 |
| API ready again | 19:29:16.65 (about 2.6 s) |
| Requests to the application, 19:29:00 to 19:31:00 | 567, all 200; 52 of them in the 10 s around the crash |

The control plane went down and the data plane did not notice: kube-proxy's
rules and the pods do not need the API server to keep serving.

**5. What a wrong key does.** On the throwaway cluster the key was replaced
by another random one and the API server restarted:

```
$ kubectl get secret demo-014
Error from server (InternalError): Internal error occurred: StorageError: corrupt object,
Code: 7, Key: /secrets/default/demo-014, ... data from the storage is not transformable
revision=0: invalid padding on input
```

Creating a Secret still worked - written with the wrong key. With the right
key put back, `demo-014` was readable again, but the API server never became
ready (`[-]informer-sync failed`). The Secret written under the wrong key was
now the one nobody could decrypt, and one such object was enough for:

- `kubectl get secrets` in that namespace to fail (`StorageReadError: failed
  to read one or more secrets from the storage`);
- a normal `kubectl delete` of it to fail with the same error;
- `/readyz` to stay failed, which is what load balancers in front of a real
  control plane check.

The kubectl on this machine (v1.36.1) did not accept `--ignore-read-errors`,
so the object was deleted from etcd directly (`etcdctl del`), a last resort.
`/readyz` returned ok 23 s later.

**6. Can a Secret reach Git?** Five manifests were scanned with gitleaks
v8.30.1, the version the Jenkins pipeline pins: base64 of plain words, base64
of a random token, a random token in `stringData`, a GitHub token in
`stringData`, and the same GitHub token base64-encoded under `data`. All five
were flagged (`kubernetes-secret-yaml`, `generic-api-key`, `github-pat`),
including the encoded one: gitleaks decodes base64 before matching. The GitHub
Action was not tested here and may run another gitleaks version. The scan ran
on files outside this repository; nothing resembling a secret was committed.

## Lessons

**base64 is a format, not protection.** In etcd the value is not even
encoded. Who can read a Secret is decided by RBAC on the API and by who can
reach etcd and its backups.

**Turning encryption on protects the next write, not the last one.** Every
existing Secret has to be rewritten, and that includes the ones a tool
created on its own.

**The key becomes the thing to protect, and to lose.** A wrong or missing key
does not fail one Secret: it can stop a whole namespace from being listed and
keep the API server unready, and a Secret written under the wrong key keeps
doing it after the right key is back. The key needs a backup kept apart from
the etcd backup, and rotation has to keep the old key readable until every
Secret has been rewritten with the new one.

**With `aescbc` the key lives on the control-plane node, next to the data.**
That protects copies of etcd - backups, snapshots, a disk - not someone who
is on the node. A KMS provider keeps the key outside the cluster; that is what
managed clusters offer, and it was not set up here.

**A measuring tool must not depend on what it measures.** The first attempt
sent the test traffic through `kubectl exec`, which streams through the API
server. When the API server restarted, the stream died
(`websocket: close 1006`) and the script reported failure - of itself. The
second attempt ran the traffic in a pod that only wrote to its own log, read
afterwards.

**Not measured:** how long the API was down when encryption was first turned
on (the probe for that was broken by Git Bash rewriting `/readyz` into a
Windows path), and key rotation. Getting a Secret into the cluster through
GitOps without the value in Git - Sealed Secrets, SOPS, External Secrets - is
the next scenario.
