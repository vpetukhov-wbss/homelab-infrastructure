#!/usr/bin/env python3
"""Round trips through LocalStack's S3, SQS, Lambda and EventBridge, from wherever this runs.

Usage: python3 scripts/localstack-smoke.py [ENDPOINT]     (default http://10.44.0.4:4566)

- S3: a bucket, an object written and read back.
- SQS: a queue, a message sent and received.
- Lambda: a Python function invoked directly; it answers and also writes to a queue.
- EventBridge: one event on the default bus, matched by a rule with two targets, the
  queue and the function. Both must deliver.

Standard library only, so it runs on any node as it is. LocalStack does not check
signatures, but it reads the service and region from the Authorization header, so each
request carries a well-formed header with a dummy signature. Everything it creates is
deleted again. The first Lambda run on a fresh LocalStack pulls the Python runtime image,
which can take a few minutes. Exits non-zero on the first step that fails.
"""
import base64
import datetime
import io
import json
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import zipfile

REGION = "eu-central-1"
ACCOUNT = "000000000000"
RUNTIME = "python3.12"

# The function answers with what it got and also puts it on a queue, so a run started by
# EventBridge leaves a trace. Inside LocalStack, boto3 reaches LocalStack by itself.
FUNCTION_CODE = '''
import json, os, boto3
def handler(event, context):
    boto3.client("sqs").send_message(
        QueueUrl=os.environ["QUEUE_URL"],
        MessageBody=json.dumps({"from": "lambda", "event": event}))
    return {"echo": event}
'''


class LocalStack:
    def __init__(self, endpoint):
        self.endpoint = endpoint.rstrip("/")

    def request(self, method, path, service, data=None, headers=None, timeout=15):
        day = datetime.date.today().strftime("%Y%m%d")
        all_headers = {
            "Authorization": f"AWS4-HMAC-SHA256 Credential=test/{day}/{REGION}/{service}/aws4_request, "
                             "SignedHeaders=host, Signature=0",
            # urllib would label any body as a form, and S3 would then not read it as XML.
            "Content-Type": "application/octet-stream",
        }
        all_headers.update(headers or {})
        req = urllib.request.Request(self.endpoint + path, data=data, method=method, headers=all_headers)
        with urllib.request.urlopen(req, timeout=timeout) as response:
            return response.read().decode()

    def query(self, service, action, **params):
        """The SQS query protocol: a form in, XML out."""
        form = urllib.parse.urlencode(dict(params, Action=action, Version="2012-11-05")).encode()
        return self.request("POST", "/", service, form,
                            {"Content-Type": "application/x-www-form-urlencoded"})

    def target(self, target, payload):
        """The JSON protocol of EventBridge (service name "events")."""
        body = self.request("POST", "/", "events", json.dumps(payload).encode(),
                            {"Content-Type": "application/x-amz-json-1.1", "X-Amz-Target": target})
        return json.loads(body or "{}")

    def rest(self, method, path, payload=None, timeout=15):
        """The REST-JSON protocol of Lambda."""
        data = None if payload is None else json.dumps(payload).encode()
        body = self.request(method, path, "lambda", data, {"Content-Type": "application/json"}, timeout)
        return json.loads(body) if body else {}


def receive(ls, queue, wanted, seconds=60):
    """Collect message bodies from the queue until `wanted` says they are complete."""
    bodies = []
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        xml = ls.query("sqs", "ReceiveMessage", QueueUrl=queue, WaitTimeSeconds="5",
                       MaxNumberOfMessages="10")
        for body, handle in re.findall(r"<Body>(.*?)</Body>.*?<ReceiptHandle>(.*?)</ReceiptHandle>", xml, re.S):
            bodies.append(body.replace("&quot;", '"').replace("&amp;", "&"))
            ls.query("sqs", "DeleteMessage", QueueUrl=queue, ReceiptHandle=handle)
        if wanted(bodies):
            break
    return bodies


def check_s3(ls, name):
    text = f"hello from {name}"
    location = (f'<CreateBucketConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                f"<LocationConstraint>{REGION}</LocationConstraint></CreateBucketConfiguration>")
    ls.request("PUT", f"/{name}", "s3", location.encode())
    try:
        ls.request("PUT", f"/{name}/hello.txt", "s3", text.encode())
        got = ls.request("GET", f"/{name}/hello.txt", "s3")
        ls.request("DELETE", f"/{name}/hello.txt", "s3")
    finally:
        ls.request("DELETE", f"/{name}", "s3")
    if got != text:
        raise AssertionError(f"S3: wrote {text!r}, read {got!r}")
    print(f"OK   S3           bucket {name}: object written, read back, deleted")


def check_sqs(ls, queue, name):
    text = f"hello from {name}"
    ls.query("sqs", "SendMessage", QueueUrl=queue, MessageBody=text)
    bodies = receive(ls, queue, lambda b: text in b, seconds=15)
    if text not in bodies:
        raise AssertionError(f"SQS: sent {text!r}, received {bodies!r}")
    print(f"OK   SQS          queue {queue}: message sent and received")


def check_lambda(ls, queue, name):
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, "w") as z:
        z.writestr("index.py", FUNCTION_CODE)
    function = ls.rest("POST", "/2015-03-31/functions", {
        "FunctionName": name, "Runtime": RUNTIME, "Handler": "index.handler",
        "Role": f"arn:aws:iam::{ACCOUNT}:role/smoke",
        "Code": {"ZipFile": base64.b64encode(archive.getvalue()).decode()},
        "Environment": {"Variables": {"QUEUE_URL": queue}},
        "Timeout": 30,
    })
    deadline = time.monotonic() + 600       # the first run pulls the runtime image
    state = function.get("State")
    while state != "Active" and time.monotonic() < deadline:
        time.sleep(5)
        state = ls.rest("GET", f"/2015-03-31/functions/{name}")["Configuration"].get("State")
    if state != "Active":
        raise AssertionError(f"Lambda: the function stayed {state}")
    started = time.monotonic()
    answer = ls.rest("POST", f"/2015-03-31/functions/{name}/invocations", {"probe": name}, timeout=180)
    if answer != {"echo": {"probe": name}}:
        raise AssertionError(f"Lambda: invoked with {{'probe': {name!r}}}, answered {answer!r}")
    bodies = receive(ls, queue, lambda b: any('"from": "lambda"' in x for x in b), seconds=30)
    if not any('"from": "lambda"' in x for x in bodies):
        raise AssertionError(f"Lambda: answered, but wrote nothing to the queue: {bodies!r}")
    print(f"OK   Lambda       {RUNTIME} function {name}: answered in {time.monotonic() - started:.1f}s "
          "and wrote to the queue")
    return function["FunctionArn"]


def check_eventbridge(ls, queue, function_arn, name):
    queue_arn = f"arn:aws:sqs:{REGION}:{ACCOUNT}:{name}"
    ls.target("AWSEvents.PutRule", {"Name": name, "EventPattern": json.dumps({"source": [f"smoke.{name}"]})})
    try:
        ls.target("AWSEvents.PutTargets", {"Rule": name, "Targets": [
            {"Id": "queue", "Arn": queue_arn}, {"Id": "function", "Arn": function_arn}]})
        result = ls.target("AWSEvents.PutEvents", {"Entries": [{
            "Source": f"smoke.{name}", "DetailType": "smoke", "Detail": json.dumps({"probe": name})}]})
        if result.get("FailedEntryCount"):
            raise AssertionError(f"EventBridge: PutEvents failed: {result!r}")

        def both(bodies):
            direct = [b for b in bodies if '"from": "lambda"' not in b and f"smoke.{name}" in b]
            via_lambda = [b for b in bodies if '"from": "lambda"' in b and f"smoke.{name}" in b]
            return direct and via_lambda
        bodies = receive(ls, queue, both, seconds=90)
        if not both(bodies):
            raise AssertionError(f"EventBridge: expected the event from the queue target and from the "
                                 f"function, got {bodies!r}")
    finally:
        ls.target("AWSEvents.RemoveTargets", {"Rule": name, "Ids": ["queue", "function"]})
        ls.target("AWSEvents.DeleteRule", {"Name": name})
    print(f"OK   EventBridge  rule {name}: the event reached the queue and the function")


def main():
    if len(sys.argv) > 1 and sys.argv[1] in ("-h", "--help"):
        print(__doc__)
        return 0
    ls = LocalStack(sys.argv[1] if len(sys.argv) > 1 else "http://10.44.0.4:4566")
    name = "smoke-" + uuid.uuid4().hex[:8]

    check_s3(ls, name)
    queue = re.search(r"<QueueUrl>(.*?)</QueueUrl>", ls.query("sqs", "CreateQueue", QueueName=name)).group(1)
    try:
        check_sqs(ls, queue, name)
        function_arn = check_lambda(ls, queue, name)
        check_eventbridge(ls, queue, function_arn, name)
    finally:
        try:
            ls.rest("DELETE", f"/2015-03-31/functions/{name}")
        except urllib.error.HTTPError:
            pass                            # never created
        ls.query("sqs", "DeleteQueue", QueueUrl=queue)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except urllib.error.HTTPError as exc:
        print(f"FAIL {exc}: {exc.read().decode(errors='replace')[:400]}")
    except (OSError, AssertionError, KeyError, AttributeError) as exc:
        print(f"FAIL {exc}")
    sys.exit(1)
