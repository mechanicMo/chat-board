import os, struct, glob
from v8read import varint, unsnappy

def block_entries(blk):
    n = struct.unpack_from('<I', blk, len(blk)-4)[0]
    end = len(blk) - 4 - 4*n
    i = 0; key = b''
    while i < end:
        shared, i = varint(blk, i); non, i = varint(blk, i); vl, i = varint(blk, i)
        key = key[:shared] + blk[i:i+non]; i += non
        val = blk[i:i+vl]; i += vl
        yield key, val

def read_block(f, off, size):
    raw = f[off:off+size]; typ = f[off+size]
    return unsnappy(raw) if typ == 1 else raw

def table(path):
    f = open(path, 'rb').read()
    foot = f[-48:]
    assert foot[-8:] == bytes.fromhex('57fb808b247547db'), 'magic'
    i = 0
    _, i = varint(foot, i); _, i = varint(foot, i)
    ioff, i = varint(foot, i); isz, i = varint(foot, i)
    for _, handle in block_entries(read_block(f, ioff, isz)):
        o, j = varint(handle, 0); s, j = varint(handle, j)
        for k, v in block_entries(read_block(f, o, s)):
            seq = int.from_bytes(k[-8:], 'little')
            yield k[:-8], seq >> 8, seq & 0xff, v

def log(path):
    f = open(path, 'rb').read()
    i = 0; buf = b''
    while i + 7 <= len(f):
        left = 32768 - (i % 32768)
        if left < 7: i += left; continue
        ln, typ = struct.unpack_from('<HB', f, i+4)
        data = f[i+7:i+7+ln]; i += 7 + ln
        if typ == 0 and ln == 0: i += left - 7; continue
        if typ in (1, 2): buf = data
        else: buf += data
        if typ in (1, 4):
            seq = int.from_bytes(buf[:8], 'little'); cnt = struct.unpack_from('<I', buf, 8)[0]
            j = 12
            try:
                for n in range(cnt):
                    t = buf[j]; j += 1
                    kl, j = varint(buf, j); k = buf[j:j+kl]; j += kl
                    v = b''
                    if t == 1:
                        vl, j = varint(buf, j); v = buf[j:j+vl]; j += vl
                    yield k, seq + n, t, v
            except IndexError:
                pass

def latest(dirpath):
    best = {}
    for p in sorted(glob.glob(dirpath + '/*.ldb')) + sorted(glob.glob(dirpath + '/*.log')):
        it = table(p) if p.endswith('.ldb') else log(p)
        for k, seq, t, v in it:
            if k not in best or best[k][0] < seq: best[k] = (seq, t, v)
    return {k: v for k, (s, t, v) in best.items() if t == 1}
