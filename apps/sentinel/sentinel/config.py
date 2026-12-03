import json
import os
from dataclasses import dataclass, field


def _bool(name: str, default: bool) -> bool:
    return os.getenv(name, str(default)).lower() in {"1", "true", "yes"}


@dataclass(frozen=True)
class Settings:
    # LLM: "provider:model", e.g. "anthropic:claude-haiku-5-5" or "openai:gpt-4.1-mini".
    # Empty -> deterministic heuristic RCA (offline demos + tests).
    llm_model: str = os.getenv("LLM_MODEL", "")

    # Argo CD hub API: one integration that reaches all 3 clusters.
    argocd_url: str = os.getenv("ARGOCD_URL", "")
    argocd_token: str = os.getenv("ARGOCD_TOKEN", "")
    argocd_verify_tls: bool = _bool("ARGOCD_VERIFY_TLS", True)

    # {"aws": "http://...", "gcp": "...", "azure": "..."} keyed by the `cluster` external label.
    prometheus_urls: dict = field(
        default_factory=lambda: json.loads(os.getenv("PROMETHEUS_URLS", "{}"))
    )

    slack_bot_token: str = os.getenv("SLACK_BOT_TOKEN", "")
    slack_signing_secret: str = os.getenv("SLACK_SIGNING_SECRET", "")
    slack_channel: str = os.getenv("SLACK_CHANNEL", "#incidents")

    # Shared bearer token Alertmanagers (on all 3 clusters) send via http_config.authorization.
    alert_webhook_token: str = os.getenv("ALERT_WEBHOOK_TOKEN", "")

    # Safety rails
    dry_run: bool = _bool("DRY_RUN", True)  # log actions instead of executing them
    auto_approve: bool = _bool("AUTO_APPROVE", False)  # skip Slack approval (demo only)
    min_confidence: float = float(os.getenv("MIN_CONFIDENCE", "0.6"))
    dedupe_ttl_s: int = int(os.getenv("DEDUPE_TTL_S", "900"))


settings = Settings()
