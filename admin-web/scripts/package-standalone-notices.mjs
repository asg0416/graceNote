import { createHash } from "node:crypto";
import { access, cp, mkdir, readFile, readdir, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const adminRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const buildRoot = path.join(adminRoot, ".next");
const standaloneRoot = path.join(buildRoot, "standalone");
const lockPath = path.join(adminRoot, "package-lock.json");
const collectionReportPath = path.resolve(adminRoot, "../docs/release/evidence/admin-license-notices.json");
const noticeRelativePath = "public/third-party-notices.txt";
const sharpLinuxPaths = [
  "node_modules/@img/sharp-linux-x64/lib/sharp-linux-x64-0.35.4.node",
  "node_modules/@img/sharp-libvips-linux-x64/lib/libvips-cpp.so.8.18.6",
];

async function exists(filePath) {
  try {
    await access(filePath);
    return true;
  } catch {
    return false;
  }
}

async function findServerDirectory(directory, depth = 0) {
  const entries = await readdir(directory, { withFileTypes: true });
  if (entries.some((entry) => entry.isFile() && entry.name === "server.js")) {
    return directory;
  }
  if (depth >= 4) return null;

  for (const entry of entries) {
    if (!entry.isDirectory() || entry.name === "node_modules" || entry.name === ".next") continue;
    const found = await findServerDirectory(path.join(directory, entry.name), depth + 1);
    if (found) return found;
  }
  return null;
}

async function findRuntimeFile(relativePath, serverDirectory) {
  let directory = serverDirectory;
  while (directory === standaloneRoot || directory.startsWith(`${standaloneRoot}${path.sep}`)) {
    const candidate = path.join(directory, relativePath);
    if (await exists(candidate)) {
      return path.relative(standaloneRoot, candidate).split(path.sep).join("/");
    }
    if (directory === standaloneRoot) break;
    directory = path.dirname(directory);
  }
  return null;
}

function sha256(contents) {
  return createHash("sha256").update(contents).digest("hex");
}

if (process.argv.includes("--check-host")) {
  const glibcVersion = process.report?.getReport?.().header?.glibcVersionRuntime;
  const [glibcMajor, glibcMinor] = (glibcVersion ?? "0.0").split(".").map(Number);
  const glibcCompatible = glibcMajor > 2 || (glibcMajor === 2 && glibcMinor >= 28);
  if (process.platform !== "linux" || process.arch !== "x64" || !glibcVersion || !glibcCompatible) {
    console.error("standalone 배포물은 glibc 2.28 이상인 Linux x64 호스트에서 빌드해야 합니다.");
    process.exitCode = 1;
  } else {
    console.log(JSON.stringify({ host: `${process.platform}-${process.arch}`, glibcVersion, vercelNativeBuildHost: true }));
  }
} else {
  const serverDirectory = await findServerDirectory(standaloneRoot);
  if (!serverDirectory) {
    throw new Error(`standalone server.js를 찾지 못했습니다: ${standaloneRoot}`);
  }

  const publicSource = path.join(adminRoot, "public");
  const publicDestination = path.join(serverDirectory, "public");
  const staticSource = path.join(buildRoot, "static");
  const staticDestination = path.join(serverDirectory, ".next", "static");
  const sourceNoticePath = path.join(publicSource, "third-party-notices.txt");
  const noticeSource = await readFile(sourceNoticePath);
  const noticeText = noticeSource.toString("utf8");
  const lock = await readFile(lockPath);
  const collectionReport = JSON.parse(await readFile(collectionReportPath, "utf8"));
  if (collectionReport.lock_sha256 !== sha256(lock)) {
    throw new Error("수집 증거의 잠금파일 해시가 현재 package-lock.json과 다릅니다.");
  }
  if (collectionReport.notice_output_sha256 !== sha256(noticeSource)) {
    throw new Error("공개 고지 파일이 수집 보고서의 해시와 다릅니다. 고지를 다시 생성하세요.");
  }
  if ((collectionReport.missing_notice_files ?? []).length > 0) {
    throw new Error("수집 보고서에 고지 파일 누락이 남아 있습니다.");
  }

  for (const marker of [
    "@img/sharp-linux-x64@0.35.4",
    "@img/sharp-libvips-linux-x64@1.3.3",
    "GNU LESSER GENERAL PUBLIC LICENSE",
    "GNU GENERAL PUBLIC LICENSE",
  ]) {
    if (!noticeText.includes(marker)) {
      throw new Error(`제3자 고지에 standalone 배포 필수 항목이 없습니다: ${marker}`);
    }
  }

  await cp(publicSource, publicDestination, { recursive: true, force: true });
  if (!(await exists(staticSource))) {
    throw new Error(`standalone에 복사할 Next 정적 산출물이 없습니다: ${staticSource}`);
  }
  await mkdir(path.dirname(staticDestination), { recursive: true });
  await cp(staticSource, staticDestination, { recursive: true, force: true });

  const copiedNotice = await readFile(path.join(serverDirectory, noticeRelativePath));
  if (!copiedNotice.equals(noticeSource)) {
    throw new Error("standalone 공개 고지 파일이 원본과 일치하지 않습니다.");
  }

  const targetBinaries = Object.fromEntries(await Promise.all(
    sharpLinuxPaths.map(async (relativePath) => [
      relativePath,
      await findRuntimeFile(relativePath, serverDirectory),
    ]),
  ));
  const linuxX64Build = process.platform === "linux" && process.arch === "x64";
  if (linuxX64Build && Object.values(targetBinaries).some((runtimePath) => !runtimePath)) {
    throw new Error("Linux x64 standalone에 잠금 버전 sharp/libvips 바이너리가 빠졌습니다.");
  }

  const report = {
    notice_path: `/${noticeRelativePath.replaceAll(path.sep, "/")}`,
    notice_sha256: sha256(copiedNotice),
    package_lock_sha256: sha256(lock),
    build_host: `${process.platform}-${process.arch}`,
    vercel_linux_x64_build: linuxX64Build,
    sharp_linux_x64_binaries: targetBinaries,
    copied_public: true,
    copied_next_static: true,
  };
  await writeFile(path.join(standaloneRoot, "ADMIN-DEPLOYMENT-NOTICES.json"), `${JSON.stringify(report, null, 2)}\n`);
  console.log(JSON.stringify(report));
}
