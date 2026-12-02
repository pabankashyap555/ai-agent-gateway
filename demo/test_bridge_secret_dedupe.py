"""C0.2 check (bug 2 follow-up): a secret already reported in a session is not reported again.

_SEEN_SECRETS exists so AiSOC gets ONE secret-in-prompt alert per secret per
session, not one per message. The bug 2 fix must not break that. AiSOC is UP the
whole time: loop 1 flags the secret (r1); loop 2's new message in the same
session (r2) must NOT be flagged again.

Run:  python3 demo/test_bridge_secret_dedupe.py
"""
import os
import sys
from datetime import datetime, timedelta, timezone

os.environ.setdefault("GATEWAY_ADMIN_KEY", "gk_test")
os.environ.setdefault("AISOC_INGEST_TOKEN", "test")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gateway_to_aisoc as bridge  # noqa: E402

NOW = datetime.now(timezone.utc)
CALLS = [
    (1, {"request_id": "r1", "session_id": "s1", "timestamp": bridge._iso(NOW - timedelta(seconds=2)), "model": "claude-sonnet", "status_code": 200}),
    (2, {"request_id": "r2", "session_id": "s1", "timestamp": bridge._iso(NOW - timedelta(seconds=1)), "model": "claude-sonnet", "status_code": 200}),
]
delivered = {}
loop = [1]


class StopTest(Exception):
    pass


def fake_llm_logs(since):
    return [dict(c) for n, c in CALLS if n <= loop[0]]


def fake_redacted_kinds(request_id):
    return ["aws_key_id"]


def fake_send(connector_type, events, *, dry_run):
    for e in events:
        if e.get("event_type") == "ai_model_call":
            delivered[e["request_id"]] = e
    return True


def fake_sleep(_s):
    loop[0] += 1
    if loop[0] > 2:
        raise StopTest


bridge.lookup_names = lambda: ({}, {})
bridge.fetch_access_logs = lambda since: []
bridge.fetch_llm_logs = fake_llm_logs
bridge.redacted_kinds = fake_redacted_kinds
bridge.send = fake_send
bridge.time.sleep = fake_sleep

sys.argv = ["gateway_to_aisoc.py", "--since", "5m", "--interval", "0", "--no-docker-logs"]
try:
    bridge.main()
except StopTest:
    pass

r1 = delivered.get("r1", {})
r2 = delivered.get("r2", {})
if r1.get("prompt_secret_kinds") and r2 and not r2.get("prompt_secret_kinds"):
    print("PASS: secret reported once (r1), not again for the next message in the same session (r2).")
    sys.exit(0)
if not r1.get("prompt_secret_kinds"):
    print("FAIL: the first message with the secret (r1) was not flagged.")
elif not r2:
    print("FAIL: the second model call (r2) never reached AiSOC.")
else:
    print("FAIL: the same secret was reported again for r2 (duplicate alert).")
sys.exit(1)