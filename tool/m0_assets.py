#!/usr/bin/env python3
"""M0 素材准备：Termux proot → jniLibs，Ubuntu base rootfs 与官方运行时 release → APK assets。

用法: python3 tool/m0_assets.py <cache-dir> <out-dir> [--runtime-stage <dir>]
  cache-dir       需含 proot.deb / libtalloc.deb / shmem.deb / ubuntu-base-arm64.tar.gz
  out-dir         Android 资源目录（android/app/src/main），产物写到 jniLibs/ 与 assets/
  --runtime-stage tool/m0_stage_runtime.mjs 的输出目录（含 zmo-runtime-arm64.tgz.bin 与
                  runtime-asset.json）；省略时只准备 rootfs 与 jniLibs

产物:
  <out-dir>/jniLibs/arm64-v8a/lib{proot,proot-loader,talloc,android-shmem}.so
  <out-dir>/assets/rootfs-arm64.tar.gz.bin      纯 Ubuntu base（Node 随运行时 release 分发）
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


def build_rootfs(cache, out_dir):
    """纯 Ubuntu base rootfs：Node 由运行时 release 自带，rootfs 不再重复携带。"""
    assets = os.path.join(out_dir, "assets")
    os.makedirs(assets, exist_ok=True)
    # 注意：aapt2 会把 .tar.gz 资产自行解压并改名为 .tar，故用 .bin 后缀原样保留 gzip 流
    target = os.path.join(assets, ROOTFS_ASSET)

    extra = [
        ("etc/resolv.conf", b"nameserver 8.8.8.8\n", 0o644),
        ("root/.profile", b"export PATH=/usr/local/bin:/usr/bin:/bin\n", 0o644),
    ]

    with gzip.open(target, "wb", compresslevel=6) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT) as out:
            with tarfile.open(os.path.join(cache, "ubuntu-base-arm64.tar.gz"), "r:gz") as base:
                for member in base:
                    out.addfile(member, base.extractfile(member) if member.isfile() else None)
            for name, payload, mode in extra:
                info = tarfile.TarInfo(name)
                info.size = len(payload)
                info.mode = mode
                info.mtime = 1767225600
                info.uid = info.gid = 0
                info.uname = info.gname = "root"
                out.addfile(info, io.BytesIO(payload))
    return target


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def write_manifest(assets, rootfs_path, runtime_stage):
    runtime_json = os.path.join(runtime_stage, "runtime-asset.json")
    with open(runtime_json, encoding="utf-8") as fh:
        runtime = json.load(fh)
    asset_name = RUNTIME_ASSET
    asset_source = os.path.join(runtime_stage, "zmo-runtime-arm64.tgz.bin")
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
    if len(argv) != 2:
        raise SystemExit(__doc__)
    cache, out = argv
    jni = build_jnilibs(cache, out)
    rootfs = build_rootfs(cache, out)
    for name in sorted(os.listdir(jni)):
        print(f"{os.path.getsize(os.path.join(jni, name)):>10}  {name}")
    print(f"{os.path.getsize(rootfs):>10}  {rootfs}")
    if runtime_stage:
        manifest = write_manifest(os.path.join(out, "assets"), rootfs, runtime_stage)
        print(f"releaseId={manifest['releaseId']} runtime={manifest['runtime']['sizeBytes']}B "
              f"rootfs={manifest['rootfs']['sizeBytes']}B")


if __name__ == "__main__":
    main()
