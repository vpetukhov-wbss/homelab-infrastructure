#!/bin/bash
# Offline test of the GitHub runner files: the rendered compose file, the entry script and the
# registration script (the token travels on stdin and never in argv). No host and no GitHub is
# contacted. Usage: tests/test-github-runner.sh   (needs ansible and docker compose)
# shellcheck disable=SC2016,SC2034,SC2329  # the check bodies are single-quoted on purpose (eval'd)
set -Eeuo pipefail
[ "${1:-}" != "--help" ] || { sed -n '2,4p' "$0"; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
repo=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{out,state,home,bin}
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# --- the compose file ---------------------------------------------------------------------
cat > "$work/render.yml" <<YML
---
- hosts: localhost
  gather_facts: false
  connection: local
  tasks:
    - ansible.builtin.include_vars: {file: $here/defaults/main.yml}
    - ansible.builtin.include_vars: {file: $here/vars/main.yml}
    - ansible.builtin.include_vars: {file: $repo/inventory/group_vars/all/images.yml}
    - ansible.builtin.template: {src: $here/templates/github-compose.yml.j2, dest: $work/out/docker-compose.yml}
YML
ansible-playbook -i localhost, "$work/render.yml" -e '{"ci_docker_github_org": "o"}' >/dev/null 2>"$work/render.err" || { cat "$work/render.err"; exit 1; }
check "docker compose accepts the file" 'docker compose -f "$work/out/docker-compose.yml" config -q'
python3 -I - "$work/out/docker-compose.yml" "$repo/inventory/group_vars/all/images.yml" <<'PY' || fail=1
import sys, yaml
c = yaml.safe_load(open(sys.argv[1]))
pin = yaml.safe_load(open(sys.argv[2]))["ci_github_runner_image"]
bad = []
if sorted(c["services"]) != ["gh-runner-org"]:
    bad.append("services: %s" % sorted(c["services"]))
for n, s in c["services"].items():
    want = {"image": pin, "container_name": n, "network_mode": "host", "group_add": ["0"],
            "restart": "unless-stopped", "entrypoint": ["/bin/bash", "/config/entrypoint.sh"]}
    bad += ["%s: %s is %r" % (n, k, s.get(k)) for k, v in want.items() if s.get(k) != v]
    for k in ("privileged", "cap_add", "ports", "pid", "devices"):
        if k in s:
            bad.append("%s: has %s" % (n, k))
    vols = s["volumes"]
    if "%s-state:/state:ro" % n not in vols or not any(v.endswith("/config:/config:ro") for v in vols):
        bad.append("%s: state or config is not read-only: %s" % (n, vols))
    # A job's bind mounts work only if the daemon sees the work directory at the same path.
    work = "/var/lib/ci-docker/docker/volumes/%s-work/_data" % n
    plugin = "/usr/libexec/docker/cli-plugins/docker-compose:/usr/local/lib/docker/cli-plugins/docker-compose:ro"
    for v in ("%s-work:%s" % (n, work), plugin):
        if v not in vols:
            bad.append("%s: missing %s" % (n, v))
    for k, v in {"HOMELAB_WORK": work, "DOTNET_INSTALL_DIR": work + "/_dotnet", "NUGET_PACKAGES": work + "/_nuget"}.items():
        if s["environment"].get(k) != v:
            bad.append("%s: %s is %r" % (n, k, s["environment"].get(k)))
    socks = [v for v in vols if "docker.sock" in v]
    if socks != ["/run/user/1200/docker.sock:/var/run/docker.sock"]:
        bad.append("%s: socket mount %s" % (n, socks))
    env = s["environment"]
    if any("TOKEN" in k for k in env) or env.get("TESTCONTAINERS_RYUK_DISABLED") != "true":
        bad.append("%s: environment %s" % (n, sorted(env)))
if sorted(c["volumes"]) != ["gh-runner-org-state", "gh-runner-org-work"]:
    bad.append("volumes: %s" % sorted(c["volumes"]))
for b in bad:
    print("FAIL " + b)
print("ok   compose: daemon's host network, pinned image, same-path work volume, no token" if not bad else "")
sys.exit(1 if bad else 0)
PY

# --- the entry script ---------------------------------------------------------------------
sed "s#/state/#$work/state/#g; s#^cd /home/runner#cd $work/home#" "$here/files/gh-runner-entrypoint.sh" > "$work/entry.sh"
printf '#!/bin/sh\necho ran > %s/ran\n' "$work" > "$work/home/run.sh"; chmod +x "$work/home/run.sh"
printf '#!/bin/sh\nprintf "%%s " "$@" >> %s/sudo.argv\n' "$work" > "$work/bin/sudo"; chmod +x "$work/bin/sudo"
mkdir "$work/jobs"; export HOMELAB_WORK="$work/jobs" PATH="$work/bin:$PATH"
rc=0; bash "$work/entry.sh" 2>"$work/err" || rc=$?
check "unregistered: exits 1, says how to register, runs nothing" '[ "$rc" = 1 ] && grep -q github-runner-register "$work/err" && [ ! -e "$work/ran" ]'
for f in .runner .credentials .credentials_rsaparams; do echo "$f" > "$work/state/$f"; done
bash "$work/entry.sh"
check "registered: the credential is copied and run.sh starts" 'cmp -s "$work/state/.credentials" "$work/home/.credentials" && [ -e "$work/ran" ] && [ ! -e "$work/home/.runner_migrated" ]'
echo m > "$work/state/.runner_migrated"; rm "$work/ran"
bash "$work/entry.sh"
check "a migrated registration is copied too" '[ -e "$work/home/.runner_migrated" ] && [ -e "$work/ran" ]'
check "a writable work directory needs no sudo" '[ ! -e "$work/sudo.argv" ]'
chmod 555 "$work/jobs"; bash "$work/entry.sh"; chmod 755 "$work/jobs"
check "a root-owned work volume is given to the runner user" 'grep -qx -- "-n chown 1001:1001 $work/jobs " "$work/sudo.argv"'

# --- the registration script --------------------------------------------------------------
script=$(python3 -I -c '
import sys, yaml
for t in yaml.safe_load(open(sys.argv[1])):
    v = t.get("vars") or {}
    if "ci_docker_github_register_script" in v:
        print(v["ci_docker_github_register_script"]); break
' "$here/tasks/github_register.yml")
check "the registration script was found" '[ -n "$script" ]'
cat > "$work/home/config.sh" <<STUB
#!/bin/sh
printf '%s\n' "\$@" > "$work/config.argv"; printf '%s' "\$ACTIONS_RUNNER_INPUT_TOKEN" > "$work/config.token"
STUB
printf '#!/bin/sh\nprintf "%%s " "$@" > "%s/install.argv"\n' "$work" > "$work/bin/install"
chmod +x "$work/home/config.sh" "$work/bin/install"
token=AAAAFAKETOKEN0000000000000000
printf '%s\n' "$token" | bash -c "${script//\/home\/runner/$work\/home}" bash https://github.com/o node1-ci homelab,x /v/w/_data
check "config.sh gets the token from the environment" '[ "$(cat "$work/config.token")" = "$token" ]'
check "the token is not in config.sh argv" '! grep -q "$token" "$work/config.argv"'
check "unattended, replacing, with url, name, labels and work directory" '[ "$(tr "\n" " " < "$work/config.argv")" = "--unattended --replace --url https://github.com/o --name node1-ci --labels homelab,x --work /v/w/_data " ]'
check "only the credential goes to the volume, private to the runner user" 'grep -qx -- "-o 1001 -g 1001 -m 600 .runner .credentials .credentials_rsaparams /state/ " "$work/install.argv"'
# --- which runners may start ------------------------------------------------------------
# The task itself, from github_start.yml, fed with more entries than the one the role makes: site is
# registered for its url, studio for another one, docs has a credential but no record, api a record
# but no credential.
python3 -I - "$here/tasks/github_start.yml" "$here" "$work" <<'PY' || fail=1
import base64, json, sys, yaml
tasks = yaml.safe_load(open(sys.argv[1]))
note = next(t for t in tasks if t.get("name") == "Note the runners registered for their url")
note.pop("when", None)
entries = [{"name": n, "url": "https://github.com/o/" + n} for n in ("site", "studio", "docs", "api")]
credential = {"site": "yes", "studio": "yes", "docs": "yes", "api": "no"}
record = {"site": entries[0]["url"], "studio": "https://github.com/o/old", "api": entries[3]["url"]}
enc = lambda text: base64.b64encode(text.encode()).decode()
facts = {
    "ci_docker_github_runners": entries,
    "ci_docker_github_registered": {"results": [{"item": "gh-runner-" + n, "stdout": v} for n, v in credential.items()]},
    "ci_docker_github_records": {"results": [{"content": enc("gh-runner-%s %s\n" % (n, u))} for n, u in record.items()] + [{"failed": False}]},
}
json.dump(facts, open(sys.argv[3] + "/facts.json", "w"))
play = [{"hosts": "localhost", "connection": "local", "gather_facts": False, "tasks": [
    {"ansible.builtin.include_vars": {"file": sys.argv[2] + "/vars/main.yml"}},
    note,
    {"ansible.builtin.assert": {"that": [
        "ci_docker_github_ready == ['gh-runner-site']",
        "ci_docker_github_elsewhere | sort == ['gh-runner-docs', 'gh-runner-studio']",
    ], "fail_msg": "ready={{ ci_docker_github_ready }} elsewhere={{ ci_docker_github_elsewhere }}"}},
]}]
yaml.safe_dump(play, open(sys.argv[3] + "/select.yml", "w"), sort_keys=False)
PY
check "starts only what is registered for its url; the other credentials' containers go" \
  'ansible-playbook -i localhost, "$work/select.yml" -e "@$work/facts.json" >"$work/select.log" 2>&1 || { cat "$work/select.log"; false; }'

# --- which organisations get a runner -----------------------------------------------------
# The name and the three assert tasks from github_prepare.yml, with GitHub's answers faked.
python3 -I - "$here" "$work" <<'PY' || fail=1
import sys, yaml
here, work = sys.argv[1:]
tasks = yaml.safe_load(open(here + "/tasks/github_prepare.yml"))
gate = [t for t in tasks if t.get("name", "").startswith(("Check the organisation", "Refuse a "))]
assert len(gate) == 3, [t.get("name") for t in gate]
play = [{"hosts": "localhost", "connection": "local", "gather_facts": False, "tasks": [
    {"ansible.builtin.include_vars": {"file": here + "/vars/main.yml"}},
    {"ansible.builtin.assert": {"that": ["ci_docker_github_containers == (['gh-runner-org'] if ci_docker_github_org else [])"]}},
] + gate}]
yaml.safe_dump(play, open(work + "/gate.yml", "w"), sort_keys=False)
PY
gate() { ansible-playbook -i localhost, "$work/gate.yml" -e "$1" >"$work/gate.log" 2>&1; }
check "the profile repository .github alone does not count" \
  'gate "{\"ci_docker_github_org\": \"my-org\", \"ci_docker_github_visibility\": {\"status\": 200, \"json\": [{\"name\": \".github\"}]}}"'
check "but another public repository beside it does" \
  '! gate "{\"ci_docker_github_org\": \"my-org\", \"ci_docker_github_visibility\": {\"status\": 200, \"json\": [{\"name\": \".github\"}, {\"name\": \"shown\"}]}}" && grep -q shown "$work/gate.log"'
check "an organisation without public repositories passes" \
  'gate "{\"ci_docker_github_org\": \"my-org\", \"ci_docker_github_visibility\": {\"status\": 200, \"json\": []}}"'
check "a public repository in it is refused by name" \
  '! gate "{\"ci_docker_github_org\": \"my-org\", \"ci_docker_github_visibility\": {\"status\": 200, \"json\": [{\"name\": \"shown\"}]}}" && grep -q "PUBLIC repositories" "$work/gate.log" && grep -q shown "$work/gate.log"'
check "a personal account or an unknown name is refused" \
  '! gate "{\"ci_docker_github_org\": \"someone\", \"ci_docker_github_visibility\": {\"status\": 404, \"json\": {\"message\": \"Not Found\"}}}" && grep -q "not a GitHub organisation" "$work/gate.log"'
check "a url instead of the name is refused" \
  '! gate "{\"ci_docker_github_org\": \"https://github.com/my-org\", \"ci_docker_github_visibility\": {\"status\": 200, \"json\": []}}" && grep -q "not a url" "$work/gate.log"'
exit "$fail"
