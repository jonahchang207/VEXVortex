// VM ↔ web numerical parity for predictions.
//
//   node test/web/parity_check.mjs
//
// Runs test/web/parity_main.dart twice — on the Dart VM and compiled by
// dart2js (the compiler `flutter build web` uses) then executed in Node's V8 —
// and requires every TrueSkill rating, OPR, EPA, win probability and projected
// rank to agree (|Δ| ≤ 1e-12) for the baseline net, a fixed non-trivial probe
// net and whatever MatchNet.active() is right now. Because the comparison is
// relative, it stays valid when trained weights change in lib/utils/nn.dart.
//
// Needs `dart` (bundled with Flutter) on PATH or at
// %LOCALAPPDATA%\flutter\bin. Not a `*.test.mjs` file on purpose: the proxy
// unit tests (`node --test "test/web/*.test.mjs"`) must not depend on a Dart
// SDK.
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const entry = join('test', 'web', 'parity_main.dart');
const outDir = join(root, 'build', 'parity');
mkdirSync(outDir, { recursive: true });

const candidates = [
  process.env.LOCALAPPDATA && join(process.env.LOCALAPPDATA, 'flutter', 'bin', 'dart.bat'),
  'dart',
].filter(Boolean);
const dart = candidates.find((c) => c === 'dart' || existsSync(c));
// dart.bat needs cmd.exe on Windows; the arguments are fixed literals.
const run = (args) =>
  process.platform === 'win32'
    ? execFileSync('cmd.exe', ['/d', '/c', dart, ...args], { cwd: root, encoding: 'utf8', maxBuffer: 64 << 20 })
    : execFileSync(dart, args, { cwd: root, encoding: 'utf8', maxBuffer: 64 << 20 });

function parse(text) {
  const rows = new Map();
  for (const line of text.split(/\r?\n/)) {
    const parts = line.trim().split(' ');
    if (parts.length !== 4) continue;
    rows.set(parts.slice(0, 3).join(' '), Number(parts[3]));
  }
  return rows;
}

// 1. Dart VM.
const vmRows = parse(run(['run', entry]));

// 2. dart2js → V8.
const js = join(outDir, 'parity.js');
run(['compile', 'js', '-O2', '-o', js, entry]);
let printed = '';
const context = vm.createContext({
  console: { log: (s) => { printed += s + '\n'; }, error: () => {}, warn: () => {} },
});
context.self = context;
context.globalThis = context;
vm.runInContext(readFileSync(js, 'utf8'), context);
const jsRows = parse(printed);

// 3. Compare.
let worst = 0;
const failures = [];
if (vmRows.size === 0) failures.push('VM produced no rows');
if (vmRows.size !== jsRows.size) failures.push(`row count VM ${vmRows.size} vs JS ${jsRows.size}`);
for (const [key, v] of vmRows) {
  const w = jsRows.get(key);
  if (w === undefined || !Number.isFinite(w) || !Number.isFinite(v)) {
    failures.push(`${key}: VM ${v} vs JS ${w}`);
    continue;
  }
  const d = Math.abs(v - w);
  worst = Math.max(worst, d);
  if (d > 1e-12) failures.push(`${key}: VM ${v} vs JS ${w} (Δ ${d})`);
}
const bitExact = [...vmRows].filter(([k, v]) => jsRows.get(k) === v).length;
console.log(`parity: ${vmRows.size} values per target (baseline + probe + active nets); ` +
  `${bitExact} bit-identical; max |VM − JS| = ${worst}`);
if (failures.length) {
  console.error('PARITY FAILED:\n' + failures.slice(0, 20).join('\n'));
  process.exit(1);
}
console.log('PARITY OK');
