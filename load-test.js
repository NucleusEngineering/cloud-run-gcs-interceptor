import http from 'k6/http';
import { check, sleep } from 'k6';

// ==============================================================================
// k6 Load Test Scenario
// Simulates realistic traffic: ramping up/down virtual users and mixing requests
// ==============================================================================

export const options = {
  stages: [
    { duration: '1m', target: 20 },  // Ramp up to 20 virtual users (VUs) over 1 minute
    { duration: '3m', target: 20 },  // Stay at 20 VUs for 3 minutes (baseline load)
    { duration: '1m', target: 50 },  // Spike to 50 VUs over 1 minute (traffic peak)
    { duration: '2m', target: 50 },  // Stay at 50 VUs for 2 minutes
    { duration: '1m', target: 0 },   // Ramp down to 0 VUs over 1 minute
  ],
  thresholds: {
    // Performance goals:
    http_req_failed: ['rate<0.01'],   // Less than 1% of requests should fail
    http_req_duration: ['p(95)<400'], // 95% of requests should complete under 400ms
  },
};

// Pool of base image names that exist in your GCS bucket (update these to match your actual images)
const existingImages = ['car1', 'car2', 'car3', 'car4', 'car5'];
const sizes = ['64x64', '128x128', '256x256', '512x512'];
const formats = ['jpg', 'jpeg'];

export default function () {
  // Target host can be passed via environment variable (defaults to localhost)
  const host = __ENV.TARGET_HOST || 'http://localhost:8080';

  const rand = Math.random();
  let url = '';
  let expectedStatus = 200;

  if (rand < 0.75) {
    // 1. 75% High-probability Cache Hits
    // We pull from a small set of images/sizes so they are cached in GCS after the first request
    const img = existingImages[Math.floor(Math.random() * existingImages.length)];
    const size = '128x128'; // Most common size
    const format = 'jpg';
    url = `${host}/${img}_${size}.${format}`;
  } else if (rand < 0.95) {
    // 2. 20% Cache Misses / New Resizes
    // We request random combinations of image, size, and format to trigger the resizing logic
    const img = existingImages[Math.floor(Math.random() * existingImages.length)];
    const size = sizes[Math.floor(Math.random() * sizes.length)];
    const format = formats[Math.floor(Math.random() * formats.length)];
    url = `${host}/${img}_${size}.${format}`;
  } else {
    // 3. 5% Requests for Non-Existent Images
    // Simulates broken links or bad requests, ensuring the proxy returns 404 correctly
    url = `${host}/non_existent_file_128x128.jpg`;
    expectedStatus = 404;
  }

  const res = http.get(url);

  check(res, {
    'status is expected': (r) => r.status === expectedStatus,
    'protocol is HTTP/1.1 or HTTP/2': (r) => r.proto === 'HTTP/1.1' || r.proto === 'HTTP/2',
  });

  // Think time: Simulates real user behavior (1 to 3 seconds delay between actions)
  sleep(Math.random() * 2 + 1);
}
