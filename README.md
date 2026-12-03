# multicloud-aiops

**One platform, three clouds, zero clicks.** Terraform provisions **EKS, GKE and AKS**; GitHub Actions
builds, scans and signs images; **Argo CD** (hub on EKS) rolls them out to all three clusters with
**canary analysis and automatic rollback**; **HPA + KEDA + Karpenter/cluster-autoscaler** scale pods and
nodes; and **Sentinel**, a LangGraph AIOps agent, turns alerts from any cloud into a root-cause analysis
and a Slack-approved remediation.

```mermaid
flowchart LR
  dev[git push] --> ci

  subgraph ci[GitHub Actions]
    t[tests + audit] --> s[gitleaks · Trivy IaC · Sonar · OWASP]
    s --> b[build · SBOM · provenance]
    b --> v[Trivy image gate] --> sign[cosign keyless]
    sign --> bump[bump tag in Git]
  end

  bump --> git[(Git: deploy/gitops)]
  git --> argo

  subgraph aws[AWS · EKS Auto Mode · hub]
    argo[Argo CD + ApplicationSets]
    sen[Sentinel · LangGraph]
    a1[api Rollout · HPA] --> r1[(Redis)] --> w1[worker · KEDA]
    a1 --> p1[(CNPG Postgres)]
    prom1[Prometheus/Alertmanager]
  end
  subgraph gcp[GCP · GKE]
    a2[api · worker · data]
    prom2[Prometheus/Alertmanager]
  end
  subgraph az[Azure · AKS]
    a3[api · worker · data]
    prom3[Prometheus/Alertmanager]
  end

  argo --> a1 & a2 & a3
  prom1 & prom2 & prom3 -- alerts --> sen
  sen -- RCA + approve? --> slack[Slack]
  slack -- approved --> sen -- abort/restart via Argo CD API --> argo
```

## What this demonstrates

| Capability | How |
|---|---|
| **IaC, 3 clouds** | `infra/terraform/modules/{aws-eks,gcp-gke,azure-aks}`. Same shape, cloud-native internals. Remote state with locking. |
| **Keyless CI** | GitHub OIDC → AWS IAM role / GCP Workload Identity Federation / Azure federated managed identity. No static cloud keys anywhere. |
| **Secure supply chain** | gitleaks, Trivy (IaC + image gate), SonarQube Cloud, OWASP DC, npm/pip audit, SBOM + SLSA provenance, cosign keyless signing |
| **GitOps, multi-cluster** | Argo CD hub-and-spoke; ApplicationSets (cluster × service matrix); app-of-apps; self-heal reverts drift |
| **Progressive delivery** | Argo Rollouts canary 20→50→100% with Prometheus analysis **isolated to canary pods** (`rollouts-pod-template-hash`) → auto-abort |
| **Autoscaling: pods** | HPA (CPU) on the API; **KEDA on Redis queue depth** for workers |
| **Autoscaling: nodes** | EKS Auto Mode (managed Karpenter, Spot-first NodePool, consolidation) · GKE node-pool autoscaler (Spot) · AKS cluster-autoscaler + Spot pool |
| **Self-healing** | startup/liveness/readiness probes, PDBs, topology spread, graceful drain (`preStop` + SIGTERM handling), CNPG Postgres failover, Argo self-heal |
| **Observability** | kube-prometheus-stack per cluster, RED metrics, SLO alerts (error rate, p95, crash loops) labelled by `cluster` |
| **AIOps** | Sentinel: Alertmanager webhook → LangGraph (gather → analyze → policy guard) → Slack approval → Argo CD resource action |
| **Hardening** | distroless/non-root images, read-only root FS, drop ALL caps, seccomp, restricted Pod Security, NetworkPolicies, least-privilege Argo CD RBAC for the agent |

## Repo layout

```
apps/
  api/          Fastify · BullMQ producer · Prometheus RED metrics · chaos knobs · migrations
  worker/       BullMQ consumer · graceful drain · metrics
  sentinel/     FastAPI + LangGraph AIOps agent · Slack approvals · Argo CD actions
deploy/
  helm/service/       one hardened chart for every service (Rollout|Deployment, HPA|KEDA, PDB, SLO rules…)
  gitops/
    bootstrap/        Argo CD values, hub cluster secret, root app (the only kubectl apply)
    argocd/           ApplicationSets: platform add-ons, cluster config, data, apps, sentinel
    platform/         add-on values per cloud + cluster config (StorageClass, NodePool, ClusterIssuer)
    data/             CloudNativePG cluster + Redis
    apps/values/      per-service values + per-cloud overrides (CI bumps image tags here)
infra/terraform/      modules + envs for aws / gcp / azure
.github/workflows/    ci.yml (build→promote) · terraform.yml (plan on PR, gated apply/destroy)
load/                 k6 scenario for the autoscaling demo
```

## Run it locally (5 min)

```bash
make dev                                   # postgres, redis, api, worker, sentinel
curl -XPOST localhost:8080/v1/tasks -H 'content-type: application/json' -d '{"type":"cpu"}'
curl localhost:8080/v1/tasks/<id>          # queued -> running -> done
curl -XPOST localhost:8090/alerts -H 'content-type: application/json' \
  -d '{"alerts":[{"status":"firing","fingerprint":"x","labels":{"alertname":"ApiHighErrorRate","cluster":"gcp","service":"api"}}]}'
curl localhost:8090/incidents              # Sentinel's RCA (heuristic mode without LLM_MODEL)
make test
```

## Bring up the clouds

Prereqs: `terraform >= 1.10`, `kubectl`, `helm`, `argocd`, `aws`, `gcloud` (+ `gke-gcloud-auth-plugin`), `az`, `yq`, `k6`.

```bash
# 0. One-time per repo
#    - replace bipro-b/multicloud-aiops and example.com (grep -rn example.com deploy/)
#    - make GHCR packages public (or add an imagePullSecret)
terraform fmt -recursive infra/terraform        # normalise formatting once

# 1. One-time per cloud: state bucket -> writes envs/<cloud>/backend.hcl (commit it; no secrets)
make bootstrap-state CLOUD=aws
GCP_PROJECT=my-proj make bootstrap-state CLOUD=gcp
make bootstrap-state CLOUD=azure
cp infra/terraform/envs/gcp/terraform.tfvars.example infra/terraform/envs/gcp/terraform.tfvars    # fill in
cp infra/terraform/envs/azure/terraform.tfvars.example infra/terraform/envs/azure/terraform.tfvars

# 2. Clusters (~15 min each, run in parallel terminals)
make up CLOUD=aws    &&    make up CLOUD=gcp    &&    make up CLOUD=azure

# 3. GitOps: Argo CD on the hub, then attach the spokes
make argocd
make register CLOUD=gcp
make register CLOUD=azure
make status                                     # 21 platform apps + data + apps per cluster

# 4. Runtime secrets (Sentinel + Alertmanager webhook token)
cp .env.example .env && make sentinel-token     # paste token into .env, fill Slack/LLM keys
make secrets

# 5. DNS: point api.<cloud>.example.com and sentinel.example.com at each Traefik LB
kubectl --context aws -n traefik get svc traefik     # (same for gcp / azure)

# Tear down nightly (keeps state + CI identities)
make down CLOUD=azure && make down CLOUD=gcp && make down CLOUD=aws
```

### GitHub settings for CI/CD
Repo **variables**: `AWS_ROLE_ARN`, `AWS_REGION`, `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, `GCP_SERVICE_ACCOUNT`,
`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` (all from `terraform output`), optional
`SONAR_ORG`, `SONAR_PROJECT_KEY`, `ENABLE_OWASP=true`. **Secrets**: `SONAR_TOKEN`, `NVD_API_KEY` (optional).
**Environments**: `infra-aws`, `infra-gcp`, `infra-azure` with required reviewers.

## Demo scripts (film these)

1. **Push to prod on 3 clouds**: change a response in `apps/api`, push → CI gates → signed image →
   tag bump commit → Argo CD syncs `api-aws`, `api-gcp`, `api-azure` → canary steps in `make rollout-status`.
2. **Autoscaling**: `make load API_URL=https://api.gcp.example.com` + `make watch-scale CLOUD=gcp`.
   API pods scale on CPU, workers scale on queue depth (KEDA), then nodes are added (and consolidated after).
3. **Self-healing**: `kubectl --context azure -n apps delete deploy worker`, and Argo CD recreates it in seconds.
   `kubectl delete pod pg-1`: CNPG promotes the replica.
4. **Bad release → automatic rollback → AIOps**: `make chaos-bad-deploy`. The canary serves 30% 5xx,
   the analysis fails, and Rollouts **aborts automatically**. `ApiHighErrorRate` fires on every cluster, and Sentinel posts
   the RCA to Slack with an *Approve* button; approve → Argo CD action. `make chaos-fix` to restore.

## Cost guardrails

- Clusters live only while you work: `make up` → demo → `make down`.
- Spot everywhere (Karpenter Spot-first, GKE Spot pool, AKS Spot pool scaling to 0); single NAT on AWS; zonal GKE (free-tier fee credit); AKS Free tier.
- EKS: keep `kubernetes_version` in **standard** support. Extended support bills the control plane at ~6×.
- Set budget alerts in all three consoles before the first `make up`.

## Next steps (v2)

- Sentinel **GitOps-native rollback**: open a `git revert` PR instead of a resource action (Argo CD auto-sync forbids `rollback`).
- Incident memory in Postgres + pgvector ("seen this before"), Langfuse traces + eval set.
- ExternalSecrets backed by AWS Secrets Manager / GCP Secret Manager / Key Vault (operator is already installed).
- Cloudflare load balancer with health checks for cross-cloud failover; Thanos/Mimir for a single global metrics view.
- Kyverno: admit only cosign-signed images from this repo.
