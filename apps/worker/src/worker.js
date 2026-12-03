import http from 'node:http';
import pg from 'pg';
import pino from 'pino';
import IORedis from 'ioredis';
import { Worker } from 'bullmq';
import client from 'prom-client';
import { runTask } from './processors.js';

const cfg = {
  databaseUrl: process.env.DATABASE_URL ?? 'postgres://app:app@localhost:5432/app',
  redisUrl: process.env.REDIS_URL ?? 'redis://localhost:6379',
  queueName: process.env.QUEUE_NAME ?? 'tasks',
  concurrency: Number(process.env.CONCURRENCY ?? 4),
  metricsPort: Number(process.env.METRICS_PORT ?? 9100),
  shutdownGraceMs: Number(process.env.SHUTDOWN_GRACE_MS ?? 25_000),
};

const log = pino({ level: process.env.LOG_LEVEL ?? 'info' });
const pool = new pg.Pool({ connectionString: cfg.databaseUrl, max: cfg.concurrency + 2 });
const connection = new IORedis(cfg.redisUrl, { maxRetriesPerRequest: null });

// ---- metrics
const registry = new client.Registry();
client.collectDefaultMetrics({ register: registry });
const processed = new client.Counter({
  name: 'tasks_processed_total', help: 'Tasks processed', labelNames: ['type', 'outcome'], registers: [registry],
});
const duration = new client.Histogram({
  name: 'task_duration_seconds', help: 'Task processing time', labelNames: ['type'],
  buckets: [0.05, 0.1, 0.5, 1, 2, 5, 10, 30], registers: [registry],
});

const setStatus = (id, status, result = null) =>
  pool.query('UPDATE tasks SET status = $2, result = $3, updated_at = now() WHERE id = $1', [id, status, result]);

const worker = new Worker(
  cfg.queueName,
  async (job) => {
    const end = duration.startTimer({ type: job.data.type });
    await setStatus(job.data.id, 'running');
    try {
      const result = await runTask(job.data);
      await setStatus(job.data.id, 'done', result);
      processed.inc({ type: job.data.type, outcome: 'success' });
      return result;
    } catch (err) {
      const final = job.attemptsMade + 1 >= (job.opts.attempts ?? 1);
      await setStatus(job.data.id, final ? 'failed' : 'retrying', { error: err.message });
      processed.inc({ type: job.data.type, outcome: 'error' });
      throw err;
    } finally {
      end();
    }
  },
  { connection, concurrency: cfg.concurrency },
);

worker.on('failed', (job, err) => log.warn({ jobId: job?.id, err: err.message }, 'job failed'));
worker.on('error', (err) => log.error({ err }, 'worker error'));

// ---- probes + metrics server
let ready = false;
worker.on('ready', () => { ready = true; log.info({ queue: cfg.queueName }, 'worker ready'); });

const server = http.createServer(async (req, res) => {
  if (req.url === '/healthz') return res.writeHead(200).end('ok');
  if (req.url === '/readyz') return res.writeHead(ready ? 200 : 503).end(ready ? 'ready' : 'not-ready');
  if (req.url === '/metrics') {
    res.setHeader('content-type', registry.contentType);
    return res.end(await registry.metrics());
  }
  res.writeHead(404).end();
});
server.listen(cfg.metricsPort, () => log.info({ port: cfg.metricsPort }, 'metrics listening'));

// ---- graceful shutdown: finish in-flight jobs (KEDA scale-in sends SIGTERM)
let stopping = false;
async function shutdown(signal) {
  if (stopping) return;
  stopping = true;
  ready = false;
  log.info({ signal }, 'draining');
  setTimeout(() => process.exit(1), cfg.shutdownGraceMs).unref();
  await worker.close(); // waits for active jobs
  await Promise.allSettled([connection.quit(), pool.end()]);
  server.close(() => process.exit(0));
}
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
