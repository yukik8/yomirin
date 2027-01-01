#!/usr/bin/env node
// アプリの殻で核を動かすために、入口の ES モジュールから読み込みをたどって、1つのふつうのスクリプトにまとめる(#74)。
// Mac は JavaScriptCore(JSContext)で核を動かす。JSContext には ES モジュールを読む口が無いので、作るときにまとめる
// (2026-12-15 に測って決めた: 起動 5 ms・メモリ 44 MB・隠しても時計が遅れない。見えない WKWebView は 150〜250 ms・157 MB・
// 隠すと短い setTimeout が 1 秒刻みになる)。依存は足さない。
//
// 受けるのは核と apps/shared が使う形だけ(ほかは大きな声で落とす):
//   import { a, b as c } from './x.js';   import * as ns from './x.js';   import './x.js';
//   export const|let|var|function|async function|class Name …;   export { a, b as c };
// 循環する読み込み・動的な import()・import.meta・export default は受けない。
//
// 使い方: node tools/apps/bundle.mjs <入口.js> <出力.js>

import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve, relative } from 'node:path';

const ROOT = resolve(dirname(new URL(import.meta.url).pathname), '../..');
const IDENT = /^[A-Za-z_$][\w$]*$/;

function fail(file, msg) {
  throw new Error(`${relative(ROOT, file)}: ${msg}`);
}

function specifiers(file, list) {
  return list
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean)
    .map((s) => {
      const m = s.match(/^([A-Za-z_$][\w$]*)(?:\s+as\s+([A-Za-z_$][\w$]*))?$/);
      if (!m) fail(file, `読めない指定 "${s}"`);
      return [m[1], m[2] ?? m[1]];
    });
}

/** 1つのモジュールを読み、読み込みを置き換えた本文・依存・書き出しを返す。 */
function load(file) {
  let src = readFileSync(file, 'utf8');
  const deps = [];
  const exports = [];
  const dep = (spec) => {
    if (!/^\.\.?\//.test(spec) || !spec.endsWith('.js')) fail(file, `相対の .js 以外は読めない "${spec}"`);
    const target = resolve(dirname(file), spec);
    deps.push(target);
    return JSON.stringify(relative(ROOT, target));
  };
  src = src.replace(/^import\s*\{([^}]*)\}\s*from\s*'([^']+)'\s*;?/gm, (_a, list, spec) => {
    const binds = specifiers(file, list).map(([imp, local]) => (imp === local ? imp : `${imp}: ${local}`));
    return `const { ${binds.join(', ')} } = __mods[${dep(spec)}];`;
  });
  src = src.replace(/^import\s*\*\s*as\s+([A-Za-z_$][\w$]*)\s+from\s*'([^']+)'\s*;?/gm, (_a, ns, spec) => `const ${ns} = __mods[${dep(spec)}];`);
  src = src.replace(/^import\s*'([^']+)'\s*;?/gm, (_a, spec) => `void __mods[${dep(spec)}];`);
  src = src.replace(/^export\s*\{([^}]*)\}\s*;?/gm, (_a, list) => {
    for (const [local, exported] of specifiers(file, list)) exports.push([exported, local]);
    return '';
  });
  src = src.replace(/^export\s+((?:const|let|var|class|function\*?|async\s+function\*?)\s*)([A-Za-z_$][\w$]*)/gm, (_a, kw, id) => {
    exports.push([id, id]);
    return `${kw}${id}`;
  });
  const code = src.replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');
  const left = code.match(/^\s*(import|export)\b.*$/m);
  if (left) fail(file, `まとめられない書き方: ${left[0].trim()}`);
  if (/\bimport\s*\(|\bimport\.meta\b/.test(code)) fail(file, '動的な import() と import.meta は受けない');
  for (const [e, l] of exports) if (!IDENT.test(e) || !IDENT.test(l)) fail(file, `書き出しの名前 ${e}`);
  return { body: src, deps, exports };
}

export function bundle(entry) {
  const mods = new Map();
  const order = [];
  const state = new Map();
  (function visit(file, stack) {
    if (state.get(file) === 'done') return;
    if (state.get(file) === 'visiting') fail(file, `循環する読み込み: ${[...stack, file].map((f) => relative(ROOT, f)).join(' → ')}`);
    state.set(file, 'visiting');
    const m = load(file);
    mods.set(file, m);
    for (const d of m.deps) visit(d, [...stack, file]);
    state.set(file, 'done');
    order.push(file);
  })(resolve(entry), []);

  let out = `// 作ったもの(tools/apps/bundle.mjs が ${relative(ROOT, resolve(entry))} から ${order.length} 個のモジュールをまとめた)。手で直さない。\n`;
  out += `(function (global) {\n'use strict';\nconst __mods = Object.create(null);\n`;
  for (const file of order) {
    const { body, exports } = mods.get(file);
    const id = JSON.stringify(relative(ROOT, file));
    const getters = exports.map(([e, l]) => `  get ${e}() { return ${l}; },`).join('\n');
    out += `\n// ---- ${relative(ROOT, file)} ----\n__mods[${id}] = (function () {\n'use strict';\n${body}\nreturn Object.freeze({\n${getters}\n});\n})();\n`;
  }
  out += `})(globalThis);\n`;
  return { code: out, modules: order.map((f) => relative(ROOT, f)) };
}

if (process.argv[1] && resolve(process.argv[1]) === resolve(new URL(import.meta.url).pathname)) {
  const [entry, outFile] = process.argv.slice(2);
  if (!entry || !outFile) {
    console.error('使い方: node tools/apps/bundle.mjs <入口.js> <出力.js>');
    process.exit(2);
  }
  const { code, modules } = bundle(entry);
  writeFileSync(outFile, code);
  console.error(`${modules.length} 個のモジュールを ${outFile} にまとめた(${code.length} 字)`);
}
