#!/usr/bin/env python3
"""签名前把 Mach-O header 的 cpusubtype 补成 arm64e (0x80000002)。

lld 不支持输出 arm64e，但 Ubuntu 的 clang 21 生成的目标代码本身是真的
arm64e（obj 文件 cpusubtype=0x80000002，带 PAC 指令）。链接后 lld 把
header 降级成了 arm64，这里补回来即可。

必须在 ldid 之前执行，因为签名要覆盖 header。
"""
import struct
import sys

ARM64E = 0x80000002
CPU_TYPE_ARM64 = 0x0100000C


def patch_slice(buf, base):
    if struct.unpack('<I', buf[base:base + 4])[0] != 0xFEEDFACF:
        return False
    if struct.unpack('<I', buf[base + 4:base + 8])[0] != CPU_TYPE_ARM64:
        return False
    if struct.unpack('<I', buf[base + 8:base + 12])[0] == ARM64E:
        return False
    struct.pack_into('<I', buf, base + 8, ARM64E)
    return True


def main(path):
    data = bytearray(open(path, 'rb').read())
    if len(data) < 32:
        return
    changed = 0
    magic = struct.unpack('>I', data[:4])[0]
    if magic in (0xCAFEBABE, 0xCAFEBABF):
        for i in range(struct.unpack('>I', data[4:8])[0]):
            off = 8 + i * 20
            cputype, _, foff, _, _ = struct.unpack('>IIIII', data[off:off + 20])
            if cputype == CPU_TYPE_ARM64 and patch_slice(data, foff):
                changed += 1
    elif patch_slice(data, 0):
        changed += 1

    if changed:
        open(path, 'wb').write(data)
        print('[arm64e] patched %s (%d slice)' % (path, changed), file=sys.stderr)


if __name__ == '__main__':
    for p in sys.argv[1:]:
        try:
            main(p)
        except Exception as e:
            print('[arm64e] skip %s: %s' % (p, e), file=sys.stderr)
