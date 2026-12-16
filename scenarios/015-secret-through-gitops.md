---
id: "015"
title: A Secret through GitOps - the value stays out of Git, and the controller's key becomes the one to lose
table_broke: "every Secret delivered through Git"
table_recovered_by: "Sealed Secrets; key backup outside Git; CI tests that `/private/` asks for the password"
table_recovery: "Secret back 2 s after the key was restored, stuck rollout done in 76 s"
blast_radius: every Secret delivered through Git; with the controller key lost, the next pod that needs one never starts
detection: SealedSecret status ("no key could decrypt secret"), Argo CD health Degraded, pod events FailedMount; in CI, a request that must get 401
recovered_by: the controller key restored from a backup kept outside Git; CI tests the password page's behaviour, not only its syntax
recovery_seconds_warm: "2 (Secret back after the key was restored); 76 (stuck rollout completed)"
measurement: "kind v1.37.0, Sealed Secrets v0.41.2, Argo CD; commits 32e0233 and 7ab7715; traffic through the Service every 0.2 s; per-pod file timestamps; gitleaks 8.24.3 and 8.30.1 over the whole history; GitHub Actions runs 49886939406, 49886939345, 49888396597, 49889939725 (red) and 49891174628, 49891174570 (green); 2026-12-16"
status: measured
---

## The question

Scenario 014 showed that a Secret manifest cannot live in Git: gitleaks flags
it, and rightly so. Argo CD deploys whatever is in Git. How does a password
reach the cluster through GitOps without its value ever being in the
repository, and what does that cost?

## The setup

- `platform/sealed-secrets/`: the Sealed Secrets controller, release manifest
  pinned by version and image pinned by digest. The controller makes a key
  pair inside the cluster; the private key never leaves it.
  `sealing-cert.pem` is the public half, committed so anyone can seal.
  The `kubeseal` binary was checked against the release's published SHA-256;
  `controller.yaml` has no published checksum (its SHA-256 here: `5973b18e…`).
- `apps/nginx/default.conf`: a page, `/private/`, behind HTTP basic auth.
  The password file comes from the Secret `web-basic-auth`.
- `apps/web-basic-auth.sealed.yaml`: that Secret, sealed with the public
  certificate. What is in Git is ciphertext; the password itself was generated
  locally and kept in `cluster/.local/`, which Git ignores.

## What happened

**1. The first config passed every check and had no password at all.** The
first version of `/private/` answered with `return 200`:

```
no password  -> 200
wrong password -> 200
right password -> 200
```

nginx runs `return` in its rewrite phase, before the access phase where
`auth_basic` checks the password, so the check never ran. `nginx -T` - the
pipeline's config guard - accepted it: the syntax was valid. Serving a file
instead (`alias`) gave 401, 401, 200. Two more facts measured on the image
before it reached the cluster: replacing the password file took effect on the
next request with no reload (nginx opens it per request), and with no
password file at all `/private/` answered 403 - it fails closed.

**2. Deployed through Git (32e0233).** Argo CD's own poll picked it up:

| UTC | Event |
|---|---|
| 19:45:52 | SealedSecret created; the controller created the Secret (owner: the SealedSecret) and the new ReplicaSet, all in the same second |
| 19:45:55 - 19:46:02 | rollout, one pod at a time |

Traffic during the rollout: 285 requests, 0 failed (the preStop sleep of
scenario 013 at work). In the cluster: no password 401, wrong password 401,
right password 200, `/` 200. gitleaks over `apps/` and `platform/`: 0
findings - against 5 of 5 for the plain Secret manifests of scenario 014.

**3. Copying the sealed file elsewhere opens nothing.** The same SealedSecret
applied in another namespace: `no key could decrypt secret (htpasswd)`, and no
Secret was created. A SealedSecret is sealed for one namespace and one name.

**4. Losing the controller's key.** The key was backed up to `cluster/.local/`,
then deleted, and the controller restarted, as a cluster rebuilt without the
backup would be:

- the controller made a new key, and the SealedSecret went to
  `no key could decrypt secret`;
- the Secret it had already created was still there, and `/private/` still
  answered 200 - from outside, nothing looked broken;
- Argo CD marked the application **Degraded**.

Then the Secret was deleted, as on a new cluster where it never existed, and
the pods were rolled under traffic. The new pod stayed in `ContainerCreating`
(`MountVolume.SetUp failed for volume "basic-auth": secret "web-basic-auth"
not found`), the three old pods kept serving (`maxUnavailable: 0`), and 284
requests went through with 0 failures. On a cluster built from scratch there
would be no old pods to keep serving - that part is inference, not measured.

The key restored from the backup:

| | |
|---|---|
| Secret recreated by the controller | 2 s after the key was applied |
| Stuck rollout complete | 76 s after - the pod waited for the kubelet's next mount retry (its events showed retries backing off) |

**5. Changing the password through Git (7ab7715).** A new password sealed and
committed; no other change:

| UTC | Event |
|---|---|
| 19:53:07 | Argo CD refresh |
| 19:53:09 | Secret updated |
| 19:53:13.38 | file swapped in pod 1 (+4 s) |
| 19:53:37.34 | file swapped in pod 2 (+28 s) |
| 19:53:40.36 | file swapped in pod 3 (+31 s) |

No rollout (Deployment revision 17 before and after), and no reload needed.
But for about 27 seconds the replicas disagreed: sampled once a second through
the Service, the old password and the new one each got 200 or 401 depending on
which pod answered. A mounted Secret changes pod by pod, at the kubelet's own
pace.

**6. The pipeline was red, and it had been since scenario 014.** Three
pushes in a row (9f32baf, 32e0233, 7ab7715) had a red job, noticed only here:

| Job | Cause | Fix |
|---|---|---|
| smoke, since 9f32baf | the cluster definition mounts the encryption key from `cluster/.local/`, which Git ignores, so the CI cluster's API server never started (`kubeadm init ... context deadline exceeded`) | CI runs `cluster/encryption-config.sh` and gets a key of its own |
| smoke, from 32e0233 on | the SealedSecret opens only in the lab | CI installs the same controller, creates a Secret of the same name with a password made for the run, and checks `/private/`: 401 with no password, 401 with a wrong one, 200 with the test one |
| secrets, at 9f32baf | gitleaks flagged the demonstration value in the scenario 014 write-up | that one finding is accepted by fingerprint in `.gitleaksignore` |
| secrets, at 7ab7715 | gitleaks flagged the SealedSecret's ciphertext - the first sealing (32e0233) had passed, the re-sealing of the same kind of password did not | an exception in `.gitleaks.toml`, below |

The new `/private/` check was bitten before it was trusted: against the
`return 200` config it printed `200 200 200` and exited 1; against the fixed
one, `401 401 200` and exit 0.

The gitleaks exception took three measurements to get right:

- The GitHub Action ran gitleaks **8.24.3**, the Jenkins library **8.30.1**.
  Both flagged the same two findings in the history, but 8.24.3 ignores the
  allowlist format. The Action is now pinned to 8.30.1 too.
- The first exception said: file named `*.sealed.yaml` AND a line shaped like
  ciphertext. In 8.30.1 the `paths` entry let the whole file through anyway:
  a GitHub token placed in a `.sealed.yaml` file was not reported.
- The exception kept is the line shape alone - a key followed by 300+
  characters of base64 starting with `Ag`. With it, the full history scans
  clean (run locally), the token in the `.sealed.yaml` file is caught again, and the real
  SealedSecret passes. What it lets through: a ciphertext-shaped line in any
  file, which is the accepted risk.

After the fix: both workflows green (runs 49891174628 and 49891174570), the
smoke log showing `no password: 401, wrong password: 401, test password: 200`.

## Lessons

**Valid syntax is not correct behaviour.** A password page that asked for no
password passed `nginx -T`. The pipeline now tests what the page does, and the
test was shown to fail on the bad config before it was trusted.

**The secret moved; it did not disappear.** Sealed Secrets keeps the value out
of Git by putting a private key in the cluster. Losing that key looked like
nothing at first - the Secrets already created stayed, the page kept working -
and would have shown on the next pod that needed one. The key needs a backup
outside Git and outside the cluster, and restoring it was measured: 2 s for the
Secret, 76 s for the stuck rollout.

**A Secret change is not atomic across replicas.** No rollout and no reload is
convenient, and it means three pods with two different passwords for half a
minute. When that matters, the change should go through a rollout, as the
ConfigMap does since scenario 012.

**A red pipeline nobody looks at is not a gate.** The smoke and secrets jobs
failed on three pushes before anyone opened them. Every push is now followed
until both workflows finish.

**Read what the scanner scanned.** The secrets job passed at 32e0233 with the
scenario 014 finding already in the history, because on a push the Action
scans only the pushed commits (`0232799^..32e0233`, 2 commits), not the whole
history - while the workflow's own comment said "whole history". Jenkins does
scan the whole history; the comment is corrected.

**One tool, two versions, two answers.** The same gitleaks rule set behaved
differently in 8.24.3 and 8.30.1 because the Action did not pin a version. A
scanner's version belongs in the pipeline next to the image digests and
action SHAs.

**Not measured:** a cluster built from scratch without the controller key
(inferred above), the controller's periodic key renewal, and how long a
committed `sealing-cert.pem` keeps working after a renewal.
