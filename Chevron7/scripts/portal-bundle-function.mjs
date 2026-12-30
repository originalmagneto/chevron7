// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2
//
// Prints the one top-level function of a portal's bundled application that
// contains MARKER. The new eŽaloby portal has no signer script of its own: the
// calls live in a React hook of a content-hashed bundle that changes with every
// release, so the checksum and the contract fixture cover only that hook.
//
// Minified names shift when anything else in the bundle changes, so the hook's
// names are replaced by their order of appearance. That keeps it runnable: the
// first line exports the names it takes from the rest of the bundle.
//
// Usage: node portal-bundle-function.mjs BUNDLE.js MARKER
import fs from 'node:fs';

const [file, marker] = process.argv.slice(2);
const source = fs.readFileSync(file, 'utf8');
const at = source.indexOf(marker);
if (at === -1) throw new Error(`no ${marker} in the bundle`);

// The hook is the nearest function declaration before the marker whose braces
// close after it. Strings are skipped so a brace in a message cannot end it.
function endOf(start) {
    let depth = 0;
    for (let i = source.indexOf('{', start); i < source.length; i += 1) {
        const c = source[i];
        if (c === '"' || c === "'" || c === '`') {
            for (i += 1; source[i] !== c; i += 1) if (source[i] === '\\') i += 1;
        } else if (c === '{') {
            depth += 1;
        } else if (c === '}') {
            depth -= 1;
            if (depth === 0) return i + 1;
        }
    }
    return -1;
}
let start = at;
let end = -1;
while (end <= at) {
    start = source.lastIndexOf('function ', start - 1);
    if (start === -1) throw new Error(`no function around ${marker}`);
    if (/^function [\w$]+\(\)\{/.test(source.slice(start, start + 60))) end = endOf(start);
}
const hook = source.slice(start, end);

const outside = {
    react: /\(0,([\w$]+)\.useState\)/,
    translation: /\{t:[\w$]+\}=([\w$]+)\(\)/,
    decode: /=([\w$]+)\([\w$]+\.xsd\)/,
    uuid: /contentId\|\|([\w$]+)\(\)/,
};
const external = Object.entries(outside).map(([role, pattern]) => {
    const match = hook.match(pattern);
    if (!match) throw new Error(`the hook no longer uses ${role}`);
    return [role, match[1]];
});

// Only identifiers outside strings are renamed, never property names.
const names = new Map(external.map(([role, name]) => [name, role]));
const token = /("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`)|(\.\.\.)|(\.)?([A-Za-z_$][\w$]*)(?=(:)?)/g;
const normalized = hook.replace(token, (all, string, spread, dot, name, colon, offset) => {
    if (string || spread || dot) return all;
    if (!names.has(name) && (name.length > 2 || ['if', 'in', 'of', 'do'].includes(name))) return all;
    // `{t:c}` is a property name; `a?b:c` has no single-letter branch before a colon here.
    if (colon && /[{,]/.test(hook[offset - 1])) return all;
    if (!names.has(name)) names.set(name, `v${names.size}`);
    return names.get(name);
});
process.stdout.write(`globalThis.signerHook = ({ ${external.map(([role]) => role).join(', ')} }) => {\n`
    + `${normalized}\nreturn ${names.get(hook.match(/^function ([\w$]+)/)[1])};\n};\n`);
