#!/usr/bin/env python3
"""A fake NNTP server and its fixture NZBs, for the UI tests. Standard library only.

The app talks to it exactly as to a real provider (plain TCP on 127.0.0.1, which the simulator
shares with the host), so the whole engine runs: NNTP, yEnc, CRC, assembly, post-processing. The
payloads are seeded random bytes generated at start-up, so nothing binary lives in the repo and
every run serves identical articles.

How an article behaves is encoded in its message-ID domain, so a fixture needs no config:
  @fast     served at full speed
  @slow     streamed at SLOW_BPS per connection (long enough to pause, reorder or cancel)
  @missing  430 No such article (the job finishes with missing articles)

  scripts/fake_nntp.py --port 1119 --out /tmp/swiftnzb-uitest   # prints READY <port> when up
"""
import argparse, asyncio, os, random, struct, zlib
from xml.sax.saxutils import quoteattr

SEGMENT = 384_000
LINE = 128
SLOW_BPS = 40_000          # per connection; a 384 kB article takes ~10 s, under the engine's 30 s fetch timeout


def rar4(files):
    """A stored (uncompressed) RAR 4 archive of [(path, bytes)]: enough to exercise extraction,
    including into a subfolder, without a rar binary."""
    def block(htype, flags, body):
        head = struct.pack("<BHH", htype, flags, 7 + len(body)) + body
        return struct.pack("<H", zlib.crc32(head) & 0xFFFF) + head
    dos_time = (46 << 25) | (1 << 21) | (1 << 16)          # 2026-01-01
    out = b"Rar!\x1a\x07\x00" + block(0x73, 0, struct.pack("<HI", 0, 0))
    for path, data in files:
        name = path.encode()
        out += block(0x74, 0x8000, struct.pack("<IIBIIBBHI", len(data), len(data), 3, zlib.crc32(data),
                                               dos_time, 20, 0x30, len(name), 0o100644) + name) + data
    return out + block(0x7B, 0x4000, b"")


FIXTURES = {               # name: (behaviour, [(filename, size or contents)])
    "small":   ("fast",    [("small.bin", 2_000_000)]),
    "album":   ("fast",    [("album.rar", rar4([("Album/01-track.bin", random.Random(9).randbytes(300_000)),
                                                ("Album/02-track.bin", random.Random(10).randbytes(200_000))]))]),
    "multi":   ("fast",    [("a.bin", 800_000), ("b.bin", 800_000), ("c.bin", 800_000)]),
    "slow":    ("slow",    [("slow.bin", 6_000_000)]),
    "missing": ("missing", [("missing.bin", 1_000_000)]),
    "dotdot":  ("fast",    [("dotdot.bin", 300_000)]),
}
# NZB titles (<meta type="title">), which name the download and its folder. ".." checks that a
# hostile title can't make the folder resolve to Documents itself.
TITLES = {"dotdot": ".."}


def yenc_lines(data):
    """yEnc-encode `data` into lines of at most LINE characters (plus escapes)."""
    lines, out, col = [], bytearray(), 0
    for b in data:
        c = (b + 42) & 0xFF
        # Always-critical bytes, plus tab/space at either edge and a dot at the start of a line
        # (escaping that dot means no dot-stuffing is ever needed on the wire).
        if c in (0, 10, 13, 61) or (c in (9, 32) and col in (0, LINE - 1)) or (c == 46 and col == 0):
            out.append(61)
            c = (c + 64) & 0xFF
            col += 1
        out.append(c)
        col += 1
        if col >= LINE:
            lines.append(bytes(out))
            out, col = bytearray(), 0
    if out:
        lines.append(bytes(out))
    return lines


def build(out_dir):
    """Write one NZB per fixture into out_dir and return {message-id: (behaviour, body bytes)}."""
    os.makedirs(out_dir, exist_ok=True)
    articles = {}
    for seed, (name, (behaviour, files)) in enumerate(sorted(FIXTURES.items())):
        rng = random.Random(seed)
        xml_files = []
        for fi, (filename, content) in enumerate(files):
            data = content if isinstance(content, bytes) else rng.randbytes(content)
            size = len(data)
            total = -(-size // SEGMENT)
            segments = []
            for part in range(1, total + 1):
                begin = (part - 1) * SEGMENT
                chunk = data[begin:begin + SEGMENT]
                msgid = f"{name}.{fi}.{part}@{behaviour}.swiftnzb.test"
                body = b"\r\n".join([
                    f"=ybegin part={part} total={total} line={LINE} size={size} name={filename}".encode(),
                    f"=ypart begin={begin + 1} end={begin + len(chunk)}".encode(),
                    *yenc_lines(chunk),
                    f"=yend size={len(chunk)} part={part} pcrc32={zlib.crc32(chunk):08x}".encode(),
                ]) + b"\r\n"
                articles[msgid] = (behaviour, body)
                segments.append(f'<segment bytes="{len(body)}" number="{part}">{msgid}</segment>')
            subject = quoteattr(f'[{fi + 1}/{len(files)}] - "{filename}" yEnc (1/{total})')
            xml_files.append(
                f'<file poster="test@swiftnzb.test" date="1700000000" subject={subject}>'
                f'<groups><group>alt.binaries.test</group></groups>'
                f'<segments>{"".join(segments)}</segments></file>')
        with open(os.path.join(out_dir, f"{name}.nzb"), "w") as f:
            f.write('<?xml version="1.0" encoding="UTF-8"?>\n'
                    '<nzb xmlns="http://www.newzbin.com/DTD/2003/nzb">'
                    + (f'<head><meta type="title">{TITLES[name]}</meta></head>' if name in TITLES else "")
                    + "".join(xml_files) + "</nzb>\n")
    return articles


async def session(reader, writer, articles):
    def send(line):
        writer.write(line.encode() + b"\r\n")

    send("200 SwiftNZB fake server ready")
    try:
        while line := (await reader.readline()).decode(errors="replace").strip():
            cmd, _, arg = line.partition(" ")
            cmd = cmd.upper()
            if cmd == "AUTHINFO":
                send("381 password required" if arg.upper().startswith("USER") else "281 ok")
            elif cmd == "BODY":
                article = articles.get(arg.strip("<>"))
                if article is None or article[0] == "missing":
                    send("430 no such article")
                else:
                    send(f"222 0 {arg}")
                    behaviour, body = article
                    if behaviour == "slow":
                        step = SLOW_BPS // 10
                        for i in range(0, len(body), step):
                            writer.write(body[i:i + step])
                            await writer.drain()
                            await asyncio.sleep(0.1)
                    else:
                        writer.write(body)
                    send(".")
            elif cmd == "QUIT":
                send("205 bye")
                break
            else:
                send("500 unknown command")
            await writer.drain()
    except (ConnectionError, asyncio.IncompleteReadError):
        pass
    finally:
        writer.close()


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=1119)
    ap.add_argument("--out", required=True, help="directory the fixture NZBs are written to")
    args = ap.parse_args()
    articles = build(args.out)
    server = await asyncio.start_server(lambda r, w: session(r, w, articles), "127.0.0.1", args.port)
    print(f"READY {server.sockets[0].getsockname()[1]}", flush=True)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
