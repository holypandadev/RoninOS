#!/usr/bin/python3 -I
"""One GitHub release and the gh that changes it, call by call, for tests/resign.bats.

  fake-release.py serve <port>     what PCs read: .../releases/latest/download/<name>
  gh ...                           (this file under that name) the calls the jobs of resign-apt.yml make

FAKE (or $STATE/now, in a job of tests/fixtures/run-workflow.py): the folder it is kept in: assets.json, one file per
asset under its number, latest (the batch that is), and calls, a line per call GitHub gets. In a job, a call that writes
needs its token to be allowed to. The issues are in $STATE/issues.
<n>:before|after|half in the file cut: GitHub is gone from call n on. before: that call did nothing; after: it was done and its answer
lost; half: a file it was taking stays there, empty and not whole ("starter", as GitHub's documentation says).
As on GitHub: no two assets have one name, neither uploaded nor renamed, and only whole ones are served.
"""
import fnmatch, http.server, json, os, subprocess, sys
D = os.environ.get("FAKE") or os.environ["STATE"] + "/now"
API = "https://api.github.com/repos/o/r/releases/assets/"


def load():
    with open(f"{D}/assets.json") as f:
        return json.load(f)


def save(assets):
    with open(f"{D}/assets.tmp", "w") as f:
        json.dump(assets, f)
    os.replace(f"{D}/assets.tmp", f"{D}/assets.json")


def fail(why):
    print(why, file=sys.stderr)
    raise SystemExit(1)


def call(what, do=lambda how: None):
    if not what.startswith("GET") and os.environ.get("CONTENTS", "write") != "write":
        with open(f"{D}/refused", "a") as f:
            f.write(f"{os.environ['JOB']}: {what}\n")
        fail("HTTP 403: Resource not accessible by integration")
    with open(f"{D}/calls", "a+") as f:
        f.seek(0)
        n = len(f.readlines()) + 1
        f.write(what + "\n")
    cut = open(f"{D}/cut").read().strip() if os.path.exists(f"{D}/cut") else "0:"
    at, _, how = cut.partition(":")
    if int(at) and n > int(at):
        fail("HTTP 502: Bad Gateway")
    if n != int(at):
        return do("")
    if how != "before":
        do(how)
    fail("HTTP 502: Bad Gateway")


def delete(i):
    a = load()
    if i not in a:
        fail("HTTP 404: Not Found")
    del a[i]
    save(a)


def free(a, name):
    if name in [x["name"] for x in a.values()]:
        fail("HTTP 422: Validation Failed: already_exists")


def post(path, how=""):
    a, name = load(), os.path.basename(path)
    free(a, name)
    i = str(max([int(x) for x in a] or [0]) + 1)
    with open(path, "rb") as src, open(f"{D}/{i}", "wb") as out:
        out.write(b"" if how == "half" else src.read())
    a[i] = {"name": name, "state": "starter" if how == "half" else "uploaded"}
    save(a)


def rename(i, name):
    a = load()
    if i not in a:
        fail("HTTP 404: Not Found")
    free(a, name)
    a[i]["name"] = name
    save(a)


def gh(args):
    def opt(o):
        return [args[k + 1] for k, x in enumerate(args) if x == o]
    if args[:2] == ["release", "view"]:
        call("GET release")
        out = {"tagName": open(f"{D}/latest").read().strip(), "assets": [dict(x, apiUrl=API + i) for i, x in load().items()]}
        print(subprocess.run(["jq", "-r", opt("-q")[0]], input=json.dumps(out), capture_output=True, text=True, check=True).stdout, end="")
    elif args[:2] == ["release", "download"]:
        call("GET release")
        got = [(i, x["name"]) for i, x in load().items() if x["state"] == "uploaded" and any(fnmatch.fnmatchcase(x["name"], p) for p in opt("-p"))]
        if not got:
            fail("no assets match the file pattern")
        os.makedirs(opt("-D")[0], exist_ok=True)
        for i, name in got:
            call(f"GET {name}")
            with open(f"{D}/{i}", "rb") as f, open(f"{opt('-D')[0]}/{name}", "wb") as out:
                out.write(f.read())
    elif args[:2] == ["release", "upload"]:
        files = [x for x in args[3:] if x.startswith("/")]
        call("GET release")
        a = {x["name"]: i for i, x in load().items()}
        # gh sends several at once; here, each step of all of them before the next step of any, which is as good an order
        for f in files:
            if os.path.basename(f) in a and "--clobber" in args:
                call(f"DELETE {os.path.basename(f)}", lambda how, f=f: delete(a[os.path.basename(f)]))
        for f in files:
            call(f"POST {os.path.basename(f)}", lambda how, f=f: post(f, how))
    elif args[0] == "issue":
        at = os.environ["STATE"] + "/issues"
        with open(at + ".log", "a") as f:
            f.write(" ".join(args[:2]) + "\n")
        if args[1] == "list" and os.path.exists(at):
            print(1)
        elif args[1] in ("create", "edit"):
            subprocess.run(["cp", opt("-F")[0], at], check=True)
        elif args[1] == "close":
            os.unlink(at)
    elif args[0] == "api":
        i, method = args[-1] if args[-1].startswith("repos/") else [x for x in args if x.startswith("repos/")][0], opt("-X")[0]
        i = i.rsplit("/", 1)[1]
        name = load().get(i, {}).get("name")
        if method == "DELETE":
            call(f"DELETE {name}", lambda how: delete(i))
        else:
            to = opt("-f")[0].removeprefix("name=")
            call(f"PATCH {name} -> {to}", lambda how: rename(i, to))
    else:
        fail(f"fake gh: {args}")


class PCs(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name = self.path.rsplit("/", 1)[1]
        i = [i for i, x in load().items() if x["name"] == name and x["state"] == "uploaded"]
        self.send_response(200 if i else 404)
        data = b""
        if i:
            with open(f"{D}/{i[0]}", "rb") as f:
                data = f.read()
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *a):
        pass


if os.path.basename(sys.argv[0]) == "gh":
    gh(sys.argv[1:])
else:
    http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), PCs).serve_forever()
