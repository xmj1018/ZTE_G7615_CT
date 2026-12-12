#!/usr/bin/env python3
"""GitHub API helper using git-credential token (no gh CLI needed)."""
import subprocess, urllib.request, urllib.error, ssl, json, sys, time

CTX = ssl.create_default_context()
_OWNER = "xmj1018"
_REPO = "ZTE_G7615_CT"
_API = "https://api.github.com"

_cache_tok = None


def token():
    global _cache_tok
    if _cache_tok:
        return _cache_tok
    out = subprocess.run(
        ["git", "credential", "fill"],
        input="protocol=https\nhost=github.com\n\n",
        capture_output=True, text=True,
    ).stdout
    for line in out.splitlines():
        if line.startswith("password="):
            _cache_tok = line.split("=", 1)[1]
            return _cache_tok
    raise RuntimeError("no github token from git credential")


def api(path, method="GET", data=None, raw=False, accept=None, timeout=40, retries=3):
    """Return parsed JSON (or bytes if raw). Retries on transient 5xx/network."""
    url = _API + path
    headers = {
        "Authorization": "Bearer " + token(),
        "Accept": accept or "application/vnd.github+json",
        "User-Agent": "wb-g7615-build-guard",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    body = json.dumps(data).encode() if data is not None else None
    last = None
    for i in range(retries):
        try:
            req = urllib.request.Request(url, data=body, method=method, headers=headers)
            with urllib.request.urlopen(req, timeout=timeout, context=CTX) as r:
                b = r.read()
                return b if raw else (json.loads(b) if b else {})
        except urllib.error.HTTPError as e:
            last = e
            code = e.code
            if code in (502, 503, 504, 429):
                time.sleep(3 * (i + 1))
                continue
            # 404/422 etc are not transient -> raise with body
            eb = ""
            try:
                eb = e.read().decode("utf-8", "replace")[:600]
            except Exception:
                pass
            raise RuntimeError("HTTP %d %s %s" % (code, path, eb))
        except Exception as e:
            last = e
            time.sleep(3 * (i + 1))
    raise RuntimeError("api failed %s: %r" % (path, last))


def workflow_runs(workflow_file, per_page=10):
    return api("/repos/%s/%s/actions/workflows/%s/runs?per_page=%d"
               % (_OWNER, _REPO, workflow_file, per_page))


def dispatch(workflow_file, ref="main", inputs=None):
    data = {"ref": ref}
    if inputs:
        data["inputs"] = inputs
    return api("/repos/%s/%s/actions/workflows/%s/dispatches"
               % (_OWNER, _REPO, workflow_file), method="POST", data=data)


def run_detail(run_id):
    return api("/repos/%s/%s/actions/runs/%d" % (_OWNER, _REPO, run_id))


def run_jobs(run_id):
    return api("/repos/%s/%s/actions/runs/%d/jobs?per_page=100" % (_OWNER, _REPO, run_id))


def run_logs(run_id):
    """Download full run log zip (bytes)."""
    return api("/repos/%s/%s/actions/runs/%d/logs" % (_OWNER, _REPO, run_id),
               raw=True, accept="application/vnd.github+json", timeout=120)


def cancel_run(run_id):
    return api("/repos/%s/%s/actions/runs/%d/cancel" % (_OWNER, _REPO, run_id),
               method="POST")


def releases(per_page=20):
    return api("/repos/%s/%s/releases?per_page=%d" % (_OWNER, _REPO, per_page))


def download_url(asset_url):
    """Fetch asset via its API url with octet-stream accept -> bytes."""
    return api(asset_url.replace(_API, ""), raw=True,
               accept="application/octet-stream", timeout=600, retries=2)


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "check"
    if cmd == "check":
        rs = workflow_runs("ZWRT-G7615V1.yml", 5)
        for r in rs.get("workflow_runs", []):
            print(r["id"], r["status"], r.get("conclusion"), r["created_at"], r["display_title"])
    elif cmd == "dispatch":
        dispatch("ZWRT-G7615V1.yml")
        print("dispatched")
