import { describe, expect, it } from 'vitest';
import { createMetrics } from '../../src/metrics.js';
import { testConfig } from '../helpers/fakes.js';

async function buildInfo(metrics: ReturnType<typeof createMetrics>) {
  const all = await metrics.registry.getMetricsAsJSON();
  return all.find((m) => m.name === 'roombook_build_info')?.values;
}

describe('roombook_build_info', () => {
  it('is one series with the value 1, labelled with the build and the deployment', async () => {
    const config = testConfig({ APP_VERSION: '1.1.0', GIT_SHA: 'abc1234', APP_ENV: 'staging', DEPLOY_SLOT: 'green' });
    expect(await buildInfo(createMetrics('api', config))).toEqual([
      { value: 1, labels: { version: '1.1.0', commit: 'abc1234', environment: 'staging', slot: 'green', service: 'api' } },
    ]);
  });
  it('has an empty slot label outside blue/green', async () => {
    const config = testConfig({ APP_ENV: 'production' });
    const [series] = (await buildInfo(createMetrics('worker', config)))!;
    expect(series!.labels).toMatchObject({ environment: 'production', slot: '', service: 'worker' });
  });
});
