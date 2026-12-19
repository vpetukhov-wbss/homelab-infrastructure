#!/usr/bin/env python3
"""Bring a running Seq to the state the homelab declares, and check that it holds.

Role seq installs this as /usr/local/sbin/seq-reconcile and runs it as root:

    python3 -I /usr/local/sbin/seq-reconcile < spec.json

The spec is JSON on stdin, so that no secret is ever on a command line. Every step reads first and
writes only on a difference, so a second run changes nothing. It prints one line per step, starting
with "ok:", "changed:" or "note:", and never a secret. It exits 0 when Seq is as declared and 1 with
"FAILED: ..." on stderr when it is not.

Spec:
  ui, ingest        base URLs of the UI/API port and of the ingestion port
  admin_password    the admin's password, used once, to create the automation key
  automation_token  the token of the key this tool works with (every permission)
  backup_token      the token of the key that takes the nightly backup (the System permission only)
  sources           source name -> token of its ingest key (the Ingest permission only)
  settings          setting name -> wanted value
  signal            {title, levels}: the signal that selects the events the shorter rule deletes
  retention         [{data_source, days, signal}]: signal is true for the rule that deletes that signal's events
"""
import json
import secrets
import sys
import urllib.error
import urllib.request

AUTOMATION_TITLE = "ansible"
AUTOMATION_PERMISSIONS = ["Ingest", "Read", "Write", "Project", "Organization", "System"]
BACKUP_TITLE = "backup"
BACKUP_PERMISSIONS = ["System"]
INGEST_TITLE_PREFIX = "ingest-"
INGEST_PERMISSIONS = ["Ingest"]
SESSION_COOKIE = "Seq-Session"

# No proxy: the addresses are the node's own.
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


class Failed(Exception):
    """Seq is not as declared, or did not answer as expected."""


def ok(text):
    print(f"ok: {text}")


def changed(text):
    print(f"changed: {text}")


def note(text):
    print(f"note: {text}")


def call(method, url, token=None, body=None, raw=None, headers=None):
    """One request. Returns (status, response headers, parsed JSON or None); a status is never an exception."""
    request_headers = {"Accept": "application/json"}
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        request_headers["Content-Type"] = "application/json"
    if raw is not None:
        data, request_headers["Content-Type"] = raw
    if token:
        request_headers["X-Seq-ApiKey"] = token
    request_headers.update(headers or {})
    request = urllib.request.Request(url, data=data, method=method, headers=request_headers)
    try:
        with OPENER.open(request, timeout=30) as response:
            status, response_headers, content = response.status, response.headers, response.read()
    except urllib.error.HTTPError as error:
        status, response_headers, content = error.code, error.headers, error.read()
    except OSError as error:
        raise Failed(f"{method} {url}: no answer ({error})") from error
    try:
        parsed = json.loads(content) if content else None
    except ValueError:
        parsed = None
    return status, response_headers, parsed


def require(status, wanted, what, parsed=None):
    """Fail, with the server's own words (they hold no secret), unless the status is the wanted one."""
    if status != wanted:
        detail = parsed.get("Error") if isinstance(parsed, dict) else None
        raise Failed(f"{what}: Seq answered {status}" + (f" ({detail})" if detail else ""))


def same(left, right):
    return type(left) is type(right) and left == right


def key_body(title, permissions, token, application):
    properties = [{"Name": "Application", "Value": application}] if application else []
    return {
        "Title": title,
        "AssignedPermissions": permissions,
        "InputSettings": {"AppliedProperties": properties, "UseServerTimestamps": False},
        "Token": token,
    }


def declared_keys(spec):
    """The keys the role manages, besides the automation key: one for the backup and one per source."""
    keys = [{"title": BACKUP_TITLE, "token": spec["backup_token"], "permissions": BACKUP_PERMISSIONS, "application": None}]
    for source, token in sorted(spec["sources"].items()):
        keys.append({"title": f"{INGEST_TITLE_PREFIX}{source}", "token": token,
                     "permissions": INGEST_PERMISSIONS, "application": source})
    return keys


def ensure_automation_key(ui, spec):
    token = spec["automation_token"]
    status, _, _ = call("GET", f"{ui}/api/apikeys", token)
    if status == 200:
        ok(f"the key '{AUTOMATION_TITLE}' works")
        return
    require(status, 401, "reading the keys with the automation key")
    # The first run, or the key was deleted: sign in as the admin and create it with the vault's token.
    status, headers, parsed = call("POST", f"{ui}/api/users/login",
                                   body={"Username": "admin", "Password": spec["admin_password"]})
    if status == 400:
        raise Failed("Seq refused the admin password of the vault. Seq keeps the password of its first start and "
                     "ignores the vault's later ones (docs/runbooks/seq.md, 'Lost admin password')")
    require(status, 200, "signing in as admin", parsed)
    cookie = next((value.split(";", 1)[0] for value in headers.get_all("Set-Cookie") or []
                   if value.startswith(f"{SESSION_COOKIE}=")), None)
    csrf = (parsed or {}).get("CsrfToken")
    if not cookie or not csrf:
        raise Failed("Seq's sign-in answered without a session cookie and a CSRF token")
    # The session cookie is Secure (the canonical address is https) and this is plain HTTP over the
    # overlay, so the request carries it by hand.
    session = {"Cookie": cookie, "X-Seq-CsrfToken": csrf}
    status, _, parsed = call("POST", f"{ui}/api/apikeys", headers=session,
                             body=key_body(AUTOMATION_TITLE, AUTOMATION_PERMISSIONS, token, None))
    require(status, 201, f"creating the key '{AUTOMATION_TITLE}'", parsed)
    status, _, _ = call("POST", f"{ui}/api/users/logout", headers=session)
    if status >= 300:
        note(f"the admin's session was not closed (Seq answered {status}); it ends by itself")
    status, _, _ = call("GET", f"{ui}/api/apikeys", token)
    require(status, 200, "reading the keys with the new automation key")
    changed(f"created the key '{AUTOMATION_TITLE}' with the vault's token")


def check_authentication_is_on(ui, token):
    status, _, parsed = call("GET", f"{ui}/api/settings/IsAuthenticationEnabled", token)
    require(status, 200, "reading IsAuthenticationEnabled", parsed)
    if parsed.get("Value") is not True:
        raise Failed("Seq runs without authentication")
    ok("authentication is on")


def ensure_settings(ui, token, wanted):
    for name, value in wanted.items():
        status, _, parsed = call("GET", f"{ui}/api/settings/{name}", token)
        require(status, 200, f"reading the setting {name}", parsed)
        current = parsed.get("Value")
        if same(current, value):
            ok(f"{name} is {value!r}")
            continue
        # Seq reads a setting by its name and writes it by its id, which is the name in lower case.
        status, _, parsed = call("PUT", f"{ui}/api/settings/setting-{name.lower()}", token,
                                 body={"Name": name, "Value": value})
        require(status, 200, f"setting {name}", parsed)
        if not same(parsed.get("Value"), value):
            raise Failed(f"setting {name}: Seq answered {parsed.get('Value')!r}, not {value!r}")
        changed(f"{name}: {current!r} -> {value!r}")


def ensure_signal(ui, token, wanted):
    """Returns the id of the signal that selects what the shorter retention rule deletes."""
    strict = "@Level in [" + ", ".join(f"'{level}'" for level in wanted["levels"]) + "]"
    status, _, signals = call("GET", f"{ui}/api/signals?shared=true", token)
    require(status, 200, "reading the signals", signals)
    found = [signal for signal in signals if signal["Title"] == wanted["title"]]
    if len(found) > 1:
        raise Failed(f"{len(found)} signals are titled '{wanted['title']}'")
    if found:
        filters = found[0]["Filters"]
        if len(filters) != 1 or filters[0]["Filter"] != strict or filters[0]["DescriptionIsExcluded"]:
            raise Failed(f"the signal '{wanted['title']}' was changed, and a retention rule deletes the events it "
                         f"selects. Its filter must be: {strict}")
        ok(f"the signal '{wanted['title']}' selects {strict}")
        return found[0]["Id"]
    status, _, parsed = call("POST", f"{ui}/api/signals", token, body={
        "Title": wanted["title"],
        "Description": None,
        "Filters": [{"Description": None, "DescriptionIsExcluded": False, "Filter": strict, "FilterNonStrict": None}],
        "Columns": [],
        # Protected: only a user with the Project permission may change or delete what a rule depends on.
        "IsProtected": True,
        "IsIndexSuppressed": False,
        "Grouping": "None",
        "ExplicitGroupName": None,
    })
    require(status, 201, f"creating the signal '{wanted['title']}'", parsed)
    changed(f"created the signal '{wanted['title']}': {strict}")
    return parsed["Id"]


def ensure_retention(ui, token, wanted, signal_id):
    def fingerprint(data_source, retention_time, removed):
        return (data_source, retention_time, json.dumps(removed, sort_keys=True))

    rules = []
    for rule in wanted:
        removed = {"Kind": "Signal", "SignalId": signal_id} if rule["signal"] else None
        rules.append((rule, removed, fingerprint(rule["data_source"], f"{rule['days']}.00:00:00", removed)))
    status, _, existing = call("GET", f"{ui}/api/retentionpolicies", token)
    require(status, 200, "reading the retention policies", existing)
    present = {fingerprint(p["DataSource"], p["RetentionTime"], p.get("RemovedSignalExpression")): p for p in existing}
    for rule, removed, key in rules:
        what = (f"{rule['data_source']} {rule['days']} days, "
                + ("the signal's events" if rule["signal"] else "all events"))
        if key in present:
            ok(f"retention: {what}")
            continue
        status, _, parsed = call("POST", f"{ui}/api/retentionpolicies", token, body={
            "RetentionTime": f"{rule['days']}.00:00:00",
            "RemovedSignalExpression": removed,
            "DataSource": rule["data_source"],
        })
        require(status, 201, f"creating the retention rule ({what})", parsed)
        changed(f"retention: {what}")
    declared = {key for _, _, key in rules}
    extra = [p for key, p in present.items() if key not in declared]
    if extra:
        # Seq deletes what any one rule selects, so a rule nobody declared may delete more than was decided.
        raise Failed("retention rules the role does not declare: "
                     + ", ".join(f"{p['Id']} ({p['DataSource']}, {p['RetentionTime']})" for p in extra)
                     + ". Delete them in Seq (Settings, Retention), or declare them in the role")


def ensure_keys(ui, token, declared):
    status, _, keys = call("GET", f"{ui}/api/apikeys", token)
    require(status, 200, "reading the keys", keys)
    by_title = {}
    for key in keys:
        by_title.setdefault(key["Title"], []).append(key)
    for want in declared:
        title = want["title"]
        found = by_title.get(title, [])
        if len(found) > 1:
            raise Failed(f"{len(found)} keys are titled '{title}'")
        if not found:
            status, _, parsed = call("POST", f"{ui}/api/apikeys", token,
                                     body=key_body(title, want["permissions"], want["token"], want["application"]))
            require(status, 201, f"creating the key '{title}'", parsed)
            changed(f"created the key '{title}' ({','.join(want['permissions'])})")
            continue
        key = found[0]
        if key["TokenPrefix"] != want["token"][:4]:
            # A token cannot be changed in place.
            raise Failed(f"the key '{title}' ({key['Id']}) has another token than the vault's. Delete it in Seq "
                         "(Settings, API keys) and run the role again: it is created again with the vault's token, "
                         "and its clients keep working")
        properties = [(p["Name"], p["Value"]) for p in key["InputSettings"]["AppliedProperties"]]
        wanted_properties = [("Application", want["application"])] if want["application"] else []
        settings = key["InputSettings"]
        differences = []
        if sorted(key["AssignedPermissions"]) != sorted(want["permissions"]):
            differences.append("permissions " + ",".join(key["AssignedPermissions"]))
        if properties != wanted_properties:
            differences.append(f"applied properties {properties}")
        if settings.get("MinimumLevel") or any((settings.get("Filter") or {}).values()):
            differences.append("a level or a filter that drops events")
        if not differences:
            ok(f"the key '{title}' is as declared")
            continue
        # The token stays: a key is updated with a null token.
        status, _, parsed = call("PUT", f"{ui}/api/apikeys/{key['Id']}", token, body={
            "Id": key["Id"], **key_body(title, want["permissions"], None, want["application"])})
        require(status, 200, f"correcting the key '{title}'", parsed)
        changed(f"corrected the key '{title}' (was: {'; '.join(differences)})")
    managed = {AUTOMATION_TITLE} | {want["title"] for want in declared}
    for key in keys:
        if key["Title"] not in managed and not key.get("IsDefault"):
            note(f"the key '{key['Title']}' ({key['Id']}) is not declared in the role; it holds "
                 + (",".join(key["AssignedPermissions"]) or "no permission"))


def check_what_each_key_may_do(spec, declared):
    ui, ingest = spec["ui"], spec["ingest"]
    empty_protobuf = (b"", "application/x-protobuf")
    otlp = f"{ingest}/ingest/otlp/v1/logs"
    for want in declared:
        who = f"the key '{want['title']}'"
        # An empty OTLP request is accepted for a key that may ingest, and writes nothing.
        if "Ingest" in want["permissions"]:
            status, _, _ = call("POST", otlp, want["token"], raw=empty_protobuf)
            require(status, 200, f"ingesting with {who}")
        if "System" in want["permissions"]:
            status, _, _ = call("GET", f"{ui}/api/settings/BackupsToKeep", want["token"])
            require(status, 200, f"reading a setting with {who}")
        # Neither kind may read the keys or the events.
        for path in ("/api/apikeys", "/api/events?count=1"):
            status, _, _ = call("GET", f"{ui}{path}", want["token"])
            require(status, 403, f"reading {path.split('?')[0]} with {who}")
    ok(f"each declared key does what it is for and nothing else ({len(declared)} keys)")
    status, _, _ = call("POST", otlp, raw=empty_protobuf)
    require(status, 401, "ingesting without a key")
    status, _, _ = call("POST", otlp, secrets.token_hex(16), raw=empty_protobuf)
    require(status, 401, "ingesting with a key Seq does not know")
    status, _, _ = call("GET", f"{ui}/api/apikeys")
    require(status, 401, "reading the keys without a key")
    status, _, _ = call("GET", f"{ingest}/api/apikeys", spec["automation_token"])
    require(status, 404, "reaching the API on the ingestion port")
    ok("no key and an unknown key are refused, and the ingestion port serves no API")


def main():
    spec = json.load(sys.stdin)
    ui = spec["ui"]
    token = spec["automation_token"]
    declared = declared_keys(spec)
    try:
        ensure_automation_key(ui, spec)
        check_authentication_is_on(ui, token)
        ensure_settings(ui, token, spec["settings"])
        signal_id = ensure_signal(ui, token, spec["signal"])
        ensure_retention(ui, token, spec["retention"], signal_id)
        ensure_keys(ui, token, declared)
        check_what_each_key_may_do(spec, declared)
    except Failed as error:
        print(f"FAILED: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
