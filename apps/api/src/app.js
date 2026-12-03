import Fastify from 'fastify';
import { randomUUID } from 'node:crypto';
import { registry, httpRequests, httpDuration, tasksEnqueued } from './metrics.js';

const TASK_TYPES = ['cpu', 'io', 'report'];

const createTaskSchema = {
  body: {
    type: 'object',
    required: ['type'],
    additionalProperties: false,
    properties: {
      type: { type: 'string', enum: TASK_TYPES },
      payload: { type: 'object', default: {} },
    },
  },
};

const getTaskSchema = {
  params: {
    type: 'object',
    required: ['id'],
    properties: { id: { type: 'string', format: 'uuid' } },
  },
};

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/**
 * Build the Fastify app. `deps` = { db, queue } so tests can inject fakes.
 */
export function buildApp({ config, deps, logger = true }) {
  const app = Fastify({
    logger: logger === true ? { level: config.logLevel } : logger,
    genReqId: (req) => req.headers['x-request-id'] ?? randomUUID(),
    requestIdHeader: 'x-request-id',
    trustProxy: true,
  });

  // --- RED metrics on every response (route template keeps cardinality low)
  app.addHook('onResponse', async (req, reply) => {
    const route = req.routeOptions?.url ?? 'unmatched';
    if (route === '/metrics') return;
    const labels = { method: req.method, route, status: String(reply.statusCode) };
    httpRequests.inc(labels);
    httpDuration.observe(labels, reply.elapsedTime / 1000);
  });

  // --- Chaos injection on business routes only (never on probes)
  app.addHook('preHandler', async (req) => {
    if (!req.url.startsWith('/v1/')) return;
    if (config.chaosLatencyMs > 0) await sleep(config.chaosLatencyMs);
    if (config.chaosErrorRate > 0 && Math.random() < config.chaosErrorRate) {
      const err = new Error('chaos: injected failure');
      err.statusCode = 500;
      throw err;
    }
  });

  // --- Probes: liveness is process-only; readiness checks dependencies
  app.get('/healthz', async () => ({ status: 'ok' }));

  app.get('/readyz', async (req, reply) => {
    try {
      await Promise.all([deps.db.ping(), deps.queue.ping()]);
      return { status: 'ready' };
    } catch (err) {
      req.log.warn({ err }, 'readiness failed');
      return reply.code(503).send({ status: 'not-ready' });
    }
  });

  app.get('/metrics', async (req, reply) => {
    reply.header('content-type', registry.contentType);
    return registry.metrics();
  });

  app.get('/', async () => ({
    service: 'api',
    version: config.version,
    cloud: config.cloud,
  }));

  // --- Business API
  app.post('/v1/tasks', { schema: createTaskSchema }, async (req, reply) => {
    const id = randomUUID();
    const { type, payload } = req.body;
    await deps.db.query(
      'INSERT INTO tasks (id, type, payload, status, cloud) VALUES ($1, $2, $3, $4, $5)',
      [id, type, payload, 'queued', config.cloud],
    );
    await deps.queue.add(type, { id, type, payload }, { jobId: id });
    tasksEnqueued.inc({ type });
    return reply.code(202).send({ id, status: 'queued' });
  });

  app.get('/v1/tasks/:id', { schema: getTaskSchema }, async (req, reply) => {
    const { rows } = await deps.db.query(
      'SELECT id, type, status, result, cloud, created_at, updated_at FROM tasks WHERE id = $1',
      [req.params.id],
    );
    if (rows.length === 0) return reply.code(404).send({ error: 'not_found' });
    return rows[0];
  });

  app.setErrorHandler((err, req, reply) => {
    const status = err.statusCode ?? 500;
    if (status >= 500) req.log.error({ err }, 'request failed');
    reply.code(status).send({
      error: status >= 500 ? 'internal_error' : err.code ?? 'bad_request',
      message: status >= 500 ? 'Internal Server Error' : err.message,
      requestId: req.id,
    });
  });

  return app;
}
