"""LangGraph incident pipeline: gather -> analyze -> guard.

The graph only *decides*. Execution happens later, after human approval in Slack
(or AUTO_APPROVE for demos), which keeps the agent auditable.
"""

from __future__ import annotations

import logging
from typing import Literal, TypedDict

from langgraph.graph import END, START, StateGraph
from pydantic import BaseModel, Field

from .clients import ArgoCD, Prometheus
from .config import Settings

log = logging.getLogger("sentinel.graph")

Action = Literal["abort_rollout", "restart", "none"]


class RCA(BaseModel):
    summary: str = Field(description="One-sentence incident summary for on-call")
    root_cause: str = Field(description="Most likely root cause, grounded in the evidence")
    evidence: list[str] = Field(description="Specific facts from the evidence that support the root cause")
    action: Action = Field(description="abort_rollout if a canary is bad; restart if pods are stuck; else none")
    confidence: float = Field(ge=0, le=1)


class IncidentState(TypedDict, total=False):
    alert: dict
    cluster: str
    service: str
    app: str
    evidence: dict
    rca: dict
    decision: dict


SYSTEM_PROMPT = """You are Sentinel, an SRE agent for a Kubernetes platform running on EKS, GKE and AKS,
deployed by Argo CD with Argo Rollouts canaries. Given an alert and evidence, find the most likely
root cause. Only use facts present in the evidence. Prefer `abort_rollout` when a Rollout is
Progressing/Degraded and errors began with a new revision. Choose `none` when unsure."""


def _heuristic_rca(state: IncidentState) -> RCA:
    """Deterministic fallback when no LLM is configured (tests, offline demos)."""
    name = state["alert"].get("labels", {}).get("alertname", "")
    resources = state["evidence"].get("unhealthy", [])
    rollout_bad = any(r["kind"] == "Rollout" for r in resources)
    if "ErrorRate" in name or "Latency" in name:
        return RCA(
            summary=f"{state['service']} on {state['cluster']}: {name}",
            root_cause="SLO breach right after a new revision; bad canary is the likely cause",
            evidence=[f"alert {name} firing", f"{len(resources)} unhealthy resources"],
            action="abort_rollout",
            confidence=0.8 if rollout_bad else 0.65,
        )
    if "CrashLoop" in name or "NotReady" in name:
        return RCA(summary=f"{state['service']} pods unhealthy on {state['cluster']}",
                   root_cause="Pods failing readiness/crash-looping", evidence=[name],
                   action="restart", confidence=0.6)
    return RCA(summary=name, root_cause="unknown", evidence=[], action="none", confidence=0.2)


def build_graph(settings: Settings, argocd: ArgoCD, prom: Prometheus, llm=None):
    async def gather(state: IncidentState) -> IncidentState:
        labels = state["alert"].get("labels", {})
        cluster = labels.get("cluster", "unknown")
        service = labels.get("service", labels.get("app", "api"))
        app = f"{service}-{cluster}"  # ApplicationSet naming convention
        evidence: dict = {"alert": state["alert"]}

        async def safe(key, coro):
            try:
                evidence[key] = await coro
            except Exception as exc:  # noqa: BLE001 — evidence is best-effort, never fail the pipeline
                evidence[key] = f"unavailable: {exc.__class__.__name__}"

        if argocd.enabled:
            await safe("app", argocd.app(app))
            await safe("unhealthy", argocd.unhealthy_resources(app))
            await safe("events", argocd.events(app))
        await safe("error_rate", prom.query(cluster, (
            f'sum(rate(http_requests_total{{status=~"5..",service="{service}"}}[5m]))'
            f' / sum(rate(http_requests_total{{service="{service}"}}[5m]))')))
        await safe("p95", prom.query(cluster, (
            'histogram_quantile(0.95, sum by (le) (rate('
            f'http_request_duration_seconds_bucket{{service="{service}"}}[5m])))')))
        if not isinstance(evidence.get("unhealthy"), list):
            evidence["unhealthy"] = []
        return {"cluster": cluster, "service": service, "app": app, "evidence": evidence}

    async def analyze(state: IncidentState) -> IncidentState:
        if llm is None:
            rca = _heuristic_rca(state)
        else:
            structured = llm.with_structured_output(RCA)
            rca = await structured.ainvoke([
                ("system", SYSTEM_PROMPT),
                ("user", (f"Cluster: {state['cluster']}\nArgo CD app: {state['app']}\n"
                          f"Evidence (JSON):\n{state['evidence']}")),
            ])
        return {"rca": rca.model_dump()}

    async def guard(state: IncidentState) -> IncidentState:
        """Policy layer: the LLM proposes, policy disposes."""
        rca = state["rca"]
        action = rca["action"]
        reason = "ok"
        if rca["confidence"] < settings.min_confidence:
            action, reason = "none", f"confidence {rca['confidence']:.2f} < {settings.min_confidence}"
        target = {"kind": "Rollout", "group": "argoproj.io", "version": "v1alpha1",
                  "name": state["service"], "namespace": "apps"}
        return {"decision": {"action": action, "reason": reason, "target": target}}

    g = StateGraph(IncidentState)
    g.add_node("gather", gather)
    g.add_node("analyze", analyze)
    g.add_node("guard", guard)
    g.add_edge(START, "gather")
    g.add_edge("gather", "analyze")
    g.add_edge("analyze", "guard")
    g.add_edge("guard", END)
    return g.compile()
