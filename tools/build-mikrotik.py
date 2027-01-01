#!/usr/bin/env python3
"""LobbyFence's container for RouterOS (MikroTik), as a file /container/add takes
(what "docker save" writes: one layer, made from nothing - no Linux distribution in it).

  python3 tools/build-mikrotik.py <base folder> <arm64|amd64|arm> <output .tar>

<base folder>/<arch>/ holds the static programs the container consists of besides LobbyFence:
busybox, curl, lighttpd; <base folder>/ca.pem the certificates curl checks web sites with
(mikrotik/base/README.md says what they are and how they are built).

SPDX-License-Identifier: GPL-3.0-or-later"""
import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main():
    base, arch, out = sys.argv[1:4]
    if arch not in ('arm64', 'amd64', 'arm'):
        sys.exit('arm64, amd64 or arm')
    b = os.path.join(base, arch)
    root = tempfile.mkdtemp(prefix='lf-ros-')
    try:
        for d in ('bin', 'etc/ssl', 'root', 'tmp', 'proc', 'sys', 'dev', 'data', 'run', 'var', 'lobbyfence'):
            os.makedirs(os.path.join(root, d))
        for p in ('busybox', 'curl', 'lighttpd'):
            shutil.copy(os.path.join(b, p), os.path.join(root, 'bin', p))
        # (which small programs BusyBox has: asked for on this machine, or read out of the one for it)
        host = os.path.join(base, 'amd64', 'busybox')
        for a in subprocess.run([host, '--list'], capture_output=True, text=True, check=True).stdout.split():
            if a != 'busybox':
                os.symlink('busybox', os.path.join(root, 'bin', a))
        os.symlink('/lobbyfence/lobbyfence', os.path.join(root, 'bin', 'lobbyfence'))
        os.symlink('/lobbyfence/bin/lf-ros', os.path.join(root, 'bin', 'lf-ros'))
        shutil.copy(os.path.join(base, 'ca.pem'), os.path.join(root, 'etc/ssl/ca.pem'))
        for n, t in (('passwd', 'root:x:0:0:root:/root:/bin/sh\n'), ('group', 'root:x:0:\n'), ('hosts', '127.0.0.1 localhost\n'), ('resolv.conf', '')):
            with open(os.path.join(root, 'etc', n), 'w') as f:
                f.write(t)
        env = dict(os.environ, LF_ROOT=root, LF_ARCH=arch, LF_PAGE_VERSION=os.environ.get('SOURCE_DATE_EPOCH', '1'))
        r = subprocess.run(['sh', os.path.join(HERE, 'mikrotik/install.sh')], env=env, capture_output=True, text=True)
        if r.returncode:
            sys.exit(r.stdout + r.stderr)
        # one layer, the same bytes for the same files
        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode='w', format=tarfile.GNU_FORMAT) as t:
            for dp, dn, fn in os.walk(root):
                dn.sort()
                for n in sorted(fn + [d for d in dn if os.path.islink(os.path.join(dp, d))]) + [d for d in dn if not os.path.islink(os.path.join(dp, d))]:
                    p = os.path.join(dp, n)
                    i = t.gettarinfo(p, os.path.relpath(p, root))
                    i.uid = i.gid = 0
                    i.uname = i.gname = 'root'
                    i.mtime = 0
                    if i.isreg():
                        i.mode = 0o755 if i.mode & 0o100 else 0o644
                        with open(p, 'rb') as f:
                            t.addfile(i, f)
                    else:
                        i.mode = 0o1777 if i.name == 'tmp' else 0o755
                        t.addfile(i)
        layer = buf.getvalue()
        diff = hashlib.sha256(layer).hexdigest()
        ver = subprocess.run(['sh', os.path.join(root, 'lobbyfence/bin/lobbyfence-main'), 'version'], capture_output=True, text=True).stdout.strip()
        cfg = {'architecture': 'arm' if arch == 'arm' else arch, 'os': 'linux', 'created': '1970-01-01T00:00:00Z',
               'config': {'Env': ['PATH=/lobbyfence/bin:/bin', 'HOME=/root'], 'Entrypoint': ['/lobbyfence/init'], 'WorkingDir': '/root', 'StopSignal': 'SIGTERM',
                          'Labels': {'org.opencontainers.image.title': 'LobbyFence', 'org.opencontainers.image.version': ver}},
               'rootfs': {'type': 'layers', 'diff_ids': ['sha256:' + diff]}, 'history': [{'created': '1970-01-01T00:00:00Z', 'created_by': 'LobbyFence ' + ver}]}
        if arch == 'arm':
            cfg['variant'] = 'v5'
        c = json.dumps(cfg, separators=(',', ':')).encode()
        cn = hashlib.sha256(c).hexdigest() + '.json'
        tag = 'lobbyfence:' + ver.replace(' Test ', '-test')
        man = json.dumps([{'Config': cn, 'RepoTags': [tag], 'Layers': [diff + '/layer.tar']}], separators=(',', ':')).encode()
        with tarfile.open(out, 'w', format=tarfile.GNU_FORMAT) as t:
            def put(name, data):
                i = tarfile.TarInfo(name)
                i.size, i.mode = len(data), 0o644
                t.addfile(i, io.BytesIO(data))
            d = tarfile.TarInfo(diff)
            d.type, d.mode = tarfile.DIRTYPE, 0o755
            t.addfile(d)
            put(diff + '/VERSION', b'1.0')
            put(diff + '/json', json.dumps({'id': diff, 'created': '1970-01-01T00:00:00Z', 'os': 'linux', 'architecture': cfg['architecture'], 'config': cfg['config']}, separators=(',', ':')).encode())
            put(diff + '/layer.tar', layer)
            put(cn, c)
            put('manifest.json', man)
            put('repositories', json.dumps({'lobbyfence': {tag.split(':')[1]: diff}}).encode())
        print('%s: LobbyFence %s for %s, %d KB (%d KB unpacked)' % (out, ver, arch, os.path.getsize(out) // 1024, len(layer) // 1024))
        if len(sys.argv) > 4:
            shutil.copytree(root, sys.argv[4], symlinks=True)
    finally:
        shutil.rmtree(root)


main()
