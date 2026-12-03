import { createHash } from 'node:crypto';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Pure task handlers — easy to unit test, no infra imports.
// `cpu` burns CPU on purpose so HPA/KEDA + node autoscaling are visible under k6 load.
export const processors = {
  async cpu({ payload }) {
    const rounds = Math.min(Number(payload?.rounds ?? 200_000), 2_000_000);
    let h = 'seed';
    for (let i = 0; i < rounds; i++) h = createHash('sha256').update(h).digest('hex');
    return { rounds, digest: h.slice(0, 16) };
  },

  async io({ payload }) {
    const ms = Math.min(Number(payload?.ms ?? 500), 30_000);
    await sleep(ms);
    return { sleptMs: ms };
  },

  async report({ payload }) {
    const items = Array.isArray(payload?.items) ? payload.items : [];
    const nums = items.map(Number).filter(Number.isFinite);
    const sum = nums.reduce((a, b) => a + b, 0);
    return { count: nums.length, sum, avg: nums.length ? sum / nums.length : 0 };
  },
};

export async function runTask(data) {
  const fn = processors[data.type];
  if (!fn) throw new Error(`unknown task type: ${data.type}`);
  return fn(data);
}
