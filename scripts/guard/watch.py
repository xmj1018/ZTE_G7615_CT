#!/usr/bin/env python3
"""Watcher for fork build: poll run, push heartbeat/status to GitHub, report terminal.

This fork uses the mature Mr-Weik framework with our plugins pre-applied in
scripts/apply-plugins.sh. The watcher does NOT auto-modify source (to avoid
breaking the proven framework); it watches, pushes BUILD_STATUS.md, and reports
success/failure. If a fix is needed, apply it to apply-plugins.sh / workflow
and re-dispatch manually.
"""
import os, sys, json, time, subprocess
from datetime import datetime

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))          # fork repo root
sys.path.insert(0, HERE)
import gh_api

WORKFLOW = "build-g7615.yml"
STATE = os.path.join(HERE, "_watch_state.json")
LOG = os.path.join(HERE, "_watch.log")
POLL = 60
MAX_WAIT = 6 * 3600


def log(msg):
    line = "[%s] %s" % (datetime.now().strftime("%m-%d %H:%M:%S"), msg)
    print(line, flush=True)
    with open(LOG, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def load():
    if os.path.exists(STATE):
        try:
            return json.load(open(STATE, encoding="utf-8"))
        except Exception:
            pass
    return {"run_id": None, "done": False}


def save(s):
    json.dump(s, open(STATE, "w", encoding="utf-8"), ensure_ascii=False, indent=2)


def git(*args, check=False):
    r = subprocess.run(["git", *args], cwd=REPO, capture_output=True, text=True)
    if check and r.returncode != 0:
        raise RuntimeError("git %s: %s" % (" ".join(args), (r.stderr or r.stdout)[:300]))
    return (r.stdout or "").strip()


def push_status(run_id, status, conclusion, note=""):
    """Write BUILD_STATUS.md into the fork repo and push it."""
    now = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    tag = "✅ 编译成功，固件已上传 Releases" if conclusion == "success" \
          else ("🔴 编译失败" if conclusion else "🔄 编译中")
    body = "\n".join([
        "# G7615 完整版编译进度（fork / 自动更新）", "",
        "> 固件在本仓库 Releases 页下载。", "",
        "- 状态：**%s**" % tag,
        "- 编译任务：`%s`" % run_id,
        "- GitHub Actions：https://github.com/xmj1018/ZTE_G7615_CT/actions/runs/%s" % run_id,
        "- 更新时间：%s" % now,
        "- 说明：%s" % (note or ("- DTS PCIe/WOE 打开 + HONK+BTF + OAF + MaoFan + MT7916 无线")),
        "",
    ])
    with open(os.path.join(REPO, "BUILD_STATUS.md"), "w", encoding="utf-8") as f:
        f.write(body)
    git("add", "BUILD_STATUS.md")
    if git("diff", "--cached", "--quiet") == "":
        git("commit", "-m", "chore: watcher status (%s)" % (conclusion or status))
        git("push", "origin", "HEAD:main", check=True)
        log("  status pushed to GitHub")


def main():
    s = load()
    rid = s.get("run_id")
    if not rid:
        runs = gh_api.workflow_runs(WORKFLOW, 5).get("workflow_runs", [])
        if runs and runs[0].get("status") in ("in_progress", "queued"):
            rid = runs[0]["id"]
        else:
            r = gh_api.dispatch(WORKFLOW, ref="main",
                               inputs={"with_wifi": "true", "upload_release": "true"})
            log("dispatched new run: %s" % r)
            time.sleep(10)
            runs = gh_api.workflow_runs(WORKFLOW, 5).get("workflow_runs", [])
            rid = runs[0]["id"] if runs else None
        s["run_id"] = rid
        save(s)

    log("watching run %s" % rid)
    waited = 0
    last_status = None
    while waited < MAX_WAIT:
        try:
            d = gh_api.run_detail(rid)
            status = d.get("status")
            concl = d.get("conclusion")
            if status != last_status or waited % 600 == 0:
                log("  run %s status=%s conclusion=%s" % (rid, status, concl))
                last_status = status
                try:
                    push_status(rid, status, concl)
                except Exception as e:
                    log("  WARN push_status failed: %s" % e)
            if status == "completed":
                log("TERMINAL: conclusion=%s" % concl)
                if concl == "success":
                    rels = gh_api.releases(5)
                    for rel in rels:
                        log("  RELEASE: %s (%d assets)" % (
                            rel.get("tag_name"), len(rel.get("assets", []))))
                        for a in rel.get("assets", []):
                            log("    - %s  %.1f MB" % (
                                a["name"], a["size"] / 1048576))
                s["done"] = True
                s["conclusion"] = concl
                save(s)
                push_status(rid, status, concl, note="已完成，去 Releases 下载 g7615 固件")
                log("DONE")
                return
            time.sleep(POLL)
            waited += POLL
        except Exception as e:
            log("  ERROR poll: %s" % e)
            time.sleep(POLL)
            waited += POLL
    log("TIMEOUT waiting run %s" % rid)


if __name__ == "__main__":
    main()
