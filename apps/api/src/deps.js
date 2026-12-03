import pg from 'pg';
import { Queue } from 'bullmq';
import IORedis from 'ioredis';

// Real infra adapters. Tests inject fakes with the same shape instead.
export function createDeps(config) {
  const pool = new pg.Pool({
    connectionString: config.databaseUrl,
    max: 10,
    idleTimeoutMillis: 30_000,
    connectionTimeoutMillis: 5_000,
  });
  const redis = new IORedis(config.redisUrl, { maxRetriesPerRequest: null });
  const queue = new Queue(config.queueName, {
    connection: redis,
    defaultJobOptions: {
      attempts: 3,
      backoff: { type: 'exponential', delay: 1000 },
      removeOnComplete: 1000,
      removeOnFail: 5000,
    },
  });

  return {
    db: {
      query: (text, params) => pool.query(text, params),
      ping: async () => { await pool.query('SELECT 1'); },
      close: () => pool.end(),
    },
    queue: {
      add: (name, data, opts) => queue.add(name, data, opts),
      ping: async () => { await redis.ping(); },
      close: async () => { await queue.close(); await redis.quit(); },
    },
  };
}
