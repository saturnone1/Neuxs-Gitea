// 보유 tarball 만 서빙하는 최소 npm 레지스트리.
//
// 왜 필요한가:
//   업스트림에 대고 해석하면 폐쇄망이 실제로 고를 버전과 달라진다.
//   예를 들어 vite 는 rolldown "~1.2.0" 을 요구하는데 업스트림은 오늘 1.2.3 을 준다.
//   1.2.3 은 @oxc-project/types 를 "=0.143.0" 으로 못박으므로, 보유분(0.142.0)이
//   누락으로 찍힌다. 그런데 폐쇄망 Nexus 에는 rolldown 1.2.2 밖에 없어서
//   npm 은 1.2.2 를 고르고 0.142.0 으로 잘 맞는다. 즉 오탐이다.
//
//   반대로 진짜 실패(create-vite 템플릿의 typescript ~6.0.2 인데 보유는 7.0.2)를
//   놓치지 않으려면, 폐쇄망과 "같은 재고" 를 보여주는 레지스트리에 대고 해석해야 한다.
//   이 스크립트가 그 재고를 그대로 서빙한다. Nexus 도 자격증명도 필요 없다.
//
// 사용: node 12-offline-registry.mjs <포트> <tgz폴더> [<tgz폴더> ...]
//   준비가 끝나면 stdout 에 "READY <url>" 한 줄을 찍는다.
import { createServer } from 'node:http';
import { readdirSync, readFileSync, statSync, writeFileSync, existsSync, mkdirSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { gunzipSync } from 'node:zlib';
import { createHash } from 'node:crypto';

const port = Number(process.argv[2] ?? 4873);
const dirs = process.argv.slice(3);
if (!dirs.length) { console.error('tgz 폴더를 지정할 것'); process.exit(2); }

const cacheFile = join(process.env.TEMP ?? '.', 'nexus-offline-registry-index.json');

// ---- tar 에서 package/package.json 하나만 꺼낸다 (외부 도구 없이) ----
function readPackageJson(tgzPath) {
  const buf = gunzipSync(readFileSync(tgzPath));
  let off = 0;
  while (off + 512 <= buf.length) {
    const nameRaw = buf.toString('utf8', off, off + 100).replace(/\0.*$/, '');
    if (!nameRaw) { off += 512; continue; }
    const sizeStr = buf.toString('utf8', off + 124, off + 136).replace(/\0.*$/, '').trim();
    const size = parseInt(sizeStr, 8) || 0;
    const type = buf.toString('utf8', off + 156, off + 157);
    const body = off + 512;
    // 최상위 폴더명이 package 가 아닌 tarball 도 있다 (@scope 배포 일부)
    if (type === '0' && /^[^/]+\/package\.json$/.test(nameRaw)) {
      return JSON.parse(buf.toString('utf8', body, body + size));
    }
    off = body + Math.ceil(size / 512) * 512;
  }
  throw new Error(`package.json 없음: ${tgzPath}`);
}

// ---- 색인 (파일 크기+mtime 이 같으면 캐시 재사용) ----
let cache = {};
if (existsSync(cacheFile)) {
  try { cache = JSON.parse(readFileSync(cacheFile, 'utf8')); } catch { cache = {}; }
}
const index = new Map();   // name -> Map(version -> {manifest, file, integrity})
const byFile = new Map();  // basename -> 전체경로
let parsed = 0, reused = 0, bad = 0;

for (const dir of dirs) {
  if (!existsSync(dir)) continue;
  for (const f of readdirSync(dir)) {
    if (!f.endsWith('.tgz')) continue;
    const full = join(dir, f);
    const st = statSync(full);
    const key = `${full}|${st.size}|${Math.floor(st.mtimeMs)}`;
    let rec = cache[key];
    if (rec) { reused++; } else {
      try {
        const pj = readPackageJson(full);
        const integrity = 'sha512-' + createHash('sha512').update(readFileSync(full)).digest('base64');
        rec = {
          name: pj.name, version: pj.version, integrity,
          manifest: {
            name: pj.name, version: pj.version,
            dependencies: pj.dependencies, devDependencies: undefined,
            optionalDependencies: pj.optionalDependencies,
            peerDependencies: pj.peerDependencies,
            peerDependenciesMeta: pj.peerDependenciesMeta,
            bundleDependencies: pj.bundleDependencies,
            engines: pj.engines, os: pj.os, cpu: pj.cpu, libc: pj.libc,
            bin: pj.bin, hasInstallScript: Boolean(pj.scripts?.install || pj.scripts?.postinstall),
          },
        };
        cache[key] = rec; parsed++;
      } catch (e) { bad++; continue; }
    }
    if (!index.has(rec.name)) index.set(rec.name, new Map());
    index.get(rec.name).set(rec.version, { ...rec, file: f });
    byFile.set(f, full);
  }
}
try { mkdirSync(dirname(cacheFile), { recursive: true }); writeFileSync(cacheFile, JSON.stringify(cache)); } catch { /* 캐시는 없어도 된다 */ }
console.error(`색인: 패키지 ${index.size} 개 / 파일 ${byFile.size} 개 (신규 파싱 ${parsed}, 캐시 ${reused}, 실패 ${bad})`);

// 가장 높은 버전을 latest 로 (프리릴리스는 제외)
function pickLatest(versions) {
  const cmp = (a, b) => {
    const pa = a.split(/[.+-]/).map(Number), pb = b.split(/[.+-]/).map(Number);
    for (let i = 0; i < 3; i++) { if ((pa[i] || 0) !== (pb[i] || 0)) return (pa[i] || 0) - (pb[i] || 0); }
    return a.localeCompare(b);
  };
  const stable = versions.filter((v) => !v.includes('-'));
  return (stable.length ? stable : versions).sort(cmp).pop();
}

const base = `http://127.0.0.1:${port}`;
const server = createServer((req, res) => {
  const url = decodeURIComponent(req.url.split('?')[0]);
  // tarball: /<name>/-/<파일명>
  const m = url.match(/^\/(.+)\/-\/([^/]+\.tgz)$/);
  if (m) {
    const p = byFile.get(m[2]);
    if (!p) { res.writeHead(404).end('no tarball'); return; }
    res.writeHead(200, { 'content-type': 'application/octet-stream' });
    res.end(readFileSync(p));
    return;
  }
  const name = url.replace(/^\//, '');
  const vs = index.get(name);
  if (!vs) { res.writeHead(404, { 'content-type': 'application/json' }).end('{"error":"Not found"}'); return; }
  const versions = {};
  for (const [v, rec] of vs) {
    versions[v] = {
      ...rec.manifest,
      dist: { tarball: `${base}/${name}/-/${rec.file}`, integrity: rec.integrity },
    };
  }
  const doc = {
    name, 'dist-tags': { latest: pickLatest([...vs.keys()]) },
    versions,
    // 폐쇄망 Nexus 도 시간 정보를 주지 않는 경우가 있어 비워 둔다
    time: {},
  };
  res.writeHead(200, { 'content-type': 'application/json' });
  res.end(JSON.stringify(doc));
});

server.listen(port, '127.0.0.1', () => console.log(`READY ${base}`));
process.on('SIGTERM', () => server.close());
process.on('SIGINT', () => server.close());
