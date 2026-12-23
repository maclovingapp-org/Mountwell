#!/usr/bin/env python3 -I
"""A small S3-compatible server for Mountwell's integration tests (standard library only).

It checks every request's AWS Signature Version 4 with its own, independent implementation, so the
Swift signer is verified against a second implementation, not against itself. It keeps one bucket,
stores objects as files, and supports what Mountwell uses: ListObjectsV2, GET (with Range), HEAD, PUT,
copy, multipart uploads, single and multi-object delete.

Test hook (loopback only, unsigned): GET /__control/fail-after?bytes=N&skip=K lets K upload bodies through,
then makes the next one drop the connection after N bytes, to simulate the network going away mid-transfer.

Usage: s3server.py <data-dir> <port> <access-key> <secret-key> <bucket> [region]
"""
import base64
import hashlib
import hmac
import os
import sys
import threading
import time
import urllib.parse
import uuid
from email.utils import formatdate
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.sax.saxutils import escape
import xml.etree.ElementTree as ET

DATA, PORT, ACCESS, SECRET, BUCKET = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
REGION = sys.argv[6] if len(sys.argv) > 6 else "us-east-1"
OBJECTS = os.path.join(DATA, "objects")
PARTS = os.path.join(DATA, "parts")
os.makedirs(OBJECTS, exist_ok=True)
os.makedirs(PARTS, exist_ok=True)

lock = threading.Lock()
index = {}      # key -> dict(file, size, mtime, etag)
uploads = {}    # upload id -> dict(key, parts={n: (file, md5hex)})
fail_after = {"bytes": None, "skip": 0}


def object_file(key):
    return os.path.join(OBJECTS, hashlib.sha1(key.encode()).hexdigest())


def uri_encode(s, keep_slash=False):
    safe = "-_.~" + ("/" if keep_slash else "")
    return urllib.parse.quote(s, safe=safe)


def iso(ts):
    return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(ts))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    # ---------- helpers ----------
    def send(self, status, body=b"", headers=None, content_type="application/xml"):
        self.send_response(status)
        headers = headers or {}
        if body and "Content-Type" not in headers:
            headers["Content-Type"] = content_type
        headers.setdefault("Content-Length", str(len(body)))
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()
        if body and self.command != "HEAD":
            self.wfile.write(body)

    def error(self, status, code, message=""):
        body = f"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Error><Code>{code}</Code><Message>{escape(message)}</Message></Error>".encode()
        self.send(status, body)

    def split(self):
        raw_path, _, raw_query = self.path.partition("?")
        return raw_path, raw_query

    def query(self):
        _, raw_query = self.split()
        pairs = []
        for item in raw_query.split("&") if raw_query else []:
            k, _, v = item.partition("=")
            pairs.append((urllib.parse.unquote(k), urllib.parse.unquote(v)))
        return pairs

    def read_body_to(self, path, hasher_sha=None, hasher_md5=None):
        length = int(self.headers.get("Content-Length", "0"))
        remaining = length
        limit = fail_after["bytes"]
        if limit is not None and fail_after["skip"] > 0:
            fail_after["skip"] -= 1
            limit = None
        written = 0
        with open(path, "wb") as f:
            while remaining > 0:
                chunk = self.rfile.read(min(1 << 20, remaining))
                if not chunk:
                    break
                remaining -= len(chunk)
                written += len(chunk)
                if hasher_sha:
                    hasher_sha.update(chunk)
                if hasher_md5:
                    hasher_md5.update(chunk)
                f.write(chunk)
                if limit is not None and written >= limit:
                    fail_after["bytes"] = None
                    self.close_connection = True
                    try:
                        self.connection.shutdown(2)
                    except OSError:
                        pass
                    raise ConnectionAbortedError("simulated network failure")
        if remaining:
            raise ConnectionAbortedError("short body")
        return length

    def verify(self, payload_sha=None):
        """Independent SigV4 check. Returns None when valid, else an error code."""
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("AWS4-HMAC-SHA256 "):
            return "AccessDenied"
        fields = {}
        for part in auth[len("AWS4-HMAC-SHA256 "):].split(","):
            k, _, v = part.strip().partition("=")
            fields[k] = v
        cred = fields.get("Credential", "").split("/")
        if len(cred) != 5 or cred[0] != ACCESS:
            return "InvalidAccessKeyId"
        date, region, service = cred[1], cred[2], cred[3]
        signed = fields.get("SignedHeaders", "").split(";")
        raw_path, _ = self.split()
        canonical_query = "&".join(
            f"{k}={v}" for k, v in sorted((uri_encode(k), uri_encode(v)) for k, v in self.query())
        )
        canonical_headers = ""
        for name in signed:
            value = self.headers.get(name, "")
            canonical_headers += f"{name}:{' '.join(value.strip().split())}\n"
        claimed = self.headers.get("x-amz-content-sha256", "")
        if payload_sha is not None and claimed != "UNSIGNED-PAYLOAD" and claimed != payload_sha:
            return "XAmzContentSHA256Mismatch"
        canonical = "\n".join([self.command, raw_path, canonical_query, canonical_headers, ";".join(signed), claimed])
        amz_date = self.headers.get("x-amz-date", "")
        scope = f"{date}/{region}/{service}/aws4_request"
        to_sign = "\n".join(["AWS4-HMAC-SHA256", amz_date, scope, hashlib.sha256(canonical.encode()).hexdigest()])
        key = ("AWS4" + SECRET).encode()
        for part in [date, region, service, "aws4_request"]:
            key = hmac.new(key, part.encode(), hashlib.sha256).digest()
        expected = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
        if not hmac.compare_digest(expected, fields.get("Signature", "")):
            return "SignatureDoesNotMatch"
        return None

    def key_from_path(self):
        raw_path, _ = self.split()
        parts = raw_path.split("/", 2)
        if len(parts) < 2 or urllib.parse.unquote(parts[1]) != BUCKET:
            return None, False
        return (urllib.parse.unquote(parts[2]) if len(parts) > 2 else ""), True

    # ---------- methods ----------
    def do_GET(self):
        raw_path, _ = self.split()
        if raw_path == "/__control/fail-after":
            q = dict(self.query())
            fail_after["bytes"] = int(q.get("bytes", "0"))
            fail_after["skip"] = int(q.get("skip", "0"))
            return self.send(200, b"ok", content_type="text/plain")
        err = self.verify(hashlib.sha256(b"").hexdigest())
        if err:
            return self.error(403, err)
        key, ok = self.key_from_path()
        if not ok:
            return self.error(404, "NoSuchBucket")
        q = dict(self.query())
        if key == "" and q.get("list-type") == "2":
            return self.list_objects(q)
        with lock:
            meta = index.get(key)
        if not meta:
            return self.error(404, "NoSuchKey")
        size = meta["size"]
        start, end = 0, size - 1
        status = 200
        rng = self.headers.get("Range")
        headers = {"ETag": f"\"{meta['etag']}\"", "Last-Modified": formatdate(meta["mtime"], usegmt=True),
                   "Content-Type": "application/octet-stream"}
        if rng and rng.startswith("bytes="):
            a, _, b = rng[6:].partition("-")
            start = int(a)
            end = min(int(b) if b else size - 1, size - 1)
            status = 206
            headers["Content-Range"] = f"bytes {start}-{end}/{size}"
        length = max(0, end - start + 1)
        headers["Content-Length"] = str(length)
        self.send_response(status)
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()
        with open(meta["file"], "rb") as f:
            f.seek(start)
            remaining = length
            while remaining > 0:
                chunk = f.read(min(1 << 20, remaining))
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)

    def do_HEAD(self):
        err = self.verify(hashlib.sha256(b"").hexdigest())
        if err:
            return self.send(403)
        key, ok = self.key_from_path()
        if not ok:
            return self.send(404)
        with lock:
            meta = index.get(key)
        if key == "":
            return self.send(200)
        if not meta:
            return self.send(404)
        self.send(200, headers={"ETag": f"\"{meta['etag']}\"", "Content-Length": str(meta["size"]),
                                "Last-Modified": formatdate(meta["mtime"], usegmt=True)})

    def list_objects(self, q):
        prefix = q.get("prefix", "")
        delimiter = q.get("delimiter")
        max_keys = int(q.get("max-keys", "1000"))
        token = q.get("continuation-token")
        start_after = base64.urlsafe_b64decode(token.encode()).decode() if token else ""
        with lock:
            keys = sorted(k for k in index if k.startswith(prefix) and k > start_after)
        contents, prefixes, seen = [], [], set()
        last = None
        truncated = False
        for k in keys:
            if delimiter:
                rest = k[len(prefix):]
                idx = rest.find(delimiter)
                if idx >= 0:
                    cp = prefix + rest[:idx + 1]
                    if cp in seen:
                        last = k
                        continue
                    if len(contents) + len(prefixes) >= max_keys:
                        truncated = True
                        break
                    seen.add(cp)
                    prefixes.append(cp)
                    last = k
                    continue
            if len(contents) + len(prefixes) >= max_keys:
                truncated = True
                break
            contents.append(k)
            last = k
        out = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
               "<ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\">",
               f"<Name>{BUCKET}</Name><Prefix>{escape(prefix)}</Prefix><KeyCount>{len(contents) + len(prefixes)}</KeyCount>",
               f"<MaxKeys>{max_keys}</MaxKeys><IsTruncated>{'true' if truncated else 'false'}</IsTruncated>"]
        if truncated and last is not None:
            # Skip past the whole common prefix if the last thing returned was one.
            resume = last
            if prefixes and delimiter and last.startswith(prefixes[-1]):
                resume = prefixes[-1] + "￿"
            out.append(f"<NextContinuationToken>{base64.urlsafe_b64encode(resume.encode()).decode()}</NextContinuationToken>")
        with lock:
            for k in contents:
                m = index[k]
                out.append(f"<Contents><Key>{escape(k)}</Key><LastModified>{iso(m['mtime'])}</LastModified>"
                           f"<ETag>&quot;{m['etag']}&quot;</ETag><Size>{m['size']}</Size><StorageClass>STANDARD</StorageClass></Contents>")
        for p in prefixes:
            out.append(f"<CommonPrefixes><Prefix>{escape(p)}</Prefix></CommonPrefixes>")
        out.append("</ListBucketResult>")
        self.send(200, "".join(out).encode())

    def do_PUT(self):
        key, ok = self.key_from_path()
        if not ok:
            return self.error(404, "NoSuchBucket")
        q = dict(self.query())
        tmp = os.path.join(PARTS, "in-" + uuid.uuid4().hex)
        sha, md5 = hashlib.sha256(), hashlib.md5()
        try:
            self.read_body_to(tmp, sha, md5)
        except ConnectionAbortedError:
            if os.path.exists(tmp):
                os.remove(tmp)
            return
        err = self.verify(sha.hexdigest())
        if err:
            os.remove(tmp)
            return self.error(403, err)
        content_md5 = self.headers.get("Content-MD5")
        if content_md5 and base64.b64decode(content_md5) != md5.digest():
            os.remove(tmp)
            return self.error(400, "BadDigest")
        if "partNumber" in q:
            uid = q.get("uploadId")
            with lock:
                up = uploads.get(uid)
                if not up:
                    os.remove(tmp)
                    return self.error(404, "NoSuchUpload")
                up["parts"][int(q["partNumber"])] = (tmp, md5.hexdigest())
            return self.send(200, headers={"ETag": f"\"{md5.hexdigest()}\""})
        copy = self.headers.get("x-amz-copy-source")
        if copy:
            os.remove(tmp)
            src = urllib.parse.unquote(copy).lstrip("/").split("/", 1)
            with lock:
                meta = index.get(src[1]) if len(src) == 2 and src[0] == BUCKET else None
                if not meta:
                    return self.error(404, "NoSuchKey")
                dest = object_file(key)
                if dest != meta["file"]:
                    with open(meta["file"], "rb") as fi, open(dest + ".tmp", "wb") as fo:
                        while True:
                            chunk = fi.read(1 << 20)
                            if not chunk:
                                break
                            fo.write(chunk)
                    os.replace(dest + ".tmp", dest)
                now = time.time()
                index[key] = {"file": dest, "size": meta["size"], "mtime": now, "etag": meta["etag"]}
            body = f"<CopyObjectResult><LastModified>{iso(now)}</LastModified><ETag>&quot;{meta['etag']}&quot;</ETag></CopyObjectResult>"
            return self.send(200, body.encode())
        with lock:
            dest = object_file(key)
            os.replace(tmp, dest)
            index[key] = {"file": dest, "size": os.path.getsize(dest), "mtime": time.time(), "etag": md5.hexdigest()}
        self.send(200, headers={"ETag": f"\"{md5.hexdigest()}\""})

    def do_POST(self):
        key, ok = self.key_from_path()
        if not ok:
            return self.error(404, "NoSuchBucket")
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length) if length else b""
        err = self.verify(hashlib.sha256(body).hexdigest())
        if err:
            return self.error(403, err)
        q = dict(self.query())
        if "uploads" in q:
            uid = uuid.uuid4().hex
            with lock:
                uploads[uid] = {"key": key, "parts": {}}
            return self.send(200, f"<InitiateMultipartUploadResult><Bucket>{BUCKET}</Bucket><Key>{escape(key)}</Key><UploadId>{uid}</UploadId></InitiateMultipartUploadResult>".encode())
        if "uploadId" in q:
            uid = q["uploadId"]
            with lock:
                up = uploads.pop(uid, None)
            if not up:
                return self.error(404, "NoSuchUpload")
            root = ET.fromstring(body)
            numbers = [int(p.findtext("PartNumber")) for p in root.iter("Part")]
            dest = object_file(key)
            md5s = b""
            with open(dest + ".tmp", "wb") as fo:
                for n in numbers:
                    path, digest = up["parts"][n]
                    md5s += bytes.fromhex(digest)
                    with open(path, "rb") as fi:
                        while True:
                            chunk = fi.read(1 << 20)
                            if not chunk:
                                break
                            fo.write(chunk)
            os.replace(dest + ".tmp", dest)
            for path, _ in up["parts"].values():
                if os.path.exists(path):
                    os.remove(path)
            etag = hashlib.md5(md5s).hexdigest() + f"-{len(numbers)}"
            with lock:
                index[key] = {"file": dest, "size": os.path.getsize(dest), "mtime": time.time(), "etag": etag}
            return self.send(200, f"<CompleteMultipartUploadResult><Key>{escape(key)}</Key><ETag>&quot;{etag}&quot;</ETag></CompleteMultipartUploadResult>".encode())
        if "delete" in q:
            content_md5 = self.headers.get("Content-MD5")
            if not content_md5 or base64.b64decode(content_md5) != hashlib.md5(body).digest():
                return self.error(400, "BadDigest")
            root = ET.fromstring(body)
            ns = ""
            keys = [o.findtext(ns + "Key") for o in root.iter("Object")]
            with lock:
                for k in keys:
                    meta = index.pop(k, None)
                    if meta and os.path.exists(meta["file"]) and not any(m["file"] == meta["file"] for m in index.values()):
                        os.remove(meta["file"])
            return self.send(200, b"<DeleteResult></DeleteResult>")
        self.error(400, "InvalidRequest")

    def do_DELETE(self):
        err = self.verify(hashlib.sha256(b"").hexdigest())
        if err:
            return self.error(403, err)
        key, ok = self.key_from_path()
        if not ok:
            return self.error(404, "NoSuchBucket")
        q = dict(self.query())
        with lock:
            if "uploadId" in q:
                up = uploads.pop(q["uploadId"], None)
                for path, _ in (up or {"parts": {}})["parts"].values():
                    if os.path.exists(path):
                        os.remove(path)
                return self.send(204)
            meta = index.pop(key, None)
            if meta and os.path.exists(meta["file"]) and not any(m["file"] == meta["file"] for m in index.values()):
                os.remove(meta["file"])
        self.send(204)


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    server.daemon_threads = True
    print(f"s3server listening on {PORT}", flush=True)
    server.serve_forever()
