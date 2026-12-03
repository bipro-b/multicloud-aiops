// Twelve-factor config: everything comes from env, validated once at boot.
const num = (v, d) => (v === undefined || v === '' ? d : Number(v));

export const config = Object.freeze({
  port: num(process.env.PORT, 8080),
  host: process.env.HOST ?? '0.0.0.0',
  logLevel: process.env.LOG_LEVEL ?? 'info',
  databaseUrl: process.env.DATABASE_URL ?? 'postgres://app:app@localhost:5432/app',
  redisUrl: process.env.REDIS_URL ?? 'redis://localhost:6379',
  queueName: process.env.QUEUE_NAME ?? 'tasks',
  cloud: process.env.CLOUD ?? 'local',
  version: process.env.APP_VERSION ?? 'dev',
  // Chaos knobs — used to simulate a "bad deploy" so Argo Rollouts
  // analysis fails and the canary is auto-aborted (and Sentinel gets paged).
  chaosErrorRate: num(process.env.CHAOS_ERROR_RATE, 0),
  chaosLatencyMs: num(process.env.CHAOS_LATENCY_MS, 0),
  shutdownGraceMs: num(process.env.SHUTDOWN_GRACE_MS, 10_000),
});
