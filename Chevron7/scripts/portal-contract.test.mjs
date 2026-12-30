// SPDX-License-Identifier: EUPL-1.2
// Offline controls. Never change the operator's downloaded portal scripts.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import test from 'node:test';

function replay(t, files, ...options) {
    const dir = fs.mkdtempSync(path.join(tmpdir(), 'chevron7-portal-'));
    t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
    const root = path.join(dir, 'Chevron7');
    for (const name of ['scripts/portal-contract.mjs', 'WebExtension/dist/ditec.js']) {
        const dest = path.join(root, name);
        fs.mkdirSync(path.dirname(dest), { recursive: true });
        fs.copyFileSync(new URL('../' + name, import.meta.url), dest);
    }
    const fixtures = path.join(root, '.build', 'portal-fixtures');
    fs.mkdirSync(fixtures, { recursive: true });
    for (const [file, contents] of Object.entries(files)) {
        const dest = path.join(fixtures, file);
        if (contents === null) fs.mkdirSync(dest);
        else fs.writeFileSync(dest, contents);
    }
    const result = spawnSync(process.execPath, [path.join(root, 'scripts', 'portal-contract.mjs'), ...options],
        { encoding: 'utf8', timeout: 15000 });
    assert.ifError(result.error);
    const output = result.stdout + result.stderr;
    assert.doesNotMatch(output, /all green/);
    return { status: result.status, output };
}

test('missing fixtures are reported as partial and fail strict runs', (t) => {
    const partial = replay(t, {});
    assert.equal(partial.status, 0, partial.output);
    assert.match(partial.output, /portal contract: partial/);
    assert.match(partial.output, /ok: pfs: signs/);
    const strict = replay(t, {}, '--require-fixtures');
    assert.equal(strict.status, 1, strict.output);
    assert.match(strict.output, /SKIP: bratislava/);
    assert.match(strict.output, /SKIP: socpoist/);
    assert.match(strict.output, /SKIP: ezaloby/);
});

const bratislava = { 'dbridge-config.js': '', 'dbridge-dCommon.min.js': '', 'dbridge-dSigXadesBp.min.js': '' };
const rpvs = { 'rpvs-DBridge.min.js': '', 'rpvs-DitecSign.min.js': '' };
for (const [name, files, fixture, contents, expected] of [
    ['Bratislava syntax', bratislava, 'dbridge-config.js', 'function {', /SyntaxError/],
    ['Bratislava runtime', bratislava, 'dbridge-dCommon.min.js', 'missing.prototype', /ReferenceError/],
    ['Bratislava read', bratislava, 'dbridge-dSigXadesBp.min.js', null, /EISDIR/],
    ['RPVS syntax', rpvs, 'rpvs-DBridge.min.js', 'function {', /SyntaxError/],
    ['RPVS unrelated error', rpvs, 'rpvs-DBridge.min.js', 'undefined.prototype', /TypeError.*prototype/],
]) {
    test(name + ' failure cannot pass a portal replay', (t) => {
        const result = replay(t, { ...files, [fixture]: contents });
        assert.equal(result.status, 1, result.output);
        assert.match(result.output, expected);
    });
}
