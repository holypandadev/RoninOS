#!/usr/bin/python3
"""Runs the jobs of a workflow here, near enough to how GitHub does, for the tests that ask what each job gets.

    run-workflow.py <workflow.yml> <state dir> <event name> [--failed]

Each job has an empty folder of its own (<state>/jobs/<job>) and nothing of another's but its outputs and the
artifacts it uploads and downloads (<state>/artifacts/<name>). A step gets only the environment the workflow
gives it. checkout copies <state>/checkout; <state>/bin comes first in PATH; <state>/secrets/<NAME> holds each
secret and <state>/context.json what github.event and inputs say. --failed is "Re-run failed jobs": those that did not pass and the ones after them.
What each step said goes to <state>/log, each job's result to <state>/results.json (printed too).
Only what these workflows use of the language is read: anything else stops it.
"""
import json, os, re, shutil, subprocess, sys

STATUS = r"\b(always|cancelled|failure|success)\(\)"


def lines_of(path):
    return open(path).read().split("\n")


def plain(v):
    v = v.strip()
    if v.startswith("[") and v.endswith("]"):
        return [plain(x) for x in v[1:-1].split(",") if x.strip()]
    if len(v) > 1 and v[0] == v[-1] and v[0] in "'\"":
        return v[1:-1]
    return {"{}": {}, "true": True, "false": False}.get(v, v)


def uncomment(v):
    return re.sub(r"(^|\s)#.*$", "", v).rstrip() if not re.match(r"""^(['"]).*\1$""", v) else v


def yaml(ls, i, ind):
    """The mapping or list that starts at line i, indented by ind: (it, the line after it)."""
    out = None
    while i < len(ls):
        l = ls[i]
        if not l.strip() or l.lstrip().startswith("#"):
            i += 1
            continue
        n = len(l) - len(l.lstrip())
        if n < ind:
            break
        if l.lstrip().startswith("- "):
            out = [] if out is None else out
            item = l.lstrip()[2:]
            if re.match(r"[\w-]+:(\s|$)", item):
                ls[i] = " " * (n + 2) + item
                v, i = yaml(ls, i, n + 2)
            else:
                v, i = plain(uncomment(item)), i + 1
            out.append(v)
            continue
        m = re.match(r"\s*([\w-]+|\"[^\"]*\"):\s*(.*)$", l)
        if not m:
            sys.exit(f"cannot read line {i + 1}: {l}")
        out = {} if out is None else out
        key, v = m[1].strip('"'), uncomment(m[2])
        i += 1
        if v in ("|", ">-"):
            block = []
            while i < len(ls) and (not ls[i].strip() or len(ls[i]) - len(ls[i].lstrip()) > n):
                block.append(ls[i])
                i += 1
            cut = min(len(b) - len(b.lstrip()) for b in block if b.strip())
            block = [b[cut:] for b in block]
            out[key] = "\n".join(block).rstrip("\n") + "\n" if v == "|" else " ".join(b.strip() for b in block).strip()
        elif v:
            out[key] = plain(v)
        else:
            j = i
            while j < len(ls) and (not ls[j].strip() or ls[j].lstrip().startswith("#")):
                j += 1
            m2 = len(ls[j]) - len(ls[j].lstrip()) if j < len(ls) else 0
            if j < len(ls) and (m2 > n or (m2 == n and ls[j].lstrip().startswith("- "))):
                out[key], i = yaml(ls, j, m2)
            else:
                out[key] = None
    return out, i


class Run:
    def __init__(self, workflow, state, event):
        self.jobs = yaml(lines_of(workflow), 0, 0)[0]["jobs"]
        self.state, self.event, self.results = os.path.abspath(state), event, {}
        c = f"{self.state}/context.json"
        self.context = json.load(open(c)) if os.path.exists(c) else {}
        self.log = open(f"{self.state}/log", "a")

    def value(self, name, job, steps):
        """github.x, inputs.x, needs.job.result, steps.id.outputs.x, secrets.X; "" when there is none, as GitHub has it."""
        p = name.split(".")
        if p[0] == "github":
            return {"github.repository": "holypandadev/RoninOS", "github.event_name": self.event, "github.token": "t", **self.context}.get(name, "")
        if p[0] == "inputs":
            return self.context.get(name, "")
        if p[0] == "secrets":
            f = f"{self.state}/secrets/{p[1]}"
            return open(f).read() if os.path.exists(f) else ""
        if p[0] == "needs":
            names = self.needs(job)
            if p[1] == "*":
                return [self.results[n]["result"] for n in names]
            if p[1] not in names:
                sys.exit(f"{job} reads {name} and does not need {p[1]}")
            r = self.results[p[1]]
            return r["result"] if p[2] == "result" else r["outputs"].get(p[3], "")
        if p[0] == "steps":
            s = steps.get(p[1], {})
            return s.get("outcome", "") if p[2] == "outcome" else s.get("outputs", {}).get(p[3], "")
        sys.exit(f"does not know {name}")

    def needs(self, job):
        n = self.jobs[job].get("needs") or []
        return [n] if isinstance(n, str) else n

    def before(self, job):
        """every job before it, not just the ones it names: success() asks for all of them"""
        return {a for n in self.needs(job) for a in {n} | self.before(n)}

    def expr(self, text, job, steps, ok):
        strings = []
        text = re.sub(r"'[^']*'", lambda m: strings.append(m[0]) or f"\0{len(strings) - 1}\0", text)
        text = re.sub(STATUS, lambda m: str({"always": True, "cancelled": False, "failure": not ok, "success": ok}[m[1]]), text)
        text = re.sub(r"\b(?:github|inputs|needs|steps|secrets)(?:\.[\w*-]+)+", lambda m: repr(self.value(m[0], job, steps)), text)
        text = text.replace("&&", " and ").replace("||", " or ")
        text = re.sub(r"!(?!=)", " not ", text)
        text = re.sub("\0(\\d+)\0", lambda m: strings[int(m[1])], text)
        return eval(text.strip(), {"__builtins__": {}, "contains": lambda a, b: b in a, "format": lambda f, *a: f.format(*a)})

    def fill(self, v, job, steps):
        return re.sub(r"\$\{\{(.*?)\}\}", lambda m: str(self.expr(m[1], job, steps, True)), str(v))

    def wanted(self, cond, job, steps, ok):
        cond = str(cond if cond is not None else "success()")
        cond = re.sub(r"^\s*\$\{\{(.*)\}\}\s*$", r"\1", cond)
        return bool(self.expr(cond, job, steps, ok)) and (ok or bool(re.search(STATUS, cond)))

    def step(self, job, s, d, n):
        env = {"PATH": f"{self.state}/bin:{os.environ['PATH']}", "HOME": f"{d}.home", "GITHUB_ACTIONS": "true", "GITHUB_REPOSITORY": "holypandadev/RoninOS",
               "GITHUB_SERVER_URL": "https://github.com", "GITHUB_RUN_ID": "1", "RUNNER_TEMP": f"{d}.tmp", "GITHUB_OUTPUT": f"{d}.out{n}",
               "STATE": self.state, "JOB": job, "RUNNER": str(os.getpid()),
               # what the job's token may do, for a stand-in of gh
               "CONTENTS": (self.jobs[job].get("permissions") or {}).get("contents", "none")}
        get = {k: self.fill(v, job, self.steps) for k, v in (s.get("with") or {}).items()}
        uses = (s.get("uses") or "").split("@")[0]
        if uses == "actions/checkout":
            shutil.copytree(f"{self.state}/checkout", d, symlinks=True, dirs_exist_ok=True)
        elif uses == "actions/download-artifact":
            a = f"{self.state}/artifacts/{get['name']}"
            if not os.path.isdir(a):
                return f"no artifact {get['name']}", {}
            shutil.copytree(a, f"{d}/{get['path']}", symlinks=True, dirs_exist_ok=True)
        elif uses == "actions/upload-artifact":
            a, src = f"{self.state}/artifacts/{get['name']}", f"{d}/{get['path']}"
            if not os.path.isdir(src) or not os.listdir(src):
                return f"nothing in {get['path']}", {}
            if os.path.isdir(a):
                if get.get("overwrite") != "True":
                    return f"there is an artifact {get['name']} already", {}
                shutil.rmtree(a)
            shutil.copytree(src, a, symlinks=True)
        elif uses:
            sys.exit(f"does not know the action {uses}")
        else:
            env.update({k: self.fill(v, job, self.steps) for k, v in (s.get("env") or {}).items()})
            r = subprocess.run(["bash", "-e", "-c", self.fill(s["run"], job, self.steps)], cwd=d, env=env, stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            self.log.write(r.stdout)
            out = {}
            if os.path.exists(env["GITHUB_OUTPUT"]):
                out = dict(l.split("=", 1) for l in open(env["GITHUB_OUTPUT"]).read().splitlines())
            return (f"exit {r.returncode}" if r.returncode else ""), out
        return "", {}

    def job(self, name):
        j, ok, self.steps = self.jobs[name], True, {}
        before = all(self.results[a]["result"] == "success" for a in self.before(name))
        if not self.wanted(j.get("if"), name, {}, before):
            return {"result": "skipped", "outputs": {}}
        d = f"{self.state}/jobs/{name}"
        for x in (d, f"{d}.home", f"{d}.tmp"):
            shutil.rmtree(x, ignore_errors=True)
            os.makedirs(x)
        for n, s in enumerate(j["steps"]):
            title = s.get("name") or s.get("uses")
            if not self.wanted(s.get("if"), name, self.steps, ok):
                continue
            self.log.write(f"== {name}: {title}\n")
            self.log.flush()
            if os.path.exists(f"{d}.out{n}"):
                os.unlink(f"{d}.out{n}")
            why, out = self.step(name, s, d, n)
            if s.get("id"):
                self.steps[s["id"]] = {"outcome": "failure" if why else "success", "outputs": out}
            if why:
                self.log.write(f"== {name}: {title}: failed: {why}\n")
                ok = ok and s.get("continue-on-error") is True
        outputs = {k: self.fill(v, name, self.steps) for k, v in (j.get("outputs") or {}).items()}
        return {"result": "success" if ok else "failure", "outputs": outputs}

    def run(self, failed_only):
        keep = {}
        if failed_only:
            keep = json.load(open(f"{self.state}/results.json"))
            again = {n for n, r in keep.items() if r["result"] == "failure"}
            keep = {n: r for n, r in keep.items() if n not in again and not self.before(n) & again}
        todo = list(self.jobs)
        while todo:
            name = next(n for n in todo if not set(self.needs(n)) & set(todo))
            todo.remove(name)
            self.results[name] = keep.get(name) or self.job(name)
        with open(f"{self.state}/results.json", "w") as f:
            json.dump(self.results, f, indent=1)
        print(" ".join(f"{n}={r['result']}" for n, r in self.results.items()))


if __name__ == "__main__":
    if len(sys.argv) not in (4, 5):
        sys.exit(__doc__)
    Run(*sys.argv[1:4]).run(sys.argv[4:] == ["--failed"])
