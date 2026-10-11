import { describe, expect, it } from 'vitest';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { importAiConfig, loadConfig, parseConfig, saveConfig } from '../src/config.js';
import { aiAvailable } from '../src/ai.js';

describe('importAiConfig', () => {
  it('takes the provider of the Windows version when this config has none, and keeps its own feeds', () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sgimp-'));
    const win = path.join(tmp, 'win-feeds.txt');
    fs.writeFileSync(win, '@interval 600\n@ai on\n@aiapi openai\n@aiurl https://api.test/v1\n@aimodel m1\n@aikey secret\n@aibatch 20\nA | X | https://x.test\n');
    const noAi = path.join(tmp, 'noai-feeds.txt');
    fs.writeFileSync(noAi, '@ai off\nA | Y | https://y.test\n'); // a candidate without a provider is skipped
    const dir = path.join(tmp, 'own');
    const cfg = loadConfig(dir);
    expect(cfg.ai.baseUrl).toBe('');
    const from = importAiConfig(cfg, path.join(dir, 'feeds.txt'), [path.join(dir, 'feeds.txt'), noAi, path.join(tmp, 'missing.txt'), win]);
    expect(from).toBe(win);
    expect(cfg.ai).toMatchObject({ enabled: true, baseUrl: 'https://api.test/v1', model: 'm1', apiKey: 'secret', maxBatch: 20 });
    expect(aiAvailable(cfg.ai)).toBe(true);
    expect(cfg.feeds.length).toBeGreaterThan(5);
    saveConfig(dir, cfg);
    const again = parseConfig(fs.readFileSync(path.join(dir, 'feeds.txt'), 'utf8'));
    expect(again.ai.model).toBe('m1');
    expect(again.feeds).toHaveLength(cfg.feeds.length);
    expect(importAiConfig(cfg, path.join(dir, 'feeds.txt'), [noAi])).toBe('');
    fs.rmSync(tmp, { recursive: true });
  });
});
