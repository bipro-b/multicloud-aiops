"""Sentinel: Alertmanager webhook -> LangGraph RCA -> Slack approval -> Argo CD action."""

from __future__ import annotations

import hmac
import json
import logging
import time
import uuid
from contextlib import asynccontextmanager
from urllib.parse import parse_qs

from fastapi import BackgroundTasks, FastAPI, HTTPException, Request
from fastapi.responses import PlainTextResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, generate_latest

from .clients import ArgoCD, Prometheus
from .config import Settings
from .config import settings as default_settings
from .graph import build_graph
from .slack import Slack, verify_signature

logging.basicConfig(level=logging.INFO, format='{"level":"%(levelname)s","logger":"%(name)s","msg":"%(message)s"}')
log = logging.getLogger("sentinel")

INCIDENTS = Counter("sentinel_incidents_total", "Incidents analyzed", ["cluster", "action"])
ACTIONS = Counter("sentinel_actions_total", "Remediations executed", ["action", "outcome"])


def _make_llm(model: str):
    if not model:
        return None
    from langchain.chat_models import init_chat_model
    return init_chat_model(model, temperature=0)


def create_app(settings: Settings = default_settings, llm=None) -> FastAPI:
    argocd = ArgoCD(settings.argocd_url, settings.argocd_token, settings.argocd_verify_tls)
    prom = Prometheus(settings.prometheus_urls)
    slack = Slack(settings.slack_bot_token, settings.slack_channel)
    graph = build_graph(settings, argocd, prom, llm if llm is not None else _make_llm(settings.llm_model))

    # In-memory store keeps the starter simple. Swap for Postgres (CloudNativePG) for HA.
    incidents: dict[str, dict] = {}
    seen: dict[str, float] = {}

    @asynccontextmanager
    async def lifespan(_: FastAPI):
        log.info("sentinel up (dry_run=%s, auto_approve=%s, llm=%s)",
                 settings.dry_run, settings.auto_approve, settings.llm_model or "heuristic")
        yield

    app = FastAPI(title="sentinel", lifespan=lifespan)
    app.state.incidents = incidents

    async def execute(incident: dict, approved_by: str) -> str:
        d = incident["decision"]
        action = {"abort_rollout": "abort", "restart": "restart"}.get(d["action"])
        if not action:
            return "nothing to execute"
        if settings.dry_run or not argocd.enabled:
            incident["status"] = "executed(dry-run)"
            ACTIONS.labels(d["action"], "dry_run").inc()
            return f"DRY_RUN: would `{action}` {d['target']['kind']}/{d['target']['name']} in {incident['app']}"
        try:
            t = d["target"]
            await argocd.run_action(incident["app"], kind=t["kind"], name=t["name"], namespace=t["namespace"],
                                    group=t["group"], version=t["version"], action=action)
            incident["status"] = "executed"
            ACTIONS.labels(d["action"], "success").inc()
            return f"✅ `{action}` executed on {incident['app']} (approved by {approved_by})"
        except Exception as exc:
            incident["status"] = "failed"
            ACTIONS.labels(d["action"], "error").inc()
            log.exception("action failed")
            return f"❌ `{action}` failed: {exc}"

    async def investigate(alert: dict) -> None:
        state = await graph.ainvoke({"alert": alert})
        incident = {
            "id": uuid.uuid4().hex[:12], "created_at": time.time(), "status": "awaiting_approval",
            "cluster": state["cluster"], "app": state["app"], "service": state["service"],
            "rca": state["rca"], "decision": state["decision"],
            "alertname": alert.get("labels", {}).get("alertname"),
        }
        incidents[incident["id"]] = incident
        INCIDENTS.labels(incident["cluster"], incident["decision"]["action"]).inc()
        log.info("incident %s: %s", incident["id"], json.dumps(incident["decision"]))
        if incident["decision"]["action"] == "none":
            incident["status"] = "no_action"
        elif settings.auto_approve:
            incident["result"] = await execute(incident, "auto-approve")
        await slack.post_incident(incident)

    @app.get("/healthz")
    async def healthz():
        return {"status": "ok"}

    @app.get("/readyz")
    async def readyz():
        return {"status": "ready"}

    @app.get("/metrics")
    async def metrics():
        return PlainTextResponse(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    @app.get("/incidents")
    async def list_incidents():
        return sorted(incidents.values(), key=lambda i: i["created_at"], reverse=True)[:50]

    @app.post("/alerts")
    async def alerts(payload: dict, request: Request, background: BackgroundTasks):
        """Alertmanager webhook receiver (webhook_configs)."""
        if settings.alert_webhook_token:
            supplied = request.headers.get("Authorization", "").removeprefix("Bearer ")
            if not hmac.compare_digest(supplied, settings.alert_webhook_token):
                raise HTTPException(401, "bad token")
        now = time.time()
        for k in [k for k, t in seen.items() if now - t > settings.dedupe_ttl_s]:
            seen.pop(k, None)
        queued = 0
        for alert in payload.get("alerts", []):
            fp = alert.get("fingerprint") or json.dumps(alert.get("labels", {}), sort_keys=True)
            if alert.get("status") != "firing" or fp in seen:
                continue
            seen[fp] = now
            background.add_task(investigate, alert)
            queued += 1
        return {"queued": queued}

    @app.post("/slack/actions")
    async def slack_actions(request: Request):
        body = await request.body()
        if not verify_signature(settings.slack_signing_secret,
                                request.headers.get("X-Slack-Request-Timestamp", ""), body,
                                request.headers.get("X-Slack-Signature", "")):
            raise HTTPException(401, "bad signature")
        payload = json.loads(parse_qs(body.decode())["payload"][0])
        act = payload["actions"][0]
        incident = incidents.get(act["value"])
        if not incident:
            return {"text": "incident not found (expired?)"}
        if incident["status"] != "awaiting_approval":
            return {"text": f"already handled: {incident['status']}"}
        user = payload.get("user", {}).get("username", "unknown")
        if act["action_id"] == "reject":
            incident["status"] = "rejected"
            text = f"Rejected by {user}"
        else:
            text = await execute(incident, user)
        incident["result"] = text
        await slack.reply(payload.get("response_url", ""), text)
        return {"ok": True}

    return app


app = create_app()
