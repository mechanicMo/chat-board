import struct, sys

def varint(b, i):
    r = 0; s = 0
    while True:
        c = b[i]; i += 1
        r |= (c & 0x7f) << s; s += 7
        if c < 0x80: return r, i

def unsnappy(b):
    n, i = varint(b, 0)
    out = bytearray()
    L = len(b)
    while i < L:
        t = b[i]; i += 1
        k = t & 3
        if k == 0:
            ln = t >> 2
            if ln >= 60:
                nb = ln - 59
                ln = int.from_bytes(b[i:i+nb], 'little'); i += nb
            ln += 1
            out += b[i:i+ln]; i += ln
        else:
            if k == 1:
                ln = ((t >> 2) & 7) + 4
                off = ((t >> 5) << 8) | b[i]; i += 1
            elif k == 2:
                ln = (t >> 2) + 1
                off = b[i] | (b[i+1] << 8); i += 2
            else:
                ln = (t >> 2) + 1
                off = int.from_bytes(b[i:i+4], 'little'); i += 4
            if off >= ln:
                s = len(out) - off
                out += out[s:s+ln]
            else:
                for _ in range(ln):
                    out.append(out[-off])
    assert len(out) == n, (len(out), n)
    return bytes(out)

class V8:
    def __init__(self, b):
        self.b = b; self.i = 0; self.objs = []
    def vi(self):
        r, self.i = varint(self.b, self.i); return r
    def read_header(self):
        b = self.b
        # blink: ff <ver> [fe <trailer 13 bytes>] ff <v8 ver>
        while self.i < len(b) and b[self.i] == 0xff:
            self.i += 1; ver = self.vi()
            if self.i < len(b) and b[self.i] == 0xfe:
                self.i += 1 + 12   # trailer offset(8)+size(4)
    def value(self):
        b = self.b
        while True:
            t = b[self.i]; self.i += 1
            if t == 0: continue  # padding
            break
        c = chr(t)
        if c == 'o':
            o = {}; self.objs.append(o)
            while b[self.i] != ord('{'):
                k = self.value(); v = self.value(); o[k] = v
            self.i += 1; self.vi()
            return o
        if c == 'A':
            n = self.vi(); a = []; self.objs.append(a)
            for _ in range(n): a.append(self.value())
            while b[self.i] != ord('$'):
                k = self.value(); v = self.value()
            self.i += 1; self.vi(); self.vi()
            return a
        if c == 'a':
            n = self.vi(); a = {}; self.objs.append(a)
            while b[self.i] != ord('@'):
                k = self.value(); v = self.value(); a[k] = v
            self.i += 1; self.vi(); self.vi()
            return [a.get(j) for j in range(n)]
        if c == '"':
            n = self.vi(); s = b[self.i:self.i+n].decode('latin-1'); self.i += n; return s
        if c == 'c':
            n = self.vi(); s = b[self.i:self.i+n].decode('utf-16-le'); self.i += n; return s
        if c == 'S':
            n = self.vi(); s = b[self.i:self.i+n].decode('utf-8'); self.i += n; return s
        if c == 'I':
            z = self.vi(); return (z >> 1) ^ -(z & 1)
        if c == 'U': return self.vi()
        if c == 'N':
            v = struct.unpack_from('<d', b, self.i)[0]; self.i += 8; return v
        if c == 'D':
            v = struct.unpack_from('<d', b, self.i)[0]; self.i += 8; self.objs.append(v); return v
        if c == 'T': return True
        if c == 'F': return False
        if c == '_': return None
        if c == '0': return None
        if c == '^': return self.objs[self.vi()]
        if c == '-': return None  # hole
        if c == 'B':
            n = self.vi(); v = b[self.i:self.i+n]; self.i += n; self.objs.append(v)
            if self.i < len(b) and b[self.i] == ord('V'):
                self.i += 1; self.i += 1; self.vi(); self.vi()
                if self.i < len(b) and b[self.i] < 0x20: self.vi()
            return v
        raise ValueError('tag %r at %d' % (c, self.i-1))

def blob_value(raw):
    assert raw[0] == 0xff and raw[1] == 0x11, raw[:4].hex()
    if raw[2] == 2: raw = unsnappy(raw[3:])
    r = V8(raw); r.read_header(); return r.value()
