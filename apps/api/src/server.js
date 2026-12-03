import { config } from './config.js';
import { createDeps } from './deps.js';
import { buildApp } from './app.js';

const deps = createDeps(config);
const app = buildApp({ config, deps });

let shuttingDown = false;
async function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  app.log.info({ signal }, 'shutting down');
  // Hard deadline so a stuck dependency can't block pod termination.
  const timer = setTimeout(() => process.exit(1), config.shutdownGraceMs);
  timer.unref();
  try {
    await app.close(); // stops accepting, drains in-flight requests
    await Promise.allSettled([deps.queue.close(), deps.db.close()]);
    process.exit(0);
  } catch (err) {
    app.log.error({ err }, 'shutdown error');
    process.exit(1);
  }
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
process.on('unhandledRejection', (err) => {
  app.log.fatal({ err }, 'unhandledRejection');
  shutdown('unhandledRejection');
});

try {
  await app.listen({ port: config.port, host: config.host });
} catch (err) {
  app.log.fatal({ err }, 'failed to start');
  process.exit(1);
}
