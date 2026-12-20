#!/usr/bin/env python3
"""Patch CNCVerse Bridge so plugin loading does not block on DNS pre-warming.

CNCVerse's PluginLoader.preWarmPluginHosts() resolves every registered extension's
host sequentially before marking plugins loaded. AdaptiveHostDns.resolveFresh()
retries the system resolver five times per dead host (the "DoH fallback" loop
actually calls Dns.SYSTEM.lookup again), so a handful of unreachable provider
domains makes Start Server sit on "Loading plugins... / Starting..." for minutes.

This neutralises just that method in the bundled shared-desktop-*.jar: replace its
body with `return Unit`. Nothing else changes; hosts are still resolved lazily on
first use (OkHttp + AdaptiveHostDns).

Usage:
  patch-cncverse-prewarm.py [APP_ROOT_OR_JAR]

Default APP_ROOT is ~/.local/opt/cncverse-bridge. Idempotent: an already-patched
jar is left untouched.
"""
import glob
import os
import shutil
import struct
import sys
import tempfile
import zipfile

CLASS_NAME = "com/cncverse/stremiobridge/plugin/PluginLoader.class"
METHOD_NAME = "preWarmPluginHosts"


def _read_cp(data):
    """Return (utf8_by_index, class_name_by_index, fieldrefs) for a class file."""
    assert data[:4] == b"\xca\xfe\xba\xbe", "not a class file"
    count = struct.unpack_from(">H", data, 8)[0]
    pos = 10
    utf8 = {}
    classes = {}
    nat = {}
    fieldrefs = []
    i = 1
    while i < count:
        tag = data[pos]
        pos += 1
        if tag == 1:  # Utf8
            ln = struct.unpack_from(">H", data, pos)[0]
            pos += 2
            utf8[i] = data[pos:pos + ln].decode("utf-8", "replace")
            pos += ln
        elif tag in (3, 4, 9, 10, 11, 12, 17, 18):
            if tag == 7:
                pass
            if tag == 9:
                fieldrefs.append((i, struct.unpack_from(">HH", data, pos)))
            if tag == 12:
                nat[i] = struct.unpack_from(">HH", data, pos)
            if tag == 7:
                classes[i] = struct.unpack_from(">H", data, pos)[0]
            pos += 4
        elif tag in (5, 6):
            pos += 8
            i += 1
        elif tag == 7:  # Class
            classes[i] = struct.unpack_from(">H", data, pos)[0]
            pos += 2
        elif tag in (8, 16, 19, 20):
            pos += 2
        elif tag == 15:
            pos += 3
        else:
            raise ValueError(f"unsupported constant pool tag {tag} at entry {i}")
        i += 1
    return utf8, classes, nat, fieldrefs


def patch_class(data):
    utf8, classes, nat, fieldrefs = _read_cp(data)
    unit_instance = None
    for idx, (cls_i, nat_i) in fieldrefs:
        cls_name = utf8.get(classes.get(cls_i, -1))
        n = nat.get(nat_i)
        if cls_name == "kotlin/Unit" and n and utf8.get(n[0]) == "INSTANCE":
            unit_instance = idx
            break
    if unit_instance is None:
        raise ValueError("kotlin/Unit.INSTANCE Fieldref not found")

    # Same trivial code for any method: getstatic Unit.INSTANCE; areturn
    new_code = bytes([0xB2]) + struct.pack(">H", unit_instance) + bytes([0xB0])
    patched = bytearray()
    pos = 10
    cp_count = struct.unpack_from(">H", data, 8)[0]
    # Skip the constant pool by re-using the parser's limits: walk tags.
    i = 1
    while i < cp_count:
        tag = data[pos]
        pos += 1
        if tag == 1:
            ln = struct.unpack_from(">H", data, pos)[0]
            pos += 2 + ln
        elif tag in (3, 4):
            pos += 4
        elif tag in (5, 6):
            pos += 8
            i += 1
        elif tag in (7, 8, 16, 19, 20):
            pos += 2
        elif tag in (9, 10, 11, 12, 17, 18):
            pos += 4
        elif tag == 15:
            pos += 3
        else:
            raise ValueError(f"bad CP tag {tag}")
        i += 1

    # access_flags, this, super, interfaces
    patched += data[:pos]
    patched += data[pos:pos + 6]
    pos += 6
    if_count = struct.unpack_from(">H", data, pos)[0]
    patched += data[pos:pos + 2]
    pos += 2
    patched += data[pos:pos + 2 * if_count]
    pos += 2 * if_count

    # fields
    f_count = struct.unpack_from(">H", data, pos)[0]
    patched += data[pos:pos + 2]
    pos += 2
    for _ in range(f_count):
        mstart = pos
        attr_count = struct.unpack_from(">H", data, pos + 6)[0]
        pos += 8
        for _ in range(attr_count):
            alen = struct.unpack_from(">I", data, pos + 2)[0]
            pos += 6 + alen
        patched += data[mstart:pos]

    # methods
    m_count = struct.unpack_from(">H", data, pos)[0]
    patched += data[pos:pos + 2]
    pos += 2
    found = False
    changed = False
    for _ in range(m_count):
        mstart = pos
        access, name_i, desc_i, attr_count = struct.unpack_from(">HHHH", data, pos)
        pos += 8
        method_attrs = []
        for _ in range(attr_count):
            aname_i, alen = struct.unpack_from(">HI", data, pos)
            ainfo = data[pos + 6:pos + 6 + alen]
            method_attrs.append((aname_i, ainfo))
            pos += 6 + alen
        if utf8.get(name_i) == METHOD_NAME:
            found = True
            new_attrs = []
            for aname_i, ainfo in method_attrs:
                if utf8.get(aname_i) == "Code":
                    max_stack, max_locals, code_len = struct.unpack_from(">HHI", ainfo, 0)
                    code = ainfo[8:8 + code_len]
                    if code == new_code:
                        new_attrs.append((aname_i, ainfo))
                    else:
                        tail_pos = 8 + code_len
                        # drop exception table + code attributes
                        new_info = struct.pack(">HHI", 1, max_locals, len(new_code)) + new_code + struct.pack(">HH", 0, 0)
                        new_attrs.append((aname_i, new_info))
                        changed = True
                else:
                    new_attrs.append((aname_i, ainfo))
            method_attrs = new_attrs
        patched += struct.pack(">HHHH", access, name_i, desc_i, len(method_attrs))
        for aname_i, ainfo in method_attrs:
            patched += struct.pack(">HI", aname_i, len(ainfo)) + ainfo

    # class attributes
    c_attr_count = struct.unpack_from(">H", data, pos)[0]
    patched += data[pos:]
    if not found:
        raise ValueError(f"{METHOD_NAME} method not found")
    return bytes(patched), changed


def find_jars(path):
    if os.path.isdir(path):
        root = os.path.join(path, "lib", "app") if os.path.isdir(os.path.join(path, "lib", "app")) else path
        return sorted(glob.glob(os.path.join(root, "shared-desktop-*.jar")))
    return [path]


def main():
    args = sys.argv[1:] or [os.path.expanduser("~/.local/opt/cncverse-bridge")]
    any_changed = False
    for arg in args:
        for jar in find_jars(arg):
            with zipfile.ZipFile(jar) as z:
                if CLASS_NAME not in z.namelist():
                    print(f"skip (no {CLASS_NAME}): {jar}")
                    continue
                data = z.read(CLASS_NAME)
                new_data, changed = patch_class(data)
                if not changed:
                    print(f"already patched: {jar}")
                    continue
                fd, tmp_jar = tempfile.mkstemp(suffix=".jar", dir=os.path.dirname(os.path.abspath(jar)))
                os.close(fd)
                try:
                    with zipfile.ZipFile(tmp_jar, "w") as outp:
                        for item in z.infolist():
                            info = zipfile.ZipInfo(item.filename, date_time=item.date_time)
                            info.compress_type = item.compress_type
                            info.external_attr = item.external_attr
                            payload = new_data if item.filename == CLASS_NAME else z.read(item.filename)
                            outp.writestr(info, payload)
                    shutil.copymode(jar, tmp_jar)
                    os.replace(tmp_jar, jar)
                finally:
                    if os.path.exists(tmp_jar):
                        os.unlink(tmp_jar)
                print(f"patched {METHOD_NAME} -> no-op: {jar}")
                any_changed = True
    if not any_changed:
        print("nothing to patch")


if __name__ == "__main__":
    main()
