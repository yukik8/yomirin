// 組んだ .app の web/ の JS が、web/ の中だけを読み込み、拡張だけのもの(Service Worker・ポップアップ・chrome の殻)を
// 読み込まないかを見る(#74・build-app.sh から呼ぶ)。読み込みの道を静的にたどるだけで、実行はしない。
import { readFileSync, existsSync, readdirSync, statSync } from 'node:fs';
import { join, dirname, resolve, relative } from 'node:path';

const web = resolve(process.argv[2]);
const files = [];
(function walk(d) {
  for (const n of readdirSync(d)) {
    const p = join(d, n);
    if (statSync(p).isDirectory()) walk(p);
    else if (p.endsWith('.js') || p.endsWith('.mjs')) files.push(p);
  }
})(web);

const bad = [];
for (const f of files) {
  const src = readFileSync(f, 'utf8').replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');
  for (const m of src.matchAll(/(?:import|export)\s[^'"]*?from\s*['"]([^'"]+)['"]|import\s*['"]([^'"]+)['"]|import\(\s*['"]([^'"]+)['"]\s*\)/g)) {
    const spec = m[1] ?? m[2] ?? m[3];
    if (!spec.startsWith('.')) continue;
    const target = resolve(dirname(f), spec.split('?')[0]);
    const rel = relative(web, target);
    if (rel.startsWith('..')) bad.push(`${relative(web, f)}: web/ の外 ${spec}`);
    else if (!existsSync(target)) bad.push(`${relative(web, f)}: 無い ${spec}`);
  }
}
// 拡張の殻は差し替わっている
for (const n of ['ports.js', 'db.js', 'build.js']) {
  const s = readFileSync(join(web, 'extension/src/shell', n), 'utf8');
  if (/chrome\./.test(s) || !s.includes('apps/shared/shell/')) bad.push(`extension/src/shell/${n}: アプリの版に替わっていない`);
}
if (bad.length) {
  console.error(bad.join('\n'));
  process.exit(1);
}
console.log(`web/: ${files.length} 個の JS の読み込みは web/ の中で閉じている`);
