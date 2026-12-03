import { test } from 'node:test';
import assert from 'node:assert/strict';
import { buildApp } from '../src/app.js';

const baseConfig = {
  logLevel: 'silent', cloud: 'test', version: 't', chaosErrorRate: 0, chaosLatencyMs: 0,
};

function fakeDeps({ healthy = true } = {}) {
  const rows = new Map();
  const jobs = [];
  return {
    jobs,
    db: {
      ping: async () => { if (!healthy) throw new Error('down'); },
      query: async (sql, params) => {
        if (sql.startsWith('INSERT')) {
          rows.set(params[0], { id: params[0], type: params[1], status: params[3], cloud: params[4] });
          return { rows: [], rowCount: 1 };
        }
        const row = rows.get(params[0]);
        return { rows: row ? [row] : [], rowCount: row ? 1 : 0 };
      },
    },
    queue: {
      ping: async () => {},
      add: async (name, data) => { jobs.push({ name, data }); },
    },
  };
}

test('healthz is always ok', async () => {
  const app = buildApp({ config: baseConfig, deps: fakeDeps({ healthy: false }), logger: false });
  const res = await app.inject({ url: '/healthz' });
  assert.equal(res.statusCode, 200);
});

test('readyz returns 503 when a dependency is down', async () => {
  const app = buildApp({ config: baseConfig, deps: fakeDeps({ healthy: false }), logger: false });
  const res = await app.inject({ url: '/readyz' });
  assert.equal(res.statusCode, 503);
});

test('POST /v1/tasks enqueues and GET returns it', async () => {
  const deps = fakeDeps();
  const app = buildApp({ config: baseConfig, deps, logger: false });
  const created = await app.inject({ method: 'POST', url: '/v1/tasks', payload: { type: 'cpu' } });
  assert.equal(created.statusCode, 202);
  const { id } = created.json();
  assert.equal(deps.jobs.length, 1);
  assert.equal(deps.jobs[0].data.id, id);

  const fetched = await app.inject({ url: `/v1/tasks/${id}` });
  assert.equal(fetched.statusCode, 200);
  assert.equal(fetched.json().status, 'queued');
});

test('rejects unknown task type', async () => {
  const app = buildApp({ config: baseConfig, deps: fakeDeps(), logger: false });
  const res = await app.inject({ method: 'POST', url: '/v1/tasks', payload: { type: 'nope' } });
  assert.equal(res.statusCode, 400);
});

test('chaos error rate 1.0 fails business routes but not probes', async () => {
  const app = buildApp({ config: { ...baseConfig, chaosErrorRate: 1 }, deps: fakeDeps(), logger: false });
  assert.equal((await app.inject({ method: 'POST', url: '/v1/tasks', payload: { type: 'cpu' } })).statusCode, 500);
  assert.equal((await app.inject({ url: '/healthz' })).statusCode, 200);
});

test('metrics endpoint exposes RED metrics', async () => {
  const app = buildApp({ config: baseConfig, deps: fakeDeps(), logger: false });
  await app.inject({ url: '/healthz' });
  const res = await app.inject({ url: '/metrics' });
  assert.match(res.body, /http_requests_total/);
});
