#!/usr/bin/env python3
"""Read-only validation against a running local Highlighter server."""
import argparse
import json
import urllib.error
import urllib.request

parser = argparse.ArgumentParser()
parser.add_argument("--url", default="http://127.0.0.1:8797")
parser.add_argument("--reels", action="store_true", help="Also check completed analysis and MP4 downloads")
args = parser.parse_args()


def get(path, headers=None):
    request = urllib.request.Request(args.url + path, headers=headers or {})
    return urllib.request.urlopen(request, timeout=30)


def require_status(path, expected_status, headers=None):
    try:
        response = get(path, headers)
    except urllib.error.HTTPError as error:
        assert error.code == expected_status, error.code
    else:
        with response:
            assert response.status == expected_status, response.status


with get("/api/v1/status") as response:
    assert json.load(response)["localOnly"]
with get("/api/v1/library") as response:
    library = json.load(response)

ready = [recording for recording in library["recordings"] if recording["state"] == "ready"]
assert ready, "No ready recordings. Import one before running smoke tests."
for recording in ready:
    path = f"/api/v1/recordings/{recording['id']}"
    assert recording["metadata"]["duration"] > 0
    with get(path + "/thumbnail") as response:
        assert response.status == 200 and response.read(2) == b"\xff\xd8", "Expected JPEG thumbnail"
    with get(path + "/stream", {"Range": "bytes=0-1023"}) as response:
        assert response.status == 206
        assert response.headers["Content-Range"] == f"bytes 0-1023/{recording['fileSize']}"
        assert len(response.read()) == 1024
    require_status(path + "/stream", 416, {"Range": f"bytes={recording['fileSize'] + 1}-"})

result = {
    "readyRecordings": len(ready), "jobs": len(library["jobs"]), "scanErrors": library["scanErrors"],
    "checks": ["status", "metadata", "JPEG thumbnails", "1024-byte partial content", "unsatisfiable range rejection"],
}

if args.reels:
    recordings = {recording["id"]: recording for recording in library["recordings"]}
    completed = [job for job in library["jobs"] if job["type"] == "highlightReel" and job["state"] == "completed"]
    assert completed, "Complete at least one highlight job before checking reels"
    exported = 0
    removed = 0
    for job in completed:
        path = f"/api/v1/reels/{job['id']}"
        if job.get("reelRemovedAt"):
            for suffix in ("", "/video", "/poster"):
                require_status(path + suffix, 404)
            removed += 1
            continue
        with get(path) as response:
            report = json.load(response)
        recording = recordings[job["recordingID"]]
        assert report["sourceFingerprint"] == recording["fingerprint"]
        artifact = report.get("artifact")
        if artifact is None:
            assert not report["segments"]
            require_status(path + "/video", 404)
            continue
        assert artifact["videoCodec"] == "avc1" and artifact["duration"] > 0
        segments = report["segments"]
        assert segments and all(a["end"] <= b["start"] for a, b in zip(segments, segments[1:]))
        with get(path + "/video?download=true", {"Range": "bytes=0-1023"}) as response:
            assert response.status == 206 and response.headers["Content-Type"] == "video/mp4"
            assert response.headers["Content-Disposition"].startswith("attachment;")
            assert response.headers["Content-Range"] == f"bytes 0-1023/{artifact['fileSize']}"
            chunk = response.read()
            assert len(chunk) == 1024 and chunk[4:8] == b"ftyp"
        exported += 1
    assert exported, "Complete at least one MP4 export before checking downloads"
    result["completedReelAnalyses"] = len(completed)
    result["exportedReels"] = exported
    result["checks"] += [
        "source fingerprint matches", "ordered source clips",
        "H.264 MP4 attachment and byte range", "no video for empty reports",
    ]
    if removed:
        result["removedReels"] = removed
        result["checks"].append("removed reel routes return 404")

print(json.dumps(result, indent=2))
