#!/usr/bin/env python3
"""M0 素材准备：Termux proot → jniLibs，Ubuntu base rootfs 与官方运行时 release → APK assets。

用法: python3 tool/m0_assets.py <cache-dir> <out-dir> [--runtime-stage <dir>] [--userland <dir>]
  cache-dir       需含 proot.deb / libtalloc.deb / shmem.deb / ubuntu-base-arm64.tar.gz
  out-dir         Android 资源目录（android/app/src/main），产物写到 jniLibs/ 与 assets/
  --runtime-stage tool/m0_stage_runtime.mjs 的输出目录（含 zmo-runtime-arm64.tgz.bin 与
                  runtime-asset.json）；省略时只准备 rootfs 与 jniLibs
  --userland      bash/coreutils 等 noble arm64 deb 目录（缺省 <cache-dir>/userland）；
                  只补 rootfs 里缺失的 /bin、/usr/bin、/lib、/usr/lib 成员，已有路径跳过

产物:
  <out-dir>/jniLibs/arm64-v8a/lib{proot,proot-loader,talloc,android-shmem}.so
  <out-dir>/assets/rootfs-arm64.tar.gz.bin      Ubuntu base + 最小 userland（Node 随运行时 release 分发）
  <out-dir>/assets/zmo-runtime-arm64.tgz.bin    官方 server-cli linux-arm64 release 归档
  <out-dir>/assets/zmo-assets.json              三层校验清单（归档 sha256 / releaseId / 树哈希）
"""
import hashlib
import io
import json
import os
import shutil
import sys
import tarfile
import gzip

PROOT_MEMBER = {
    "bin/proot": "libproot.so",
    "libexec/proot/loader": "libproot-loader.so",
}

ROOTFS_ASSET = "rootfs-arm64.tar.gz.bin"
RUNTIME_ASSET = "zmo-runtime-arm64.tgz.bin"
MANIFEST_ASSET = "zmo-assets.json"

# Agent 的 Bash/Read 工具要在 guest 里跑通，至少要这些可执行文件；缺任何一个直接构建失败。
USERLAND_PREFIXES = ("usr/bin/", "usr/sbin/", "bin/", "sbin/", "usr/lib/", "lib/")
USERLAND_REQUIRED = (
    "usr/bin/bash",
    "usr/bin/sh",
    "usr/bin/env",
    "usr/bin/ls",
    "usr/bin/cat",
    "usr/bin/echo",
    "usr/bin/sed",
    "usr/bin/grep",
    "usr/bin/find",
    "usr/bin/tar",
    "usr/bin/mkdir",
    "usr/bin/rm",
    "usr/bin/cp",
    "usr/bin/mv",
    "usr/bin/ln",
    "usr/bin/chmod",
    "usr/bin/date",
    "usr/bin/sleep",
)


def ar_members(path):
    """极简 ar 解析：返回 {成员名: bytes}。"""
    with open(path, "rb") as fh:
        assert fh.read(8) == b"!<arch>\n", "not an ar archive"
        while True:
            header = fh.read(60)
            if len(header) < 60:
                return
            name = header[:16].decode().strip().rstrip("/")
            size = int(header[48:58].decode().strip())
            payload = fh.read(size)
            if size % 2:
                fh.read(1)
            yield name, payload


def deb_tar(deb_path):
    parts = dict(ar_members(deb_path))
    for name in ("data.tar.xz", "data.tar.zst", "data.tar.gz"):
        if name in parts:
            raw = io.BytesIO(parts[name])
            if name.endswith(".xz"):
                import lzma
                return tarfile.open(fileobj=lzma.LZMAFile(raw), mode="r:")
            if name.endswith(".zst"):
                import subprocess
                return tarfile.open(fileobj=io.BytesIO(
                    subprocess.run(["zstd", "-d", "-c"], input=parts[name], capture_output=True, check=True).stdout), mode="r:")
            return tarfile.open(fileobj=gzip.GzipFile(fileobj=raw), mode="r:")
    raise SystemExit(f"{deb_path}: no data.tar.* member")


def extract_deb(deb_path, wanted, out_dir):
    """按 Termux 前缀内的相对路径取出文件。"""
    prefix = "data/data/com.termux/files/usr/"
    got = {}
    with deb_tar(deb_path) as tar:
        for member in tar:
            rel = member.name.lstrip("./")
            if not rel.startswith(prefix) or not member.isfile():
                continue
            inner = rel[len(prefix):]
            if inner in wanted:
                got[inner] = tar.extractfile(member).read()
    for inner, dest in wanted.items():
        if inner not in got:
            raise SystemExit(f"{deb_path}: missing {inner}")
        path = os.path.join(out_dir, dest)
        with open(path, "wb") as fh:
            fh.write(got[inner])
        os.chmod(path, 0o755)


def patch_dynstr(path, old, new):
    """把 .dynstr 里的旧串原位替换为更短的新串（补 NUL），APK 只能带 lib*.so。"""
    assert len(new) < len(old), "replacement must be shorter"
    with open(path, "rb") as fh:
        data = fh.read()
    needle = old.encode() + b"\x00"
    count = data.count(needle)
    if count == 0:
        raise SystemExit(f"{path}: {old} not found")
    data = data.replace(needle, new.encode() + b"\x00" * (len(needle) - len(new)))
    with open(path, "wb") as fh:
        fh.write(data)
    return count


def build_jnilibs(cache, out_dir):
    jni = os.path.join(out_dir, "jniLibs", "arm64-v8a")
    os.makedirs(jni, exist_ok=True)
    extract_deb(os.path.join(cache, "proot.deb"), PROOT_MEMBER, jni)
    extract_deb(os.path.join(cache, "libtalloc.deb"), {"lib/libtalloc.so.2.6.0": "libtalloc.so"}, jni)
    extract_deb(os.path.join(cache, "shmem.deb"), {"lib/libandroid-shmem.so": "libandroid-shmem.so"}, jni)
    # Termux 的 SONAME 是 libtalloc.so.2，而 APK 内只能叫 libtalloc.so
    print("patch libproot.so:", patch_dynstr(os.path.join(jni, "libproot.so"), "libtalloc.so.2", "libtalloc.so"))
    print("patch libtalloc.so:", patch_dynstr(os.path.join(jni, "libtalloc.so"), "libtalloc.so.2", "libtalloc.so"))
    return jni


def userland_debs(userland):
    if not userland or not os.path.isdir(userland):
        return []
    return sorted(os.path.join(userland, name) for name in os.listdir(userland) if name.endswith(".deb"))


def overlay_userland(out, userland, written):
    """把 deb 里 rootfs 缺失的 userland 成员补进归档，返回 (新增路径列表, 新增字节数)。

    Ubuntu base 自带 Essential 包（bash/coreutils/grep/sed/findutils/tar），所以这里按
    “缺什么补什么”合并：已存在的路径一律跳过，避免同一份二进制在归档里出现两次、白白撑大 rootfs。
    符号链接与硬链接原样保留（Kotlin 侧解包会重放 symlink / 按源文件复制硬链接）。
    """
    added, total = [], 0
    for deb in userland_debs(userland):
        with deb_tar(deb) as tar:
            for member in tar:
                rel = member.name.removeprefix("./").rstrip("/")
                if not rel.startswith(USERLAND_PREFIXES):
                    continue
                if member.isdir():
                    written.add(rel)
                    continue
                if rel in written:
                    continue
                info = tarfile.TarInfo(rel)
                info.mtime = 1767225600
                info.uid = info.gid = 0
                info.uname = info.gname = "root"
                if member.issym():
                    info.type = tarfile.SYMTYPE
                    info.linkname = member.linkname
                    info.mode = 0o777
                    out.addfile(info)
                    added.append(f"{rel} -> {member.linkname}")
                elif member.islnk():
                    info.type = tarfile.LNKTYPE
                    info.linkname = member.linkname.removeprefix("./")
                    info.mode = member.mode
                    out.addfile(info)
                    added.append(f"{rel} => {info.linkname}")
                elif member.isfile():
                    info.size = member.size
                    info.mode = member.mode
                    out.addfile(info, tar.extractfile(member))
                    total += member.size
                    added.append(rel)
                else:
                    continue
                written.add(rel)
    return added, total


def build_rootfs(cache, out_dir, userland=None):
    """Ubuntu base rootfs：Node 由运行时 release 自带，再按需叠加最小 userland（bash/coreutils 等）。"""
    assets = os.path.join(out_dir, "assets")
    os.makedirs(assets, exist_ok=True)
    # 注意：aapt2 会把 .tar.gz 资产自行解压并改名为 .tar，故用 .bin 后缀原样保留 gzip 流
    target = os.path.join(assets, ROOTFS_ASSET)

    extra = [
        ("etc/resolv.conf", b"nameserver 8.8.8.8\n", 0o644),
        ("root/.profile", b"export PATH=/usr/local/bin:/usr/bin:/bin\n", 0o644),
    ]

    written = set()
    with gzip.open(target, "wb", compresslevel=6) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT) as out:
            with tarfile.open(os.path.join(cache, "ubuntu-base-arm64.tar.gz"), "r:gz") as base:
                for member in base:
                    out.addfile(member, base.extractfile(member) if member.isfile() else None)
                    written.add(member.name.removeprefix("./").rstrip("/"))
            for name, payload, mode in extra:
                info = tarfile.TarInfo(name)
                info.size = len(payload)
                info.mode = mode
                info.mtime = 1767225600
                info.uid = info.gid = 0
                info.uname = info.gname = "root"
                out.addfile(info, io.BytesIO(payload))
                written.add(name)
            if not userland_debs(userland):
                print("userland: 未找到 deb 目录，直接使用 Ubuntu base（base 自带 bash/coreutils）")
            added, total = overlay_userland(out, userland, written)
            print(
                f"userland: 补入 {len(added)} 项 / {total} 字节"
                + ("" if not added else f"，例如 {', '.join(added[:6])}")
            )
    missing = [name for name in USERLAND_REQUIRED if name not in written]
    if missing:
        raise SystemExit(f"rootfs 缺少必需可执行文件: {', '.join(missing)}")
    return target



def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_builtin_provider(archive_path, runtime):
    """归档里必须带 CLI 内置 provider 配置，且与 staging 记录的源文件 sha256 一致。"""
    meta = runtime.get("builtinProviderConfig")
    if not meta or not meta.get("path") or not meta.get("sha256"):
        raise SystemExit("runtime-asset.json 缺少 builtinProviderConfig（先在官方树重跑 staging）")
    rel = meta["path"]
    with tarfile.open(archive_path, "r:gz") as tar:
        names = {f"./{rel}", rel}
        try:
            member = next(m for m in tar.getmembers() if m.name in names)
        except StopIteration:
            raise SystemExit(f"运行时归档缺少 {rel}（CLI 登录会报无法定位内置 provider 配置）") from None
        if member.size != meta.get("sizeBytes"):
            raise SystemExit(f"{rel} 大小不一致: {member.size} != {meta.get('sizeBytes')}")
        digest = hashlib.sha256()
        handle = tar.extractfile(member)
        if handle is None:
            raise SystemExit(f"{rel} 不是普通文件")
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    if digest.hexdigest() != meta["sha256"]:
        raise SystemExit(f"{rel} sha256 不一致: {digest.hexdigest()} != {meta['sha256']}")


def write_manifest(assets, rootfs_path, runtime_stage):
    runtime_json = os.path.join(runtime_stage, "runtime-asset.json")
    with open(runtime_json, encoding="utf-8") as fh:
        runtime = json.load(fh)
    asset_name = RUNTIME_ASSET
    asset_source = os.path.join(runtime_stage, "zmo-runtime-arm64.tgz.bin")
    verify_builtin_provider(asset_source, runtime)
    shutil.copyfile(asset_source, os.path.join(assets, asset_name))
    if sha256_file(os.path.join(assets, asset_name)) != runtime["archiveSha256"]:
        raise SystemExit("runtime asset copy does not match staged sha256")
    release_id = runtime["releaseId"]
    manifest = {
        "schemaVersion": 1,
        "version": runtime["version"],
        "target": runtime["target"],
        "nodeVersion": runtime["nodeVersion"],
        "releaseId": release_id,
        "agentStaged": bool(runtime.get("agentStaged", False)),
        "runtime": {
            "asset": asset_name,
            "sha256": runtime["archiveSha256"],
            "sizeBytes": runtime["archiveSizeBytes"],
            "treeSha256": runtime["treeSha256"],
            "treeBytes": runtime["treeBytes"],
            "fileCount": runtime["fileCount"],
        },
        "rootfs": {
            "asset": ROOTFS_ASSET,
            "sha256": sha256_file(rootfs_path),
            "sizeBytes": os.path.getsize(rootfs_path),
        },
    }
    target = os.path.join(assets, MANIFEST_ASSET)
    with open(target, "w", encoding="utf-8") as fh:
        json.dump(manifest, fh, indent=2, ensure_ascii=False)
        fh.write("\n")
    return manifest


def main():
    argv = sys.argv[1:]
    runtime_stage = None
    if "--runtime-stage" in argv:
        index = argv.index("--runtime-stage")
        runtime_stage = argv[index + 1]
        del argv[index:index + 2]
    userland = None
    if "--userland" in argv:
        index = argv.index("--userland")
        userland = argv[index + 1]
        del argv[index:index + 2]
    if len(argv) != 2:
        raise SystemExit(__doc__)
    cache, out = argv
    jni = build_jnilibs(cache, out)
    rootfs = build_rootfs(cache, out, userland or os.path.join(cache, "userland"))
    for name in sorted(os.listdir(jni)):
        print(f"{os.path.getsize(os.path.join(jni, name)):>10}  {name}")
    print(f"{os.path.getsize(rootfs):>10}  {rootfs}")
    if runtime_stage:
        manifest = write_manifest(os.path.join(out, "assets"), rootfs, runtime_stage)
        print(f"releaseId={manifest['releaseId']} runtime={manifest['runtime']['sizeBytes']}B "
              f"rootfs={manifest['rootfs']['sizeBytes']}B")


if __name__ == "__main__":
    main()
