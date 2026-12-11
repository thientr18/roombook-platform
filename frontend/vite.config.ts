import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';

// The browser always calls the API on the same origin, under /api.
// - Development: Vite forwards /api to the backend (API_PROXY_TARGET, default http://localhost:3000).
// - Production: the web server (Nginx) serves dist/ and forwards /api to the backend.
// So the build contains no API address, and one build works in every environment.
export default defineConfig({
  plugins: [react()],
  server: {
    port: 5173,
    proxy: { '/api': process.env.API_PROXY_TARGET ?? 'http://localhost:3000' },
  },
  build: { outDir: 'dist', sourcemap: false },
  test: { environment: 'node', include: ['src/**/*.test.ts'] },
});
