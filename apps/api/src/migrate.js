// Idempotent schema migration. Runs as an Argo CD PreSync Job (see Helm chart),
// so app pods never race each other on DDL.
import pg from 'pg';
import { config } from './config.js';

const MIGRATIONS = [
  {
    id: '001_tasks',
    sql: `
      CREATE TABLE IF NOT EXISTS tasks (
        id          UUID PRIMARY KEY,
        type        TEXT NOT NULL,
        payload     JSONB NOT NULL DEFAULT '{}'::jsonb,
        status      TEXT NOT NULL,
        result      JSONB,
        cloud       TEXT NOT NULL,
        created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
        updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
      );
      CREATE INDEX IF NOT EXISTS tasks_status_idx ON tasks (status);
    `,
  },
];

const client = new pg.Client({ connectionString: config.databaseUrl });
await client.connect();
try {
  // Advisory lock: safe even if two migration jobs start at once.
  await client.query('SELECT pg_advisory_lock(727274)');
  await client.query(`CREATE TABLE IF NOT EXISTS schema_migrations (
    id TEXT PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT now())`);
  for (const m of MIGRATIONS) {
    const { rowCount } = await client.query('SELECT 1 FROM schema_migrations WHERE id = $1', [m.id]);
    if (rowCount) continue;
    await client.query('BEGIN');
    await client.query(m.sql);
    await client.query('INSERT INTO schema_migrations (id) VALUES ($1)', [m.id]);
    await client.query('COMMIT');
    console.log(JSON.stringify({ msg: 'migration applied', id: m.id }));
  }
} catch (err) {
  await client.query('ROLLBACK').catch(() => {});
  console.error(err);
  process.exitCode = 1;
} finally {
  await client.query('SELECT pg_advisory_unlock(727274)').catch(() => {});
  await client.end();
}
