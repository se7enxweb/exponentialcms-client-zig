#!/usr/bin/env python3
"""A mock of the content REST API for the tests: python3 tests/mock_server.py <port file>

Listens on 127.0.0.1 on a free port, writes the port to <port file> and answers the requests of tests/client_test.zig
from tests/fixtures. A request that does not carry what a test expects gets 400 with problem details naming what was
missing, so the test fails with that name in the log.
"""
import json
import pathlib
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

FIXTURES = pathlib.Path(__file__).resolve().parent / "fixtures"
BASE = "/api/content/v1"
# the schema hash of the contract in schema/, so the client sees the contract it was generated from
SCHEMA = json.loads((pathlib.Path(__file__).resolve().parent.parent / "schema" / "SOURCE.json").read_text())["schemaHash"]


def fixture(name):
    return (FIXTURES / name).read_bytes()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("mock: " + (fmt % args) + "\n")

    def send(self, status, body=b"", content_type="application/json", headers=None):
        self.send_response(status)
        if body or status not in (204, 304):
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Exponential-Schema", SCHEMA)
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def problem(self, status, code, title, detail=None, headers=None):
        body = {"type": "about:blank", "title": title, "status": status, "code": code, "detail": detail,
                "requestId": "req-mock"}
        self.send(status, json.dumps(body).encode(), "application/problem+json", headers)

    def expect(self, condition, what):
        if not condition:
            self.problem(400, "bad_request", "The mock did not get what the test sends", what)
        return condition

    def do_POST(self):
        url = urlsplit(self.path)
        path = url.path[len(BASE):] if url.path.startswith(BASE) else url.path
        body = self.rfile.read(int(self.headers.get("Content-Length", "0") or "0"))
        if not self.expect(self.headers.get("User-Agent", "").startswith("exponentialcms-client-zig/"), "User-Agent"):
            return
        version = {"objectId": 57, "version": 4, "status": "draft", "creatorId": 14, "mine": True,
                   "created": "2026-12-17T10:00:00+00:00", "modified": "2026-12-17T10:00:00+00:00",
                   "initialLanguage": "eng-GB", "languages": ["eng-GB"]}
        if path == "/editorial/objects/57/drafts":
            if not self.expect(self.headers.get("Content-Type") == "application/json", "Content-Type"):
                return
            if not self.expect(json.loads(body or b"null") == {"fromVersion": 3, "language": "eng-GB"}, f"body {body!r}"):
                return
            # the ETag the program read, as If-Match
            if not self.expect(self.headers.get("If-Match") == '"c57-3"', f"If-Match: {self.headers.get('If-Match')}"):
                return
            return self.send(200, json.dumps(version).encode())
        if path == "/editorial/objects/57/versions/4/publish":
            if not self.expect(body == b"", f"no body, got {body!r}"):
                return
            # no If-Match when the program gives none
            if not self.expect(self.headers.get("If-Match") is None, f"no If-Match, got {self.headers.get('If-Match')}"):
                return
            return self.send(200, json.dumps({"objectId": 57, "version": 4, "publishAt": None, "takeDownAt": None,
                                              "deferred": False, "status": "published"}).encode())
        return self.problem(404, "not_found", "Not found", path)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        query = {k: v[0] for k, v in parse_qs(url.query, keep_blank_values=True).items()}
        if not path.startswith(BASE):
            return self.problem(404, "not_found", "Not found", path)
        path = path[len(BASE):]
        accept = self.headers.get("Accept", "")
        if not self.expect("application/json" in accept, f"Accept: {accept}"):
            return
        if not self.expect(self.headers.get("User-Agent", "").startswith("exponentialcms-client-zig/"),
                           f"User-Agent: {self.headers.get('User-Agent')}"):
            return

        if path == "/version":
            if not self.expect("lang" not in query, f"no lang on /version: {url.query}"):
                return
            return self.send(200, fixture("version.json"), headers={
                "ETag": '"v1"', "X-Exponential-Cache-Tags": "exp-schema, c57 l59", "X-Request-Id": "req-7",
                "X-RateLimit-Remaining": "99"})
        if path == "/locations/2/children" and query.get("limit") == "50":
            # The example: two pages, the second without a next cursor
            page = json.loads(fixture("page.json"))
            if "cursor" in query:
                page["nextCursor"] = None
            return self.send(200, json.dumps(page).encode())
        if path == "/locations/2/children":
            want = {"lang": "ger-DE", "imageAliases": "original,large", "limit": "2", "sort": "NAME",
                    "order": "DESC", "class": "article,folder", "depth": "2"}
            if not self.expect(query == want, f"query {query}"):
                return
            if not self.expect(self.headers.get("Authorization") == "Bearer expk_test",
                               f"Authorization: {self.headers.get('Authorization')}"):
                return
            return self.send(200, fixture("page.json"))
        if path == "/content/57":
            if self.headers.get("If-None-Match") == '"v1"':
                return self.send(304, headers={"ETag": '"v1"'})
            if not self.expect(query.get("lang") == "eng-GB", f"query {query}"):
                return
            return self.send(200, fixture("content.json"), headers={"ETag": '"v1"'})
        if path == "/content/remote/a b/c" or self.path.startswith(BASE + "/content/remote/a%20b%2Fc"):
            return self.send(200, fixture("content.json"))
        if path == "/access/check":
            if not self.expect(query == {"functions": "content/read,content/edit"}, f"query {query}"):
                return
            return self.problem(403, "forbidden", "Forbidden", "Not allowed for this user")
        if path == "/resolve":
            # the alias as urlAlias and as the deprecated path, for kernels before the 6.0.15 contract
            if not self.expect(query == {"urlAlias": "/about/company", "path": "/about/company"}, f"query {query}"):
                return
            return self.send(200, fixture("content.json"))
        if path == "/search":
            want = {"q": "hello world", "parentLocationId": "2", "cursor": "ZXhwOjk="}
            if not self.expect(query == want, f"query {query}"):
                return
            return self.send(200, fixture("page.json"))
        if path == "/openapi.json":
            return self.send(200, b'{"openapi":"3.1.0","paths":{}}')
        if path == "/content/999":
            return self.problem(404, "not_found", "Not found", "No content 999")
        if path == "/content/429":
            return self.problem(429, "rate_limited", "Too many requests", headers={"Retry-After": "30"})
        if path == "/content/400":
            return self.problem(400, "something_new", "Bad")
        if path == "/content/502":
            return self.send(502, b"<h1>Bad gateway</h1>", "text/html")
        if path == "/content/500":
            return self.send(200, b'{"api":"one"}')
        return self.problem(404, "not_found", "Not found", path)


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    pathlib.Path(sys.argv[1]).write_text(str(port))
    print(f"mock: listening on 127.0.0.1:{port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
