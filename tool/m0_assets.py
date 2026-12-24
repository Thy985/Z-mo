#!/usr/bin/env python3
"""M0 自检 APK 素材准备：Termux proot → jniLibs，Ubuntu base + Node 22.16.0 → rootfs.tar.gz。

用法: python3 tool/m0_assets.py <cache-dir> <out-dir>
  cache-dir 需含 proot.deb / libtalloc.deb / shmem.deb / ubuntu-base-arm64.tar.gz / node.tar.xz
产物:
  <out-dir>/jniLibs/arm64-v8a/lib{proot,proot-loader,talloc,android-shmem}.so
  <out-dir>/assets/rootfs-arm64.tar.gz.bin
"""
import io
import os
import sys
import tarfile
import gzip

PROOT_MEMBER = {
    "bin/proot": "libproot.so",
    "libexec/proot/loader": "libproot-loader.so",
}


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
    assets = os.path.join(out_dir, "assets")
    os.makedirs(assets, exist_ok=True)
    # 注意：aapt2 会把 .tar.gz 资产自行解压并改名为 .tar，故用 .bin 后缀原样保留 gzip 流
    target = os.path.join(assets, "rootfs-arm64.tar.gz.bin")

    # 先把 Node 解到内存无关的临时目录，再与 ubuntu base 一起顺序写进同一个 tar.gz
    node_prefix = "node-v22.16.0-linux-arm64/"
    with tarfile.open(os.path.join(cache, "node.tar.xz"), "r:xz") as node_tar:
        node_bin = node_tar.extractfile(node_prefix + "bin/node").read()
        node_license = node_tar.extractfile(node_prefix + "LICENSE").read()

    extra = [
        ("opt/zcode/node/bin/node", node_bin, 0o755),
        ("opt/zcode/node/LICENSE", node_license, 0o644),
        ("etc/resolv.conf", b"nameserver 8.8.8.8\n", 0o644),
        ("root/.profile", b"export PATH=/opt/zcode/node/bin:$PATH\n", 0o644),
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


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    cache, out = sys.argv[1], sys.argv[2]
    jni = build_jnilibs(cache, out)
    rootfs = build_rootfs(cache, out)
    for name in sorted(os.listdir(jni)):
        print(f"{os.path.getsize(os.path.join(jni, name)):>10}  {name}")
    print(f"{os.path.getsize(rootfs):>10}  {rootfs}")


if __name__ == "__main__":
    main()
