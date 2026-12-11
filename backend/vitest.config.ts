import { defineConfig } from 'vitest/config';

// Two test projects:
//   unit        - no network, no database. Runs anywhere: `npm test`
//   integration - real PostgreSQL and Redis from TEST_DATABASE_URL and TEST_REDIS_URL:
//                 `npm run test:integration`
export default defineConfig({
  test: {
    projects: [
      { test: { name: 'unit', include: ['test/unit/**/*.test.ts'], environment: 'node' } },
      {
        test: {
          name: 'integration',
          include: ['test/integration/**/*.test.ts'],
          environment: 'node',
          // Integration test files share one database: run them one after another.
          fileParallelism: false,
          testTimeout: 20000,
          hookTimeout: 30000,
        },
      },
    ],
  },
});
