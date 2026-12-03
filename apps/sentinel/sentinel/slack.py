from __future__ import annotations

import hashlib
import hmac
import logging
import time

import httpx

log = logging.getLogger("sentinel.slack")


def verify_signature(secret: str, timestamp: str, body: bytes, signature: str) -> bool:
    """Slack request signing v0. Rejects replays older than 5 minutes."""
    if not (secret and timestamp and signature):
        return False
    try:
        if abs(time.time() - int(timestamp)) > 300:
            return False
    except ValueError:
        return False
    base = f"v0:{timestamp}:".encode() + body
    expected = "v0=" + hmac.new(secret.encode(), base, hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, signature)


def incident_blocks(incident: dict) -> list[dict]:
    rca, d = incident["rca"], incident["decision"]
    blocks = [
        {"type": "header", "text": {"type": "plain_text", "text": f"🚨 {rca['summary']}"[:150]}},
        {"type": "section", "fields": [
            {"type": "mrkdwn", "text": f"*Cluster*\n{incident['cluster']}"},
            {"type": "mrkdwn", "text": f"*Argo CD app*\n{incident['app']}"},
            {"type": "mrkdwn", "text": f"*Proposed action*\n`{d['action']}`"},
            {"type": "mrkdwn", "text": f"*Confidence*\n{rca['confidence']:.0%}"},
        ]},
        {"type": "section", "text": {"type": "mrkdwn", "text": f"*Root cause*\n{rca['root_cause']}"}},
    ]
    if rca.get("evidence"):
        blocks.append({"type": "context", "elements": [
            {"type": "mrkdwn", "text": "• " + "\n• ".join(rca["evidence"][:5])}]})
    if d["action"] != "none":
        blocks.append({"type": "actions", "elements": [
            {"type": "button", "style": "danger", "action_id": "approve", "value": incident["id"],
             "text": {"type": "plain_text", "text": f"Approve {d['action']}"}},
            {"type": "button", "action_id": "reject", "value": incident["id"],
             "text": {"type": "plain_text", "text": "Reject"}},
        ]})
    return blocks


class Slack:
    def __init__(self, token: str, channel: str):
        self.enabled = bool(token)
        self.channel = channel
        self._client = httpx.AsyncClient(
            base_url="https://slack.com/api", headers={"Authorization": f"Bearer {token}"}, timeout=10)

    async def post_incident(self, incident: dict) -> None:
        if not self.enabled:
            log.info("slack disabled; incident %s", incident["id"])
            return
        r = await self._client.post("/chat.postMessage", json={
            "channel": self.channel, "text": incident["rca"]["summary"], "blocks": incident_blocks(incident)})
        body = r.json()
        if not body.get("ok"):
            log.error("slack error: %s", body.get("error"))

    async def reply(self, response_url: str, text: str) -> None:
        if response_url:
            await self._client.post(response_url, json={"replace_original": False, "text": text})
