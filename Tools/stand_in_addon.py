#!/usr/bin/env python3
"""A stand-in stream addon for checking Lander without a real one.

It answers the addon protocol for any film or episode with sources that all play one file you
serve yourself (several qualities, each its own binge group, plus one torrent that Lander must
leave out), and one subtitle. It lists no catalogues: use a metadata addon such as Cinemeta for
those.

    python3 Tools/stand_in_addon.py --video http://127.0.0.1:8791/test.mkv --port 8792

Options:
    --agent / --referer   ask the player to send these headers (Lander then passes the file
                          through instead of redirecting)
    --delay SECONDS       answer source requests this much later (a slow addon)
    --fail                answer source requests with an error (an addon that is down)
    --id / --name         run a second copy as a different addon
    --debrid-library      look like a debrid "library" addon (AIOStreams with TorBox): sources by
                          IMDb id, plus a catalogue of its own items whose ids only it knows,
                          with meta for those ids only
    --meta-delay SECONDS  also answer meta requests (a made-up title for any IMDb id), this much
                          later (a slow metadata addon)
    --subtitle-url URL    offer this subtitle address instead of its own (for checking what
                          Lander refuses to fetch)
    --serve-file PATH     also serve this file at /file/<its name>, with byte ranges, so the
                          sources can live on the addon's own address and port (an addon at a
                          home address may only be fetched from by Lander there)
It also answers /redirect?to=<address> with a redirect, and /big with 6 MB of text, and prints
the Host header of each /file request.
"""
import argparse
import json
import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlparse, parse_qs

QUALITIES = [
    # (label, release text, size, group)
    ("4K DV", "Test.Film.2160p.BluRay.REMUX.DV.HDR10.HEVC.TrueHD.Atmos.7.1", "62.5 GB", "4k-remux"),
    ("4K HDR", "Test.Film.2160p.WEB-DL.HDR10.HEVC.DDP5.1.Atmos", "18.2 GB", "4k-web"),
    ("1080p", "Test.Film.1080p.BluRay.x264.DTS-HD.MA.5.1", "14.1 GB", "1080-bluray"),
    ("720p", "Test.Film.720p.WEB.H264.AAC.2.0", "1.4 GB", "720-web"),
]


def main():
    p = argparse.ArgumentParser(description="A stand-in stream addon for checking Lander.")
    p.add_argument("--video", required=True)
    p.add_argument("--port", type=int, default=8792)
    p.add_argument("--bind", default="127.0.0.1")
    p.add_argument("--agent", default="")
    p.add_argument("--referer", default="")
    p.add_argument("--delay", type=float, default=0)
    p.add_argument("--fail", action="store_true")
    p.add_argument("--id", default="lander.stand-in")
    p.add_argument("--name", default="Stand-in sources")
    p.add_argument("--subtitle-url", default="")
    p.add_argument("--serve-file", default="")
    p.add_argument("--meta-delay", type=float, default=-1)
    p.add_argument("--debrid-library", action="store_true")
    args = p.parse_args()

    headers = {}
    if args.agent:
        headers["User-Agent"] = args.agent
    if args.referer:
        headers["Referer"] = args.referer

    resources = ["stream", "subtitles"] + (["meta"] if args.meta_delay >= 0 else [])
    manifest = {
        "id": args.id, "version": "1.0.0", "name": args.name,
        "description": "Test sources that all play one file. For checking only.",
        "resources": resources, "types": ["movie", "series"], "idPrefixes": ["tt"], "catalogs": [],
    }
    LIB = "aiostreams::library.torbox"
    if args.debrid_library:
        manifest["idPrefixes"] = ["tt", "imdb", "tmdb", "tvdb", "kitsu", "mal"]
        manifest["resources"] = [
            {"name": "stream", "types": ["movie", "series"], "idPrefixes": ["tt", "imdb", "tmdb", "tvdb", "kitsu", "mal"]},
            {"name": "catalog", "types": ["movie"]},
            {"name": "meta", "types": ["movie", "series"], "idPrefixes": [LIB]},
            "subtitles",
        ]
        manifest["catalogs"] = [{"type": "movie", "id": LIB, "name": "TorBox · library", "extra": [{"name": "skip"}]}]

    def source(label, release, size, group):
        hints = {"filename": release + ".mkv", "bingeGroup": f"{args.id}|{group}"}
        if headers:
            hints["proxyHeaders"] = {"request": headers}
        return {"name": f"[RD+] {label}\n{args.name}", "description": f"{release}\n{size}",
                "url": f"{args.video}?release={group}", "behaviorHints": hints}

    class Handler(BaseHTTPRequestHandler):
        def answer(self, body, status=200):
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            path = unquote(self.path.split("?")[0])
            if path == "/manifest.json":
                return self.answer(manifest)
            if args.debrid_library and path.startswith("/catalog/movie/" + LIB):
                return self.answer({"metas": [{"id": f"{LIB}:item{n}", "type": "movie", "name": f"My download {n}",
                                               "poster": "https://images.metahub.space/poster/small/tt0133093/img"} for n in range(1, 4)]})
            if args.debrid_library and path.startswith("/meta/") and LIB in path:
                ident = path[len("/meta/movie/"):].removesuffix(".json")
                return self.answer({"meta": {"id": ident, "type": "movie", "name": "My download " + ident[-1], "description": "A file in the debrid library."}})
            if path.startswith("/meta/") and args.meta_delay >= 0:
                time.sleep(args.meta_delay)
                kind, ident = path[len("/meta/"):].removesuffix(".json").split("/", 1)
                meta = {"id": ident, "type": kind, "name": f"Stand-in title {ident}", "releaseInfo": "1999"}
                if kind == "series":
                    meta["videos"] = [{"id": f"{ident}:1:{e}", "title": f"Episode {e}", "season": 1, "episode": e,
                                       "released": "2001-01-0{}T00:00:00.000Z".format(e)} for e in range(1, 4)]
                return self.answer({"meta": meta})
            if path.startswith("/stream/"):
                if args.delay:
                    time.sleep(args.delay)
                if args.fail:
                    return self.answer({"err": "down"}, 500)
                streams = [source(*q) for q in QUALITIES]
                streams.append({"name": "Torrent", "title": "A torrent Lander leaves out", "infoHash": "0" * 40})
                return self.answer({"streams": streams})
            if path.startswith("/subtitles/"):
                host = self.headers.get("Host", f"127.0.0.1:{args.port}")
                url = args.subtitle_url or f"http://{host}/sub/fr.srt"
                return self.answer({"subtitles": [{"id": "fr-1", "url": url, "lang": "fra"}]})
            if path == "/redirect":
                target = parse_qs(urlparse(self.path).query).get("to", [""])[0]
                self.send_response(302)
                self.send_header("Location", target)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            if args.serve_file and path == "/file/" + os.path.basename(args.serve_file):
                return self.file()
            if path == "/big":
                data = b"x" * (6 << 20)
                self.send_response(200)
                self.send_header("Content-Type", "application/x-subrip")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            if path.startswith("/sub/"):
                data = b"1\n00:00:01,000 --> 00:00:04,000\nSous-titre d'essai\n"
                self.send_response(200)
                self.send_header("Content-Type", "application/x-subrip")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            self.answer({"err": "not found"}, 404)

        def file(self):
            size = os.path.getsize(args.serve_file)
            start, end = 0, size - 1
            ranged = self.headers.get("Range", "")
            if ranged.startswith("bytes="):
                a, _, b = ranged[6:].partition("-")
                if a:
                    start = int(a)
                    end = int(b) if b else size - 1
                else:
                    start = max(0, size - int(b))
            end = min(end, size - 1)
            print(f"file {ranged or 'whole'} host={self.headers.get('Host')}", flush=True)
            self.send_response(206 if ranged else 200)
            self.send_header("Content-Type", "video/x-matroska")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(end - start + 1))
            if ranged:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.end_headers()
            with open(args.serve_file, "rb") as f:
                f.seek(start)
                left = end - start + 1
                try:
                    while left > 0:
                        chunk = f.read(min(1 << 20, left))
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        left -= len(chunk)
                except (BrokenPipeError, ConnectionResetError):
                    pass

        def log_message(self, *_):
            pass

    print(f"{args.name} on http://{args.bind}:{args.port}/manifest.json", flush=True)
    ThreadingHTTPServer((args.bind, args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
