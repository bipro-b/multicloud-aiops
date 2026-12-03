"""Thin async clients for Argo CD and Prometheus.

Argo CD is the single control plane: it already holds credentials for EKS, GKE and
AKS, so Sentinel never needs three kubeconfigs. Every call is read-only except
`run_action`, which only the executor (after approval) may call.
"""

from __future__ import annotations

import json
import logging

import httpx

log = logging.getLogger("sentinel.clients")


class ArgoCD:
    def __init__(self, url: str, token: str, verify: bool = True):
        self.enabled = bool(url and token)
        self._client = httpx.AsyncClient(
            base_url=url.rstrip("/") if url else "http://unset",
            headers={"Authorization": f"Bearer {token}"},
            verify=verify,
            timeout=15,
        )

    async def _get(self, path: str, **params):
        r = await self._client.get(path, params=params)
        r.raise_for_status()
        return r.json()

    async def app(self, name: str) -> dict:
        data = await self._get(f"/api/v1/applications/{name}")
        status = data.get("status", {})
        return {
            "sync": status.get("sync", {}).get("status"),
            "health": status.get("health", {}).get("status"),
            "revision": status.get("sync", {}).get("revision"),
            "history": [
                {"id": h.get("id"), "revision": h.get("revision"), "deployedAt": h.get("deployedAt")}
                for h in (status.get("history") or [])[-5:]
            ],
        }

    async def unhealthy_resources(self, name: str) -> list[dict]:
        tree = await self._get(f"/api/v1/applications/{name}/resource-tree")
        out = []
        for n in tree.get("nodes", []):
            health = (n.get("health") or {}).get("status")
            if health and health != "Healthy":
                out.append({
                    "kind": n.get("kind"), "name": n.get("name"), "namespace": n.get("namespace"),
                    "health": health, "message": (n.get("health") or {}).get("message"),
                })
        return out[:20]

    async def events(self, name: str) -> list[dict]:
        data = await self._get(f"/api/v1/applications/{name}/events")
        items = sorted(data.get("items", []), key=lambda e: e.get("lastTimestamp") or "", reverse=True)
        return [
            {"type": e.get("type"), "reason": e.get("reason"), "object": e.get("involvedObject", {}).get("name"),
             "message": (e.get("message") or "")[:300]}
            for e in items[:15]
        ]

    async def run_action(self, app: str, *, kind: str, name: str, namespace: str,
                         group: str, version: str, action: str) -> None:
        """Argo CD resource action, e.g. Rollout `abort` / `restart`, Deployment `restart`."""
        r = await self._client.post(
            f"/api/v1/applications/{app}/resource/actions",
            params={"namespace": namespace, "resourceName": name, "kind": kind,
                    "group": group, "version": version},
            content=json.dumps(action),
            headers={"Content-Type": "application/json"},
        )
        r.raise_for_status()


class Prometheus:
    def __init__(self, urls: dict[str, str]):
        self._urls = urls
        self._client = httpx.AsyncClient(timeout=10)

    async def query(self, cluster: str, promql: str) -> list[dict]:
        base = self._urls.get(cluster)
        if not base:
            return []
        r = await self._client.get(f"{base.rstrip('/')}/api/v1/query", params={"query": promql})
        r.raise_for_status()
        return [
            {"metric": s.get("metric", {}), "value": s.get("value", [None, None])[1]}
            for s in r.json().get("data", {}).get("result", [])[:10]
        ]
