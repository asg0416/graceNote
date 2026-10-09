import assert from 'node:assert/strict';
import test from 'node:test';
import * as XLSX from 'xlsx';

const rows = [
    { 이름: '합성 교인', 전화번호: '01001234567', 출석: '출석', 메모: '첫 줄\n둘째 줄, 쉼표' },
    { 이름: '두 번째 교인', 전화번호: '01000000000', 출석: '결석', 메모: '=1+1' },
];

for (const bookType of ['xlsx', 'biff8'] as const) {
    test(`${bookType}: existing export and browser import API preserve Korean, phones and multiline text`, () => {
        const worksheet = XLSX.utils.json_to_sheet(rows);
        const workbook = XLSX.utils.book_new();
        XLSX.utils.book_append_sheet(workbook, worksheet, '출석제출점검');
        const buffer = XLSX.write(workbook, { bookType, type: 'array' });
        // SmartBatchModal reads the ArrayBuffer from File.arrayBuffer().
        const imported = XLSX.read(buffer);
        assert.equal(imported.SheetNames[0], '출석제출점검');
        const sheet = imported.Sheets[imported.SheetNames[0]];
        assert.deepEqual(XLSX.utils.sheet_to_json(sheet), rows);
        assert.equal(sheet.D3.t, 's');
        assert.equal(sheet.D3.f, undefined);
        const csv = XLSX.utils.sheet_to_csv(sheet);
        assert.match(csv, /01001234567/);
        assert.match(csv, /"첫 줄\n둘째 줄, 쉼표"/);
    });
}

test('CSV import retains Korean header and quoted multiline text', () => {
    const csv = '이름,메모\r\n합성 교인,"첫 줄\n둘째 줄, 쉼표"\r\n';
    const buffer = new TextEncoder().encode('\uFEFF' + csv).buffer;
    const imported = XLSX.read(buffer);
    assert.deepEqual(XLSX.utils.sheet_to_json(imported.Sheets[imported.SheetNames[0]]), [
        { 이름: '합성 교인', 메모: '첫 줄\n둘째 줄, 쉼표' },
    ]);
});
