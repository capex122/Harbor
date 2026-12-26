"""A stand-in for a Suwayomi server with drawn covers and pages, for the photographs of the manga screens.
Usage: demo-manga.py <port>"""
import json, struct, sys, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TITLES = ["The Quiet Tide", "Lantern Street", "Paper Comet", "Garden of Rust", "North of Seven", "The Last Ferry",
          "Clockwork Heron", "Salt and Cinder", "Moth Kingdom", "Winter Signal", "Blue Harbor", "Small Giants"]
STATUS = ["ONGOING", "COMPLETED"]


def png(width, height, pixel):
    rows = b"".join(b"\0" + bytes(c for x in range(width) for c in pixel(x, y)) for y in range(height))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 6)) + chunk(b"IEND", b""))


def cover(n):
    a, b = (60 + n * 37 % 160, 40 + n * 71 % 150, 70 + n * 53 % 150), (20, 22, 34)
    def pixel(x, y):
        if (x - 100) ** 2 + (y - 110) ** 2 < (34 + n * 5 % 30) ** 2: return (245, 214, 160)
        t = y / 300
        return tuple(int(p * (1 - t) + q * t) for p, q in zip(a, b))
    return png(200, 300, pixel)


def page(n):
    def pixel(x, y):
        inside = 24 < x < 376 and any(top < y < top + h for top, h in ((24, 160), (204, 220), (444, 130)))
        if not inside: return (255, 255, 255)
        if x in (25, 375) or (x + y * (n % 3 + 1)) % 41 < 3: return (30, 30, 30)
        return (170 + (x + n * 40) % 60,) * 3
    return png(400, 600, pixel)


def manga(i):
    return {"id": i + 1, "title": TITLES[i], "thumbnailUrl": f"/cover/{i}.png", "author": "Harbor Demo", "sourceId": "1",
            "description": "A keeper of small lights follows one of them out to sea, and finds a town that no map remembers. " * 2}


def answer(q, v):
    chapters = [{"id": 100 + n, "name": f"Chapter {n}", "sourceOrder": n, "chapterNumber": n, "isRead": n < 3, "lastPageRead": 0} for n in range(1, 41)]
    if "sources {" in q: return {"sources": {"nodes": [{"id": "1", "name": "Demo source", "lang": "en"}]}}
    if "inLibrary" in q: return {"mangas": {"nodes": [manga(i) for i in range(4, 9)]}}
    if "fetchSourceManga" in q: return {"fetchSourceManga": {"hasNextPage": False, "mangas": [manga(i) for i in range(len(TITLES))]}}
    if "fetchManga(" in q:
        i = v["id"] - 1
        return {"fetchManga": {"manga": manga(i) | {"status": STATUS[i % 2], "genre": ["Adventure", "Mystery", "Drama", "Slice of Life"]}}}
    if "fetchChapterPages" in q: return {"fetchChapterPages": {"pages": [f"/page/{n}.png" for n in range(8)]}}
    if "chapters" in q.lower() and "patch" not in q: return {"chapters": {"nodes": chapters}, "fetchChapters": {"chapters": chapters}}
    return {"updateChapter": {"chapter": {"id": 1}}}


class Server(BaseHTTPRequestHandler):
    def send(self, kind, data):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        kind, name = self.path.strip("/").split("/")
        n = int(name.split(".")[0])
        self.send("image/png", cover(n) if kind == "cover" else page(n))
    def do_POST(self):
        r = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.send("application/json", json.dumps({"data": answer(r["query"], r.get("variables") or {})}).encode())
    def log_message(self, *_): pass


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Server).serve_forever()
