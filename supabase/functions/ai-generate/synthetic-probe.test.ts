import { syntheticMemoProbe } from './synthetic-probe.ts';
const dev = 'https://eftdfxmdiefdduksdpwg.supabase.co';
Deno.test('probe only works in DEV for verified master with explicit marker', () => {
  for (const [url, master, marker] of [
    [dev, false, 'memo-v1'], ['https://other.invalid', true, 'memo-v1'],
    [dev, true, null], [dev, true, 'arbitrary'],
  ] as const) {
    if (syntheticMemoProbe(url, master, marker) !== null) throw Error('probe boundary failed');
  }
});
Deno.test('probe is fixed synthetic data and has bounded output', () => {
  const result = syntheticMemoProbe(dev, true, 'memo-v1')!;
  if (result.generationConfig.maxOutputTokens !== 1024 ||
      !result.contents[0].parts[0].text.includes('실제 사람이 아닌 테스트 데이터')) throw Error('fixture invalid');
});
