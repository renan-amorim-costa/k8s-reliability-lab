// Reads queue depth from the management HTTP API - the check you would wire
// into an alert. Exits 2 when a threshold is crossed, so a scheduler or a
// pipeline can act on the exit code.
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
  for (const q of queues.filter((x) => x.name.startsWith('orders.'))) {
    const ready = q.messages_ready ?? 0;
    const unacked = q.messages_unacknowledged ?? 0;
    const limit = q.name.endsWith('.dlq') ? maxDlq : maxReady;
    const bad = ready > limit;
    breach ||= bad;
    console.log(`${bad ? 'ALERT' : 'ok   '} ${q.name.padEnd(12)} ready=${ready} unacked=${unacked} consumers=${q.consumers}`);
  }
  process.exit(breach ? 2 : 0);
})().catch((err) => { console.error(err.message); process.exit(1); });
