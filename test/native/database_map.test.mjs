import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
const html = readFileSync(new URL('../../docs/release/DATABASE_MAP.html', import.meta.url), 'utf8');
const catalog = html.match(/<script id="catalog" type="application\/json">([\s\S]*?)<\/script>/)[1];
const tables = JSON.parse(catalog);
const code = html.match(/<script>\n([\s\S]*?)<\/script>/)[1];
test('database map renders every current table without missing metadata exceptions', () => {
  const elements = new Map();
  const handlers = new Map();
  const document = {
    getElementById: id => {
      if (!elements.has(id)) elements.set(id, {textContent: id === 'catalog' ? catalog : '', innerHTML: '', value: '', addEventListener: () => {}});
      return elements.get(id);
    },
    addEventListener: (name, fn) => handlers.set(name, fn),
  };
  vm.runInNewContext(code, {document});
  for (const table of tables) {
    handlers.get('click')({target: {closest: selector => selector === '[data-target]' ? {dataset: {target: table.name}} : null}});
    assert.ok(elements.get('detail').innerHTML.includes(table.name));
    assert.ok(!elements.get('detail').innerHTML.includes('undefined'));
  }
  assert.equal(tables.length, 44);
  for (const retired of ['member_directory', 'group_members', 'member_profiles', 'person_identifiers']) {
    assert.ok(!tables.some(t => t.name === retired));
  }
});
