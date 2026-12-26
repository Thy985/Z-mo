#!/usr/bin/env node
/**
 * M0 运行时 staging：把官方 @zcode/server-cli 的 linux-arm64 服务端运行时组装成手机端可随包分发的
 * release 目录，并产出资产归档与校验清单。
 *
 * 与官方 `pnpm --filter @zcode/server-cli stage` 的关系：复用同一套目录约定
 * （`<release>/runtime/{node,server-cli.js,server-core.js,node_modules}` + 根 `manifest.json`）与同一批
 * 打包算法（依赖闭包、包目录复制、组件哈希、release 树哈希），但只组装 M0 需要的服务端部分：
 * Agent bundle（`runtime/zcode.cjs`，来自 apps/zcode-cli 全量构建）不在本批范围内，因此不复制，
 * 也不声明 agent-runtime 组件。这一差异会写进 manifest 的 `m0` 字段，不伪装成完整发行包。
 *
 * 用法（在官方源码树里跑，需要该树已 pnpm install + tsup 构建 dist）：
 *   node --import tsx tool/m0_stage_runtime.mjs \
 *     --repo-root <官方仓库> --out <输出目录> --node-bin <node 22.16.0 linux-arm64 二进制>
 *
 * 产物：
 *   <out>/zcode-server-linux-arm64/             release 目录（即 APK 内解压后的内容）
 *   <out>/zmo-runtime-arm64.tgz.bin             上面的 tar.gz（Stored 资产）
 *   <out>/runtime-asset.json                    归档 sha256 / 树哈希 / releaseId 清单
 */
import { createHash } from "node:crypto";
import { createReadStream } from "node:fs";
import { access, chmod, cp, mkdir, readdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import { dirname, join, relative, resolve, sep } from "node:path";
import { spawn } from "node:child_process";
import { pathToFileURL } from "node:url";

function arg(name, fallback) {
  const index = process.argv.indexOf(`--${name}`);
  if (index < 0) {
    if (fallback === undefined) throw new Error(`missing --${name}`);
    return fallback;
  }
  const value = process.argv[index + 1];
  if (!value) throw new Error(`--${name} requires a value`);
  return value;
}

const repoRoot = resolve(arg("repo-root"));
const outDir = resolve(arg("out"));
const target = arg("target", "linux-arm64");
const nodeBinaryPath = resolve(arg("node-bin"));
const packageRoot = join(repoRoot, "packages/zcode-server-cli");

const stageDeps = await import(
  pathToFileURL(join(packageRoot, "src/packaging/stageDependencies.ts")).href
);
const { createRuntimeManifest } = await import(
  pathToFileURL(join(packageRoot, "src/runtime/manifest.ts")).href
);
const { hashPaths } = await import(
  pathToFileURL(join(packageRoot, "src/packaging/stageArchives.ts")).href
);

const log = (...args) => console.log("[m0-stage]", ...args);

/** 官方 runtime/immutableRelease.ts 的 hashReleaseTree：目录与文件按名字排序，文件带权限位。 */
async function hashReleaseTree(root) {
  const hash = createHash("sha256");
  let totalBytes = 0;
  const visit = async (relativeDirectory) => {
    const entries = await readdir(join(root, relativeDirectory), { withFileTypes: true });
    entries.sort((left, right) => (left.name < right.name ? -1 : left.name > right.name ? 1 : 0));
    for (const entry of entries) {
      const relativePath = join(relativeDirectory, entry.name);
      const normalizedPath = relativePath.split(sep).join("/");
      if (entry.isDirectory()) {
        hash.update(`directory\0${normalizedPath}\0`);
        await visit(relativePath);
        continue;
      }
      if (!entry.isFile()) throw new Error(`Unsupported release entry: ${normalizedPath}`);
      const fileStat = await stat(join(root, relativePath));
      hash.update(`file\0${normalizedPath}\0${fileStat.mode & 0o777}\0`);
      for await (const chunk of createReadStream(join(root, relativePath))) {
        hash.update(chunk);
        totalBytes += chunk.length;
      }
    }
  };
  await visit("");
  return { sha256: hash.digest("hex"), totalBytes };
}

async function sha256File(path) {
  const hash = createHash("sha256");
  for await (const chunk of createReadStream(path)) hash.update(chunk);
  return hash.digest("hex");
}

async function countFiles(root) {
  let files = 0;
  const visit = async (directory) => {
    for (const entry of await readdir(directory, { withFileTypes: true })) {
      if (entry.isDirectory()) await visit(join(directory, entry.name));
      else files += 1;
    }
  };
  await visit(root);
  return files;
}

function run(command, args, cwd) {
  return new Promise((resolvePromise, rejectPromise) => {
    const child = spawn(command, args, { cwd, stdio: ["ignore", "inherit", "inherit"] });
    child.once("error", rejectPromise);
    child.once("exit", (code) =>
      code === 0 ? resolvePromise() : rejectPromise(new Error(`${command} exited with ${code}`)),
    );
  });
}

/** 与 stageCli.ts 的 resolveWorkspacePackageDirs 一致：pnpm 未链接的 workspace 包按目录名兜底。 */
async function resolveWorkspacePackageDirs() {
  const map = new Map();
  for (const root of [join(repoRoot, "apps/zcode-cli/packages"), join(repoRoot, "packages")]) {
    try {
      await access(root);
    } catch {
      continue;
    }
    for (const entry of await readdir(root, { withFileTypes: true })) {
      if (!entry.isDirectory()) continue;
      const packageJsonPath = join(root, entry.name, "package.json");
      try {
        const packageJson = JSON.parse(await readFile(packageJsonPath, "utf8"));
        if (packageJson.name) map.set(packageJson.name, join(root, entry.name));
      } catch {
        // 非 package 目录不影响 staging。
      }
    }
  }
  return map;
}

const releaseName = `zcode-server-${target}`;
const releaseDir = join(outDir, releaseName);
const runtimeDir = join(releaseDir, "runtime");
const appVersion = JSON.parse(await readFile(join(repoRoot, "package.json"), "utf8")).version;

await rm(releaseDir, { force: true, recursive: true });
await mkdir(join(releaseDir, "bin"), { recursive: true });
await mkdir(runtimeDir, { recursive: true });

// ---- 入口 bundle ----
const bundleSources = [];
for (const entryName of ["server-cli.js", "server-core.js"]) {
  const contents = await readFile(join(packageRoot, "dist", entryName), "utf8");
  bundleSources.push(contents);
  await writeFile(join(runtimeDir, entryName), contents, "utf8");
}
await writeFile(
  join(runtimeDir, "package.json"),
  `${JSON.stringify({ name: releaseName, private: true, type: "module", zcodeCredentialFormat: 2 }, null, 2)}\n`,
  "utf8",
);
log("entrypoints staged");

// ---- 许可声明（与官方发行包同源，缺失即失败）----
const { readThirdPartyNotices, readNodeNotices } = await import(
  pathToFileURL(join(repoRoot, "scripts/third-party-notices.mjs")).href
);
const nodeVersion = "22.16.0";
const [thirdParty, nodeNotice] = await Promise.all([
  readThirdPartyNotices(repoRoot),
  readNodeNotices(nodeVersion, repoRoot),
]);
await writeFile(join(runtimeDir, "THIRD-PARTY-NOTICES.md"), thirdParty);
await writeFile(join(runtimeDir, "LICENSE.node.txt"), nodeNotice.bytes);
await writeFile(join(runtimeDir, "NODE-SOURCES.json"), `${JSON.stringify(nodeNotice.source, null, 2)}\n`);

// ---- 目标平台 Node 二进制 ----
await cp(nodeBinaryPath, join(runtimeDir, "node"));
await chmod(join(runtimeDir, "node"), 0o755);
log(`node staged: ${(await stat(join(runtimeDir, "node"))).size} bytes`);

// ---- 生产依赖闭包：以 bundle 裸导入为事实源 ----
const referencedPackages = new Set();
for (const source of bundleSources) {
  for (const name of stageDeps.collectBareModuleSpecifiers(source)) referencedPackages.add(name);
}
const closure = new Map(
  [
    ...(await stageDeps.resolveProductionPackageClosure(
      [...referencedPackages],
      join(repoRoot, "node_modules"),
      await resolveWorkspacePackageDirs(),
    )),
  ].filter(([packageName]) => stageDeps.isTargetSpecificPackage(packageName, target)),
);
const nodeModulesTargetDir = join(runtimeDir, "node_modules");
for (const [packageName, packageDir] of [...closure].sort(([left], [right]) =>
  left < right ? -1 : 1,
)) {
  const targetDir = join(nodeModulesTargetDir, ...packageName.split("/"));
  await mkdir(dirname(targetDir), { recursive: true });
  if (packageName === "node-pty") {
    await stageDeps.copyPackageDir(packageDir, targetDir, (relativePath) =>
      stageDeps.isNodePtyRuntimePath(relativePath, target),
    );
  } else {
    await stageDeps.copyPackageDir(
      packageDir,
      targetDir,
      undefined,
      packageName === "ajv-formats" || packageName === "ajv-keywords",
    );
  }
}
log(`node_modules packages: ${closure.size} (${[...closure.keys()].sort().join(", ")})`);

// ---- 启动器与 manifest ----
await writeFile(
  join(releaseDir, "bin", "zcode"),
  `#!/bin/sh\n# M0 staging 生成：定位发行根后用随包 Node 启动 Server CLI。\nDIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)\nexec "$DIR/runtime/node" "$DIR/runtime/server-cli.js" "$@"\n`,
  "utf8",
);
await chmod(join(releaseDir, "bin", "zcode"), 0o755);

const components = [];
for (const component of [
  {
    id: "node-runtime",
    paths: ["runtime/node", "runtime/LICENSE.node.txt", "runtime/NODE-SOURCES.json"],
  },
  {
    id: "server-runtime",
    paths: [
      "runtime/server-cli.js",
      "runtime/server-core.js",
      "runtime/package.json",
      "runtime/node_modules",
      "runtime/THIRD-PARTY-NOTICES.md",
    ],
  },
]) {
  components.push({ ...component, ...(await hashPaths(releaseDir, component.paths)) });
}
const manifest = createRuntimeManifest(target, appVersion, { components });
manifest.entrypoints = { cli: manifest.entrypoints.cli, core: manifest.entrypoints.core };
manifest.m0 = {
  agentStaged: false,
  note: "M0 只组装服务端运行时；runtime/zcode.cjs（agent bundle）留待下一批 staging。",
};
await writeFile(
  join(releaseDir, "manifest.json"),
  `${JSON.stringify(manifest, null, 2)}\n`,
  "utf8",
);

// ---- 归档 + 校验清单 ----
const tree = await hashReleaseTree(releaseDir);
const archivePath = join(outDir, "zmo-runtime-arm64.tgz.bin");
await rm(archivePath, { force: true });
await run("tar", ["--numeric-owner", "-czf", archivePath, "-C", releaseDir, "."], outDir);
const archiveSha256 = await sha256File(archivePath);
const archiveSizeBytes = (await stat(archivePath)).size;
const releaseId = `${appVersion}-${target}-${archiveSha256.slice(0, 12)}`;

const summary = {
  version: appVersion,
  target,
  nodeVersion,
  releaseId,
  archiveSha256,
  archiveSizeBytes,
  treeSha256: tree.sha256,
  treeBytes: tree.totalBytes,
  fileCount: await countFiles(releaseDir),
  components,
  agentStaged: false,
};
await writeFile(join(outDir, "runtime-asset.json"), `${JSON.stringify(summary, null, 2)}\n`, "utf8");
log(
  `done: releaseId=${releaseId} archive=${(archiveSizeBytes / 1048576).toFixed(1)}MiB ` +
    `tree=${tree.sha256.slice(0, 16)} files=${summary.fileCount}`,
);
