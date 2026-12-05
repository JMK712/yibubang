import { spawn, spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { createReadStream, createWriteStream } from 'node:fs';
import { mkdir, rename, rm } from 'node:fs/promises';
import { resolve, join } from 'node:path';
import { pipeline } from 'node:stream/promises';
import { setTimeout as sleep } from 'node:timers/promises';

const repo = 'JMK712/yibubang';
const cli = process.env.GH_EXE || 'gh';
const targets = {
  'windows.yml': { artifact: 'yibubang-windows-release', platform: 'windows' },
  'android.yml': { artifact: 'yibubang-release-apk', platform: 'android' },
};

function run(bin, args) {
  const result = spawnSync(bin, args, { encoding: 'utf8', timeout: 90_000, windowsHide: true });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(result.stderr.trim() || `${bin} exited ${result.status}`);
  return result.stdout;
}
const gh = (...args) => run(cli, args);

async function hash(path) {
  const sum = createHash('sha256');
  for await (const bytes of createReadStream(path)) sum.update(bytes);
  return 'sha256:' + sum.digest('hex');
}

async function saveArchive(id, path, digest, validate) {
  // Keep the ZIP bytes intact on Windows as well; text redirection can corrupt them.
  const partial = path + '.partial-' + randomUUID();
  const child = spawn(cli, ['api', `repos/${repo}/actions/artifacts/${id}/zip`], {
    stdio: ['ignore', 'pipe', 'inherit'], windowsHide: true,
  });
  const timer = setTimeout(() => child.kill(), 120_000);
  try {
    await Promise.all([
      pipeline(child.stdout, createWriteStream(partial, { flags: 'wx' })),
      new Promise((ok, fail) => {
        child.once('error', fail);
        child.once('close', code => code === 0 ? ok() : fail(new Error(`Artifact download exited ${code}`)));
      }),
    ]);
    const actual = await hash(partial);
    if (actual !== digest) throw new Error(`Artifact ${id}: SHA-256 mismatch`);
    validate(partial);
    await rename(partial, path);
  } finally {
    clearTimeout(timer);
    if (child.exitCode === null) child.kill();
    await rm(partial, { force: true });
  }
}

const windowsArtifactName =
  /^yibubang-windows-v(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)\+(\d+)-([0-9a-f]{12})-r(\d+)$/;

function identifyArtifact(item, target, sha) {
  if (item.expired || item.workflow_run?.head_sha !== sha) return null;
  if (target.platform === 'windows') {
    const match = windowsArtifactName.exec(item.name);
    if (match) {
      const [, version, build, shortSha, attempt] = match;
      if (shortSha !== sha.slice(0, 12)) return null;
      return { item, version, build: Number(build), attempt: Number(attempt) };
    }
  }
  return item.name === target.artifact ? { item, attempt: 0 } : null;
}

function verifyWindowsBuild(path, candidate, sha) {
  if (!candidate.version) return;  // Legacy ZIPs do not contain build metadata.
  const text = run('tar', ['-xOf', path, 'yibubang-build.json']).replace(/^\uFEFF/, '');
  const info = JSON.parse(text);
  if (info.platform !== 'windows' || info.version !== candidate.version ||
      info.build !== candidate.build || info.sha !== sha) {
    throw new Error('Windows build manifest does not match the selected artifact');
  }
}

async function fetchArtifact(target, selected, out, sha) {
  const { artifacts } = JSON.parse(gh('api', `repos/${repo}/actions/runs/${selected.databaseId}/artifacts?per_page=100`));

  const candidate = artifacts.map(item => identifyArtifact(item, target, sha))
    .filter(Boolean).sort((a, b) => b.attempt - a.attempt)[0];
  const entry = candidate?.item;
  if (!entry || !/^sha256:[0-9a-f]{64}$/.test(entry.digest ?? '')) {
    throw new Error(`No verifiable ${target.artifact} in ${selected.url}`);
  }
  const filename = candidate.version ? `${entry.name}.zip` : `yibubang-${target.platform}-${entry.id}.zip`;
  const path = join(out, filename);
  const validate = file => verifyWindowsBuild(file, candidate, sha);
  const current = await hash(path).catch(error => {
    if (error.code === 'ENOENT') return null;
    throw error;
  });
  if (current !== entry.digest) await saveArchive(entry.id, path, entry.digest, validate);
  else validate(path);
  console.log(`${target.platform}: ${path}\n  ${entry.digest}  ${selected.url}`);
  if (target.platform === 'android') {
    // Extract only the requested, known filename. Do not extract arbitrary archive members.
    const folder = join(out, `android-${entry.id}`);
    await mkdir(folder, { recursive: true });
    run('tar', ['-xf', path, '-C', folder, 'app-release.apk']);
    const apk = join(folder, 'app-release.apk');
    console.log(`APK: ${apk}\n  ${await hash(apk)} (not an in-place update compatibility check)`);
  }
}

async function main() {
  const [commit, destination = 'build/dev-artifacts'] = process.argv.slice(2);
  if (!/^[a-f0-9]{40}$/i.test(commit ?? '')) throw new Error('Usage: node scripts/fetch-dev-builds.mjs <full-commit-sha> [output-directory]');
  const sha = commit.toLowerCase();
  gh('auth', 'status', '--hostname', 'github.com');
  const out = resolve(destination, sha);
  await mkdir(out, { recursive: true });
  const pending = new Map(Object.entries(targets));
  const errors = [];
  const deadline = Date.now() + 30 * 60_000;
  while (pending.size && Date.now() < deadline) {
    for (const [workflow, target] of pending) {
      const runs = JSON.parse(gh('run', 'list', '--repo', repo, '--workflow', workflow,
        '--branch', 'dev', '--commit', sha, '--event', 'push', '--limit', '20',
        '--json', 'databaseId,headSha,status,conclusion,url'));
      const selected = runs.find(item => item.headSha === sha);
      if (selected?.status !== 'completed') continue;
      pending.delete(workflow);
      try {
        if (selected.conclusion !== 'success') throw new Error(`${selected.conclusion} (${selected.url})`);
        await fetchArtifact(target, selected, out, sha);
      } catch (error) {
        errors.push(`${workflow}: ${error.message}`);
      }
    }
    if (pending.size) await sleep(15_000);
  }
  for (const workflow of pending.keys()) errors.push(`${workflow}: no completed dev push build for ${sha}`);
  if (errors.length) throw new Error(errors.join('\n'));
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });
