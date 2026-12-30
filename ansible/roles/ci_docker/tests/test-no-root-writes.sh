#!/bin/bash
# Offline guard for the containment of the rootless design. Jobs hold the account's daemon socket
# and can plant symlinks in any path the account owns, so a root-run task that creates, chowns or
# follows a path there would turn a job into root-owned files. Checks:
#   1. no file/copy/template/lineinfile/stat task of the role touches the account's tree
#      (home, data root, the runner volume) except the one `file` task on the home itself;
#   2. every shell or command task that chowns or chmods runs as the account;
#   3. the shell snippets that handle the runner credential refuse a symlink (planted in scratch).
# Usage: tests/test-no-root-writes.sh   (needs python3 with yaml on PATH)
set -Eeuo pipefail
[ "${1:-}" != "--help" ] || { sed -n '2,10p' "$0"; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 -I - "$here" "$work" <<'PY'
import glob, os, re, subprocess, sys, yaml
here, work = sys.argv[1:3]
FS = ("file", "copy", "template", "lineinfile", "blockinfile", "replace", "stat", "unarchive", "fetch")
TREE = re.compile(r"ci_docker_home|ci_docker_data_root|ci_docker_runner_mount")
bad = []

def walk(tasks):
    for t in tasks or []:
        for k in ("block", "rescue", "always"):
            if k in t:
                yield from walk(t[k])
        yield t

def mod(t):
    return next((k.split(".")[-1] for k in t if k.startswith("ansible.builtin.")), None)

for f in sorted(glob.glob(here + "/tasks/*.yml")):
    base = os.path.basename(f)
    for t in walk(yaml.safe_load(open(f))):
        m, name = mod(t), t.get("name", "?")
        body = t.get("ansible.builtin." + str(m)) if m else None
        if m in FS and isinstance(body, dict):
            target = str(body.get("path") or body.get("dest") or "")
            if TREE.search(target) and not (base == "prep.yml" and name == "Keep its home private"):
                bad.append("%s: '%s' writes or stats %s as root" % (base, name, target))
            if body.get("follow") is True:
                bad.append("%s: '%s' follows symlinks explicitly" % (base, name))
        if m in ("command", "shell"):
            text = yaml.safe_dump(t)
            if re.search(r"\b(chown|chmod|install -[a-z]*[og])\b", text) and not re.search(r"ci_docker_as_ci|runuser", text):
                bad.append("%s: '%s' chowns or chmods without running as the account" % (base, name))
        # root-owned user units and config only: no task may place anything under the account's .config
        if re.search(r"\.config/", yaml.safe_dump(t)) and m in FS:
            bad.append("%s: '%s' writes into the account's ~/.config" % (base, name))

# 3. the credential snippets, against a planted symlink
scripts = {}
for f in ("runner.yml", "assert_runner.yml", "github_start.yml"):
    for t in walk(yaml.safe_load(open(here + "/tasks/" + f))):
        for k, v in (t.get("vars") or {}).items():
            scripts[k] = str(v).replace("\n", " ").strip()
def sh(script, path):
    return subprocess.run(["sh", "-c", script, "sh", path], capture_output=True, text=True)
target = work + "/target"; open(target, "w").write("x"); os.chmod(target, 0o644)
link = work + "/link"; os.symlink(target, link)
plain = work + "/plain"; open(plain, "w").write("x"); os.chmod(plain, 0o644)
reg = scripts["ci_docker_registered_script"]
if sh(reg, link).stdout.strip() != "symlink": bad.append("registered check does not report a symlink")
if sh(reg, work + "/none").stdout.strip() != "no": bad.append("registered check: absent is not 'no'")
if sh(reg, plain).stdout.strip() != "yes": bad.append("registered check: file is not 'yes'")
mode = scripts["ci_docker_runner_mode_script"]
r = sh(mode, link)
if r.returncode == 0 or oct(os.stat(target).st_mode & 0o777) != "0o644": bad.append("mode fix followed a symlink or accepted it")
r = sh(mode, plain)
if "changed" not in r.stdout or oct(os.stat(plain).st_mode & 0o777) != "0o600": bad.append("mode fix did not tighten a plain file")
# The GitHub registration check asks docker for the volume's directory: a stub answers with a planted one.
gh = scripts["ci_docker_github_registered_script"]
os.mkdir(work + "/bin")
open(work + "/bin/docker", "w").write('#!/bin/sh\necho "%s/vol"\n' % work); os.chmod(work + "/bin/docker", 0o755)
os.environ["PATH"] = work + "/bin:" + os.environ["PATH"]
for kind, want in (("link", "symlink"), ("none", "no"), ("plain", "yes")):
    d = work + "/vol"
    subprocess.run(["rm", "-rf", d]); os.mkdir(d)
    if kind == "link": os.symlink(target, d + "/.runner")
    if kind == "plain": open(d + "/.runner", "w").write("x")
    got = subprocess.run(["sh", "-c", gh, "sh", "vol", "fmt"], capture_output=True, text=True).stdout.strip()
    if got != want: bad.append("github registered check: %s gave %r" % (kind, got))
st = scripts["ci_docker_stat_script"]
if sh(st, link).stdout.strip() != "absent": bad.append("assert stat script accepted a symlink")

for b in bad:
    print("FAIL " + b)
if not bad:
    print("ok   no root-run task touches the account's tree; the credential snippets refuse a symlink")
sys.exit(1 if bad else 0)
PY
