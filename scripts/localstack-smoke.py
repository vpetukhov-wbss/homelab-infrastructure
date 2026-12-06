#!/usr/bin/env python3
"""An S3 and an SQS round trip against LocalStack, from wherever this runs.

Usage: python3 scripts/localstack-smoke.py [ENDPOINT]     (default http://10.44.0.4:4566)

Standard library only, so it runs on any node as it is. LocalStack does not check
signatures, but it reads the service and region from the Authorization header, so each
request carries a well-formed header with a dummy signature. Everything it creates is
deleted again. Exits non-zero on the first step that fails.
"""
import datetime
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid

REGION = "eu-central-1"


def call(endpoint, method, path, service, data=None, form=None):
    day = datetime.date.today().strftime("%Y%m%d")
    headers = {
        "Authorization": f"AWS4-HMAC-SHA256 Credential=test/{day}/{REGION}/{service}/aws4_request, "
                         "SignedHeaders=host, Signature=0"
    }
    if form is not None:
        data = urllib.parse.urlencode(dict(form, Version="2012-11-05")).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    elif data is not None:
        # urllib would label any body as a form, and S3 would then not read it as XML.
        headers["Content-Type"] = "application/octet-stream"
    request = urllib.request.Request(endpoint + path, data=data, method=method, headers=headers)
    with urllib.request.urlopen(request, timeout=15) as response:
        return response.read().decode()


def main():
    if len(sys.argv) > 1 and sys.argv[1] in ("-h", "--help"):
        print(__doc__)
        return 0
    endpoint = (sys.argv[1] if len(sys.argv) > 1 else "http://10.44.0.4:4566").rstrip("/")
    name = "smoke-" + uuid.uuid4().hex[:8]
    text = f"hello from {name}"

    # Outside us-east-1, S3 wants the region in the request body as well.
    location = (f'<CreateBucketConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                f"<LocationConstraint>{REGION}</LocationConstraint></CreateBucketConfiguration>")
    call(endpoint, "PUT", f"/{name}", "s3", data=location.encode())
    call(endpoint, "PUT", f"/{name}/hello.txt", "s3", data=text.encode())
    got = call(endpoint, "GET", f"/{name}/hello.txt", "s3")
    call(endpoint, "DELETE", f"/{name}/hello.txt", "s3")
    call(endpoint, "DELETE", f"/{name}", "s3")
    if got != text:
        print(f"FAIL S3: wrote {text!r}, read {got!r}")
        return 1
    print(f"OK   S3   bucket {name}: object written, read back, deleted")

    body = call(endpoint, "POST", "/", "sqs", form={"Action": "CreateQueue", "QueueName": name})
    queue = re.search(r"<QueueUrl>(.*?)</QueueUrl>", body).group(1)
    try:
        call(endpoint, "POST", "/", "sqs",
             form={"Action": "SendMessage", "QueueUrl": queue, "MessageBody": text})
        body = call(endpoint, "POST", "/", "sqs",
                    form={"Action": "ReceiveMessage", "QueueUrl": queue, "WaitTimeSeconds": "2"})
    finally:
        call(endpoint, "POST", "/", "sqs", form={"Action": "DeleteQueue", "QueueUrl": queue})
    if f"<Body>{text}</Body>" not in body:
        print(f"FAIL SQS: sent {text!r}, received {body[:200]!r}")
        return 1
    print(f"OK   SQS  queue {queue}: message sent, received, queue deleted")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except urllib.error.HTTPError as exc:
        print(f"FAIL {exc}: {exc.read().decode(errors='replace')[:300]}")
        sys.exit(1)
    except OSError as exc:
        print(f"FAIL {exc}")
        sys.exit(1)
