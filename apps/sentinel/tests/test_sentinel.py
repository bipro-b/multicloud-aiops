import hashlib
import hmac
import json
import time
from urllib.parse import urlencode

from fastapi.testclient import TestClient

from sentinel.config import Settings
from sentinel.main import create_app
from sentinel.slack import verify_signature

SECRET = "test-secret"


def make_client(**overrides):
    s = Settings(llm_model="", argocd_url="", argocd_token="", prometheus_urls={},
                 slack_bot_token="", slack_signing_secret=SECRET, dry_run=True, **overrides)
    app = create_app(s)
    return app, TestClient(app)


def alert(name="ApiHighErrorRate", fp="abc"):
    return {"status": "firing", "fingerprint": fp,
            "labels": {"alertname": name, "cluster": "gcp", "service": "api", "severity": "critical"},
            "annotations": {"summary": "5xx > 5%"}}


def sign(body: bytes, ts: str) -> str:
    return "v0=" + hmac.new(SECRET.encode(), f"v0:{ts}:".encode() + body, hashlib.sha256).hexdigest()


def test_alert_creates_incident_with_rollback_proposal():
    _, c = make_client()
    r = c.post("/alerts", json={"alerts": [alert()]})
    assert r.json() == {"queued": 1}
    inc = c.get("/incidents").json()[0]
    assert inc["app"] == "api-gcp"
    assert inc["decision"]["action"] == "abort_rollout"
    assert inc["status"] == "awaiting_approval"


def test_duplicate_alerts_are_deduped():
    _, c = make_client()
    c.post("/alerts", json={"alerts": [alert()]})
    assert c.post("/alerts", json={"alerts": [alert()]}).json() == {"queued": 0}


def test_low_confidence_is_blocked_by_guard():
    _, c = make_client(min_confidence=0.95)
    c.post("/alerts", json={"alerts": [alert()]})
    inc = c.get("/incidents").json()[0]
    assert inc["decision"]["action"] == "none"
    assert inc["status"] == "no_action"


def test_slack_approval_executes_in_dry_run():
    app, c = make_client()
    c.post("/alerts", json={"alerts": [alert()]})
    inc_id = c.get("/incidents").json()[0]["id"]
    payload = {"actions": [{"action_id": "approve", "value": inc_id}], "user": {"username": "bipro"}}
    body = urlencode({"payload": json.dumps(payload)}).encode()
    ts = str(int(time.time()))
    r = c.post("/slack/actions", content=body, headers={
        "X-Slack-Request-Timestamp": ts, "X-Slack-Signature": sign(body, ts),
        "Content-Type": "application/x-www-form-urlencoded"})
    assert r.status_code == 200
    assert app.state.incidents[inc_id]["status"] == "executed(dry-run)"


def test_slack_rejects_bad_signature():
    _, c = make_client()
    r = c.post("/slack/actions", content=b"payload=%7B%7D",
               headers={"X-Slack-Request-Timestamp": str(int(time.time())), "X-Slack-Signature": "v0=bad"})
    assert r.status_code == 401


def test_alert_webhook_requires_token_when_configured():
    _, c = make_client(alert_webhook_token="s3cret")
    assert c.post("/alerts", json={"alerts": [alert()]}).status_code == 401
    ok = c.post("/alerts", json={"alerts": [alert()]}, headers={"Authorization": "Bearer s3cret"})
    assert ok.json() == {"queued": 1}


def test_signature_rejects_replay():
    ts = str(int(time.time()) - 600)
    assert not verify_signature(SECRET, ts, b"x", sign(b"x", ts))
