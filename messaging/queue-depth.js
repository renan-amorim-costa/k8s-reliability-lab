// Reads queue depth from the management HTTP API - the check you would wire
// into an alert. Exits 2 when a threshold is crossed, so a scheduler or a
// pipeline can act on the exit code. Exits 1 when it could not check: the API
// is away, or the queues do not exist or have no counts yet.
// Usage: node queue-depth.js [maxReady] [maxDlq]
const maxReady = Number(process.argv[2] || 100);
const maxDlq = Number(process.argv[3] || 0);
const base = process.env.RABBIT_API || 'http://localhost:15672/api';
const auth = 'Basic ' + Buffer.from(process.env.RABBIT_AUTH || 'guest:guest').toString('base64');

(async () => {
  const res = await fetch(`${base}/queues/%2F`, { headers: { Authorization: auth } });
  if (!res.ok) throw new Error(`management API answered ${res.status}`);
  const queues = await res.json();
  let breach = false;
  const watched = queues.filter((x) => x.name.startsWith('orders.'));
  // Nothing to look at is not the same as nothing wrong (scenario 019).
  if (watched.length === 0) throw new Error('no orders.* queue found: nothing was checked');
  for (const q of watched) {
    // A new queue has no counts for its first seconds: that is unknown, not 0.
    if (q.messages_ready === undefined) throw new Error(`no counts for ${q.name} yet: nothing was checked`);
    const ready = q.messages_ready;
    const unacked = q.messages_unacknowledged ?? 0;
    const limit = q.name.endsWith('.dlq') ? maxDlq : maxReady;
    const bad = ready > limit;
    breach ||= bad;
    console.log(`${bad ? 'ALERT' : 'ok   '} ${q.name.padEnd(12)} ready=${ready} unacked=${unacked} consumers=${q.consumers}`);
  }
  process.exit(breach ? 2 : 0);
})().catch((err) => { console.error(err.message); process.exit(1); });
