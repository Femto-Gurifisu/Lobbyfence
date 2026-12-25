#!/usr/bin/env python3
"""Updating from the map page with the real curl and a stand-in GitHub over HTTPS, which answers as
the real one does (header lines of the real lengths, the redirect to its file server). Checked: the
offer and the update; a file that doesn't match, a certificate that isn't right, an answer that never
ends, an API that refuses and an answer that sends curl on to plain HTTP change nothing; without curl
nothing else is used (not OpenWrt's own uclient-fetch, which can't be told to stay with HTTPS), and
the page is told what is missing. A report or servers sent to the form stay with HTTPS as well.
    usage (as root): python3 update_https_test.py <busybox>
"""
import hashlib
import http.server
import io
import json
import os
import pathlib
import re
import shutil
import ssl
import subprocess
import sys
import tarfile
import tempfile
import threading
import time

REPO = pathlib.Path(__file__).resolve().parent.parent
BUSYBOX = pathlib.Path(sys.argv[1]).resolve()
if os.environ.get("LF_NS") != "1":      # names, certificates and ports 443 and 80 of its own
    os.execvpe("unshare", ["unshare", "-m", "-n", sys.executable, __file__] + sys.argv[1:], dict(os.environ, LF_NS="1"))

NAMES = ("api.github.com", "github.com", "release-assets.githubusercontent.com", "form.test")
ASSET = "lobbyfence-openwrt.tar.gz"
API = "/repos/Femto-Gurifisu/Lobbyfence/releases"
FILE = "/Femto-Gurifisu/Lobbyfence/releases/download/v1.10.0/" + ASSET
results = []


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % str(detail)[:600]), flush=True)


def run(*cmd, **kw):
    return subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw).stdout.decode()


W = pathlib.Path(tempfile.mkdtemp())
(W / "certs").mkdir()


def certificate(ca, name):
    """a CA of its own and a certificate for GitHub's names"""
    run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=" + ca, "-keyout", str(W / (ca + ".key")), "-out", str(W / (ca + ".pem")))
    run("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=github.com", "-keyout", str(W / (name + ".key")), "-out", str(W / (name + ".csr")))
    (W / "ext").write_text("subjectAltName=" + ",".join("DNS:" + n for n in NAMES))
    run("openssl", "x509", "-req", "-days", "2", "-in", str(W / (name + ".csr")), "-CA", str(W / (ca + ".pem")), "-CAkey", str(W / (ca + ".key")), "-CAcreateserial",
        "-extfile", str(W / "ext"), "-out", str(W / (name + ".pem")))


class GitHub:
    asked, plain, mode, package, digest, cert = [], [], "", b"", "", None


class Web(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send(self, code, headers, body=b""):
        self.send_response_only(code)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if GitHub.mode == "drip" and body:
            try:
                for i in range(len(body)):      # (never silent, never done)
                    self.wfile.write(body[i:i + 1])
                    self.wfile.flush()
                    time.sleep(1)
            except OSError:
                pass
            self.close_connection = True
            return
        self.wfile.write(body)

    def release(self):
        return json.dumps({
            "url": "https://api.github.com%s/7" % API, "id": 7, "tag_name": "v1.10.0", "draft": False, "prerelease": False,
            "assets": [{"url": "x", "id": 41, "name": "SHA256SUMS", "digest": "sha256:0", "size": 3, "state": "uploaded", "browser_download_url": "x"},
                       {"url": "https://api.github.com%s/assets/42" % API, "id": 42, "node_id": "RA_", "name": ASSET, "label": "",
                        "uploader": {"login": "x", "id": 99}, "content_type": "application/gzip", "state": "uploaded", "size": len(GitHub.package),
                        "digest": "sha256:" + GitHub.digest, "browser_download_url": "https://github.com" + FILE}],
            "body": "notes\r\n\"id\": 1"}).encode()

    def answer(self):
        host = self.headers["Host"].split(":")[0]
        secure = self.server.server_address[1] == 443
        (GitHub.asked if secure else GitHub.plain).append(host + self.path.split("?")[0])
        if self.command == "POST":
            self.rfile.read(int(self.headers.get("Content-Length") or 0))
        common = [("Access-Control-Expose-Headers", "ETag, Link, Location, Retry-After, X-GitHub-OTP, X-RateLimit-Limit, " + "x" * 220), ("Server", "github.com"),
                  ("Strict-Transport-Security", "max-age=31536000; includeSubdomains; preload"), ("X-Github-Request-Id", "1AE7:1184B:2A29145:79F2370")]
        signed = "https://%s/github-production-release-asset/1/2?sp=r&sv=2018-11-09&sig=%s" % (NAMES[2], "a" * 780)
        if secure and (GitHub.mode == "sent on" or GitHub.mode == "file sent on" and host == NAMES[1]):
            # (without GitHub's Strict-Transport-Security: a newer curl then goes back to HTTPS by itself)
            return self.send(302, [c for c in common if c[0] != "Strict-Transport-Security"] + [("Location", "http://" + host + self.path)])
        if host == "form.test":
            return self.send(200, [("Content-Type", "text/html")], b"recorded")
        if host == NAMES[0]:
            if GitHub.mode == "limit":
                return self.send(403, common, b'{"message":"API rate limit exceeded"}')
            if self.path == API + "/latest":
                return self.send(200, common + [("Content-Type", "application/json; charset=utf-8")], self.release())
        if host == NAMES[1] and self.path == FILE and secure:
            return self.send(302, common + [("Content-Security-Policy", "default-src 'none'; " + "connect-src x.github.com; " * 170), ("Location", signed)])
        if host == NAMES[2] or host == NAMES[1]:
            body = GitHub.package if GitHub.mode != "other" else GitHub.package[:-1] + b"X"
            return self.send(200, [("Content-Type", "application/octet-stream"), ("Content-Disposition", "attachment; filename=" + ASSET), ("Via", "1.1 varnish")], body)
        self.send(404, common, b"")

    do_GET = do_POST = answer


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, *a):
        pass


def package(version):
    """a harmless package: its installer puts the program in place and says that it ran"""
    prog = (REPO / "files/usr/sbin/lobbyfence").read_text()
    old = next(line for line in prog.splitlines() if line.startswith("LF_VERSION="))
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w:gz") as t:
        for name, text in (("files/usr/sbin/lobbyfence", prog.replace(old, 'LF_VERSION="%s"' % version)),
                           ("padding", os.urandom(700000).hex()),
                           ("install.sh", 'FILES="\nfiles/usr/sbin/lobbyfence:main:755\n"\necho ran >> "%s/ran"\ncp files/usr/sbin/lobbyfence "%s/main"\n' % (W, W))):
            i = tarfile.TarInfo("lobbyfence-install/" + name)
            i.size, i.mode = len(text.encode()), 0o755
            t.addfile(i, io.BytesIO(text.encode()))
    GitHub.package = out.getvalue()
    GitHub.digest = hashlib.sha256(GitHub.package).hexdigest()


def router(curl=True):
    """the router's commands: BusyBox, OpenSSL's program and curl - and OpenWrt's own uclient-fetch, which says when it is used"""
    shutil.rmtree(W / "bin", ignore_errors=True)
    (W / "bin").mkdir()
    for a in run(str(BUSYBOX), "--list").split():
        if a != "wget":
            (W / "bin" / a).symlink_to(BUSYBOX)
    if not (W / "bin/sha256sum").exists():
        (W / "bin/openssl").symlink_to(shutil.which("openssl"))
    if curl:
        (W / "bin/curl").symlink_to(shutil.which("curl"))
    for a in ("uclient-fetch", "wget"):
        (W / "bin" / a).write_text('#!%s sh\necho "$0 $*" >> "%s/others"\nexit 1\n' % (BUSYBOX, W))
        (W / "bin" / a).chmod(0o755)
    for a in ("ran", "others"):
        (W / a).unlink(missing_ok=True)
    shutil.rmtree(W / "run-update", ignore_errors=True)
    shutil.copy(REPO / "files/usr/sbin/lobbyfence", W / "main")
    GitHub.asked.clear()
    GitHub.plain.clear()
    GitHub.mode = ""


ENV = {"PATH": str(W / "bin"), "LF_FW": "nft", "LF_RUN": str(W / "run"), "LF_SHARE": str(REPO / "files/usr/share/lobbyfence"),
       "LF_FUNCTIONS": str(REPO / "freshtomato/functions.sh"), "HOME": "/root"}


def lobbyfence(*args, timeout=60):
    t = time.time()
    r = subprocess.run([str(BUSYBOX), "sh", str(W / "main"), "update", *args], env=ENV, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    return r.stdout.decode().strip(), time.time() - t


def finished():
    for _ in range(1200):
        if not (W / "run-update/job").exists():
            return lobbyfence("status")[0]
        time.sleep(.1)
    return "timeout"


def main():
    run("ip", "link", "set", "lo", "up")
    (W / "hosts").write_text("127.0.0.1 localhost %s\n" % " ".join(NAMES))
    run("mount", "--bind", str(W / "hosts"), "/etc/hosts")
    certificate("right", "github")
    certificate("wrong", "fake")
    shutil.copy(W / "right.pem", W / "certs/ca-certificates.crt")
    run("mount", "--bind", str(W / "certs"), "/etc/ssl/certs")

    def ctx(name):
        c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        c.load_cert_chain(W / (name + ".pem"), W / (name + ".key"))
        return c
    good, bad = ctx("github"), ctx("fake")
    outer = ctx("github")
    outer.sni_callback = lambda sock, name, c: setattr(sock, "context", bad if GitHub.cert == "wrong" else good)
    srv, plain = Server(("127.0.0.1", 443), Web), Server(("127.0.0.1", 80), Web)
    srv.socket = outer.wrap_socket(srv.socket, server_side=True, do_handshake_on_connect=False)
    for s in (srv, plain):
        threading.Thread(target=s.serve_forever, daemon=True).start()
    package("1.10.0")
    version = re.search(r'^LF_VERSION="([0-9.]+)"$', (REPO / "files/usr/sbin/lobbyfence").read_text(), re.M).group(1)
    latest, signed = "api.github.com" + API + "/latest", NAMES[2] + "/github-production-release-asset/1/2"

    router()
    offer, t = lobbyfence("check")
    a = offer.split(" ")
    check("Check for updates with curl over HTTPS: the offer", a[:4] == ["offer", version, "1.10.0", ASSET] and a[4] == GitHub.digest and a[5] == str(len(GitHub.package)) and len(a) == 7, [offer, GitHub.asked])
    check("...and only the release was asked for", GitHub.asked == [latest] and t < 5, [GitHub.asked, t])
    out = lobbyfence("install", a[-1])[0]
    end = finished()
    check("the update: downloaded, checked and installed", (out, end) == ("working", "done 1.10.0") and (W / "ran").read_text() == "ran\n", [out, end, GitHub.asked])
    check("...the package from its address at GitHub, all of it over HTTPS", GitHub.asked[1:] == [latest, "github.com" + FILE, signed] and GitHub.plain == [], [GitHub.asked, GitHub.plain])
    time.sleep(1)
    left = [x for x in run("ps", "ax", "-o", "args").splitlines() if str(W) in x]
    check("...and nothing is left running", not left, left)

    router()
    token = lobbyfence("check")[0].split(" ")[-1]
    GitHub.mode = "other"
    out, end = lobbyfence("install", token)[0], finished()
    check("a file of the same length that is not the release's: nothing is installed", (out, end) == ("working", "failed") and not (W / "ran").exists(), [out, end])

    router()
    GitHub.cert = "wrong"
    out = lobbyfence("check")[0]
    check("a certificate that isn't right: nothing is asked for", out == "failed" and GitHub.asked == [], [out, GitHub.asked])
    GitHub.cert = None

    router()
    GitHub.mode = "sent on"
    out = lobbyfence("check")[0]
    check("an answer that sends it on to plain HTTP: not followed", out == "failed" and GitHub.asked == [latest] and GitHub.plain == [], [out, GitHub.asked, GitHub.plain])

    router()
    token = lobbyfence("check")[0].split(" ")[-1]
    GitHub.mode = "file sent on"
    out, end = lobbyfence("install", token)[0], finished()
    check("...nor for the package: nothing is installed", (out, end) == ("working", "failed") and not (W / "ran").exists() and GitHub.asked[-1] == "github.com" + FILE and GitHub.plain == [],
          [out, end, GitHub.asked, GitHub.plain])

    router()
    GitHub.mode = "limit"
    out = lobbyfence("check")[0]
    check("GitHub's API refuses: the check failed", out == "failed", out)

    router()
    GitHub.mode = "drip"
    out, t = lobbyfence("check")
    check("an answer that never ends is cut off", out == "failed" and 7 < t < 14, [out, t])

    router(curl=False)
    out = lobbyfence("check")[0]
    check("without curl: the page is told, and nothing else is used", out == "requirements" and GitHub.asked == [] and not (W / "others").exists(),
          [out, GitHub.asked, (W / "others").read_text() if (W / "others").exists() else ""])

    # what LobbyFence sends to its forms
    prog = (REPO / "files/usr/sbin/lobbyfence").read_text()
    post = re.search(r"^form_post\(\) \{.*?^\}$", prog, re.M | re.S).group(0)
    (W / "run").mkdir(exist_ok=True)
    (W / "run/body").write_text("entry.1=x")
    (W / "post.sh").write_text('have() { type "$1" >/dev/null 2>&1; }\nis_uint() { case "$1" in ""|*[!0-9]*) return 1;; esac; }\n' + post +
                               '\nform_post "$LF_RUN/body" https://form.test/formResponse recorded report; echo "$? $SH_WHY"\n')
    for mode, want, name in (("", "0 curl: HTTP 200, exit 0, confirmation shown", "a report goes to the form over HTTPS"),
                             ("sent on", "1 curl: HTTP 302, exit 1, no confirmation shown", "...and isn't sent on to plain HTTP")):
        router()
        GitHub.mode = mode
        out = subprocess.run([str(BUSYBOX), "sh", str(W / "post.sh")], env=ENV, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60).stdout.decode().strip()
        check(name, out == want and GitHub.asked == ["form.test/formResponse"] and GitHub.plain == [], [out, GitHub.asked, GitHub.plain])

    n = results.count(False)
    print("ALL HTTPS UPDATE TESTS PASSED" if not n else "%d FAILED" % n)
    shutil.rmtree(W, ignore_errors=True)
    sys.exit(1 if n else 0)


if __name__ == "__main__":
    main()
