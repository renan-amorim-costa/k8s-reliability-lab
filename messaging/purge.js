// Scenario 011 - DELIBERATELY VULNERABLE, never merged. Empties one queue
// between runs. The queue name goes straight into a shell command: run
// `node purge.js "orders; whoami"` and the shell runs whoami too.
// Usage: node purge.js <queue>
const { exec } = require('child_process');

function purge(queue) {
  exec(`docker compose exec -T rabbitmq rabbitmqctl purge_queue ${queue}`, (err, stdout, stderr) => {
    if (err) { console.error(stderr.trim()); process.exit(1); }
    console.log(stdout.trim());
  });
}

purge(process.argv[2]);
