---
id: "017"
title: The database pod dies - which writes survive, and what a volume does not protect
table_broke: "every confirmed write, with no volume; the database, for as long as its node is away"
table_recovered_by: "StatefulSet + PersistentVolumeClaim; a backup when the volume itself is gone"
table_recovery: "0 confirmed writes lost in 6 pod and process kills; restore from backup in 7 s, 258 rows short"
blast_radius: every client of the database; down 4 to 29 s per kill, and until the node returns when the node is out
detection: a client that logs whether the database confirmed each insert, compared with the rows in the table afterwards
recovered_by: the volume, for a dead pod or process; the node coming back, for a lost node; pg_dump, for a lost volume
recovery_seconds_warm: 4
measurement: "kind v1.37.0, local-path storage, PostgreSQL 18.7; 1 pod delete without a volume, 3 pod deletes and 3 kill -9 with one, 4 node cordons, 1 volume deletion with restore; 2026-12-16"
status: measured
---

## The question

Every workload so far could be replaced by a fresh copy of itself. A database
cannot. When its pod dies, are the writes it already confirmed still there?
And what is the volume itself not able to protect?

## How it was measured

`storage/db.yaml` runs one PostgreSQL. `storage/writer.yaml` is the client: it
inserts a numbered row, waits for the answer, and logs `ACK` or `FAIL`. After
each failure the numbers with an `ACK` are compared with the rows in the
table. **Confirmed and missing is data loss.** Failed and missing is only an
error the client already knows about.

## What happened

**Without a volume** - the same pod as a Deployment, with its data in an
`emptyDir`. 135 writes confirmed, then the pod was deleted. The replacement
came up `1/1 Ready` with an empty database: `relation "t" does not exist`. All
135 were gone, and the readiness probe was green, because PostgreSQL was
accepting connections. It had just never heard of the data.

**With a volume** - StatefulSet and a PersistentVolumeClaim:

| Failure | Times | Confirmed writes lost | Client without writes |
|---|---|---|---|
| pod deleted | 3 | 0 | 4 s, 4 s, 4 s |
| `kill -9` on the database process | 3 | 0 | 5 s, 17 s, 29 s |

After a `kill -9` PostgreSQL logs `database system was not properly shut down;
automatic recovery in progress` and replays its write-ahead log. The replay
took well under a second. The growing downtime is not the database: it is the
kubelet, which waits longer before each restart of a container that keeps
dying (`Back-off restarting failed container`).

**The node is out.** The node holding the database was cordoned and the pod
deleted, as a drain does. The pod stayed `Pending`, with a healthy worker
free:

```
0/3 nodes are available: 1 node(s) didn't match PersistentVolume's node
affinity, 1 node(s) had untolerated taint(s), 1 node(s) were unschedulable.
```

The volume is a directory on one node, and the pod can only run where it is.
It recovered 3 s after the node was uncordoned, with nothing lost, and would
have waited for as long as the node stayed away. The other three cordons gave
the same 3 s, and the client was writing again 2 to 3 s after that.

**The StatefulSet is deleted.** The claim and the volume stayed. Applying the
manifest again brought back the same 1,311 rows.

**The claim is deleted.** The StorageClass has `reclaimPolicy: Delete`, so the
volume went with it. What was left was the `pg_dump` taken 18 s before the
last write:

| | Rows |
|---|---|
| in the table when it was lost | 1,569 |
| restored from the backup | 1,311 |
| lost: written after the backup | 258 |

Database recreated and restored in 7 s. That time is for a table of two small
columns; it grows with the data.

## Lessons

**Ready says it answers, not that it remembers.** The database that had lost
everything passed the same probe as the one that had lost nothing.

**A volume protects against losing the pod, and that is all.** It did nothing
for a node that was away and nothing for its own deletion. Availability when a
node is lost needs either storage that can move between nodes or a second copy
of the database on another one; this lab has neither, on purpose, and says so.

**The age of the last backup is the size of the loss.** Restoring was quick
and still lost 258 confirmed writes. How often to back up is a decision about
how much data may be lost, not about disk space.

**Not measured.** A node that loses power, as opposed to one that is cordoned:
Kubernetes then waits before it gives up on the pod, and the kill tests here
killed the process, not the machine, so they do not test whether the disk
kept what it was told to keep. Scheduled backups and replication are not built
here either.
