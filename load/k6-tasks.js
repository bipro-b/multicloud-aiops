// k6 run -e API_URL=https://api.aws.example.com load/k6-tasks.js
// Ramps traffic so you can film: HPA scales the API, KEDA scales workers on queue depth,
// then Karpenter / cluster-autoscaler adds nodes.
import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE = __ENV.API_URL || 'http://localhost:8080';

export const options = {
  scenarios: {
    ramp: {
      executor: 'ramping-arrival-rate',
      startRate: 5,
      timeUnit: '1s',
      preAllocatedVUs: 50,
      maxVUs: 400,
      stages: [
        { target: 50, duration: '2m' },
        { target: 200, duration: '5m' },
        { target: 200, duration: '3m' },
        { target: 0, duration: '2m' },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<800'],
  },
};

export default function () {
  const res = http.post(
    `${BASE}/v1/tasks`,
    JSON.stringify({ type: 'cpu', payload: { rounds: 150000 } }),
    { headers: { 'Content-Type': 'application/json' } },
  );
  check(res, { 'accepted': (r) => r.status === 202 });
  sleep(0.1);
}
