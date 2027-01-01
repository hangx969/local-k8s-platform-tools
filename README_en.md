<div align="center">

# local-k8s-platform-tools

**Declaratively deploy a Kubernetes platform stack to a local cluster with Flux CD**

[简体中文](./README.md) · [English](./README_en.md)

![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)
![GitOps](https://img.shields.io/badge/GitOps-Flux%20v2.10-5468FF?logo=flux&logoColor=white)
[![Validate Manifests](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-manifests.yml/badge.svg)](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-manifests.yml)
[![Validate Charts](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-charts.yml/badge.svg)](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-charts.yml)

</div>

## What this is

Platform tooling for a local or lab cluster, in two parts:

- **`bootstrap/`** builds a cluster from scratch on a few Rocky Linux VMs with shell and ssh. See [bootstrap/README.md](bootstrap/README.md) (Chinese).
- **The Flux deployment**: Flux runs in the cluster, follows the `main` branch of this repository and deploys the components below. GitHub Actions only validates; it never touches the cluster.

Charts come from public Helm repositories or from this repository, images from public registries. Passwords stay out of Git: you create them as Secrets by hand and the HelmReleases read them through `valuesFrom`.

## Architecture

```mermaid
flowchart LR
  GIT["GitHub main branch"] -->|"GitRepository, every 5 minutes"| FLUX
  subgraph CLUSTER["Kubernetes cluster"]
    FLUX["Flux<br/>source / kustomize / helm controller"]
    FLUX --> FS["flux-system<br/>HelmRepositories and Kustomizations"]
    FS --> BASE["base<br/>namespaces, CubeFS, cert-manager, Capsule, ..."]
    BASE --> MON["monitoring"]
    BASE --> KYV["kyverno"] --> POL["kyverno-policies"]
  end
```

The arrows are the `dependsOn` order from [kustomizations.yaml](apps/flux/kustomizations.yaml). All HelmReleases, values ConfigMaps and Secrets live in the `flux-apps` namespace; each component is installed into its own target namespace.

Observability data flow:

```mermaid
flowchart LR
  PODS["Pod logs"] --> ALLOY["Alloy (DaemonSet)"] --> LOKI["Loki"] --> GRAFANA["Grafana"]
  APPS["OTLP traces from apps"] -->|"alloy.monitoring.svc 4317 / 4318"| ALLOY --> TEMPO["Tempo"] --> GRAFANA
  PROM["Prometheus"] --> GRAFANA
  LOKI & TEMPO -->|"rule and trace metrics, remote-write"| PROM
```

## Components

There are 21 HelmReleases. 20 are deployed; Harbor is not for now. The `helmrelease.yaml` in each component directory holds the version; [Renovate](#day-to-day-work) opens PRs to update it.

| Component | Namespace | Source |
| --- | --- | --- |
| base-ns | kube-system | `apps/charts/base-ns`, creates 18 namespaces |
| cubefs | cubefs | `apps/core/cubefs/chart`, provides the default StorageClass `sc-cfs` |
| cert-manager | cert-manager | charts.jetstack.io |
| cert-manager-certificates | cert-manager | in-repo, self-signed ClusterIssuer |
| capsule | capsule-system | projectcapsule.github.io |
| capsule-tenants | capsule-system | in-repo, tenants `hangx` and `hangx-2` |
| reloader | reloader | stakater.github.io |
| policy-reporter | policy-reporter | kyverno.github.io |
| trivy-operator | trivy-system | aquasecurity.github.io |
| vpa | vpa | charts.fairwinds.com |
| goldilocks | goldilocks | charts.fairwinds.com |
| jenkins | jenkins | charts.jenkins.io |
| harbor (not deployed) | harbor | helm.goharbor.io |
| kube-prometheus-stack | monitoring | prometheus-community.github.io |
| prometheus-rules | monitoring | in-repo, 7 alerting rule templates |
| grafana-dashboards | monitoring | in-repo, 12 dashboards |
| alloy | monitoring | grafana.github.io |
| loki | monitoring | grafana-community.github.io |
| tempo | monitoring | grafana-community.github.io |
| eck-operator | eck-system | helm.elastic.co |
| kyverno | kyverno | kyverno.github.io |

Loki and Tempo use the community repository because the open-source charts moved there from the Grafana one.

### Manifests that are kept but not deployed

No Flux Kustomization references these files. To use one by hand, add what it is missing first:

| Directory | Missing |
| --- | --- |
| `apps/observability/elasticsearch`, `kibana` | The ECK operator is deployed; the Kibana Ingress needs the IngressClass `nginx-default` |
| `apps/observability/filebeat`, `logstash` | Kafka (`kafka.logging.svc.cluster.local:9092`) and the Elasticsearch above |
| `apps/observability/jaeger`, `skywalking`, `zookeeper` | No HelmRelease |
| `apps/charts/grafana-datasources` | Connection settings for the PostgreSQL data sources |
| `apps/cicd/gitlab` | The IngressClass `nginx-default`; the initial root password is a placeholder to replace before applying |
| `apps/core/istio` | No HelmRelease |

## Deployment

### 1. Prerequisites

- A Kubernetes cluster. Flux v2.10 supports 1.35.2, 1.36.1, 1.37.0 and later patch releases. Use `bootstrap/` if you have no cluster.
- Every node carries the labels `component.cubefs.io/{master,metanode,datanode,objectnode,csi}=enabled` and has a `/data0` directory. `bootstrap/` takes care of both.
- `kubectl`, `helm` and Python 3 on your machine.

### 2. Install Flux

```sh
kubectl apply --server-side -f flux/install/flux-system.yaml
```

The file is trimmed from the official v2.10.2 `install.yaml` down to three controllers. Flux does not manage it, so to upgrade, replace the file and run the command again.

### 3. Create the Secrets

```sh
kubectl create namespace flux-apps
kubectl -n flux-apps create secret generic grafana-secret --from-literal=password='<Grafana admin password>'
kubectl -n flux-apps create secret generic jenkins-secret --from-literal=password='<Jenkins admin password>'
```

Harbor, once enabled, also needs `harbor-secret` with the keys `harborAdminPassword` and `secretKey` (16 characters).

### 4. Start the sync

In a fork, first point [gitrepository.yaml](apps/flux/gitrepository.yaml) at your own repository.

```sh
kubectl apply -k apps/flux
```

### 5. Check the result

```sh
python3 scripts/preflight.py
kubectl get kustomizations,helmreleases -A
```

`preflight.py` is read-only. It checks the node labels, StorageClass, Flux controllers, Secrets and sync status.

## Opening the UIs

The cluster has no ingress controller, so use port-forward:

| UI | Command |
| --- | --- |
| Grafana | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80` |
| Prometheus | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090` |
| Alertmanager | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093:9093` |
| Alloy | `kubectl -n monitoring port-forward svc/alloy 12345:12345` |
| Jenkins | `kubectl -n jenkins port-forward svc/jenkins 8080:8080` |
| Policy Reporter | `kubectl -n policy-reporter port-forward svc/policy-reporter-ui 8081:8080` |
| Goldilocks | `kubectl -n goldilocks port-forward svc/goldilocks-dashboard 8082:80` |

## Day-to-day work

- **Upgrade a component**: [Renovate](.github/renovate.json5) opens pull requests every Monday. Read the release notes, wait for CI and merge by hand; Flux then upgrades the component. Changing `version` in `helmrelease.yaml` yourself works too. In a fork, install the [Renovate GitHub App](https://github.com/apps/renovate) first.
- **Versions Renovate leaves alone**: the Flux install manifest, the CubeFS images and the Kubernetes version (`K8S_MINOR` and `-kubernetes-version` in CI). Upgrade these by hand.
- **Change configuration**: edit the component's `values.yaml`. The values ConfigMap carries the `reconcile.fluxcd.io/watch` label, so a change triggers its HelmRelease right away.
- **Add a component**: create a component directory under the matching function directory in `apps/`, with `helmrelease.yaml` (set `namespace: flux-apps`, Renovate needs it to find the chart repository), `kustomization.yaml` and `values.yaml`; add it to `apps/base/kustomization.yaml` or `apps/observability/kustomization.yaml`; add a new chart repository to `helmrepositories.yaml` and a new namespace to `base-ns`.
- **Remove a component**: delete its entry from `kustomization.yaml`. Flux has `prune` on and uninstalls the release.
- **Sync now**: `kubectl -n flux-apps annotate gitrepository platform-tools reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite`

## Kyverno policies

`kyverno-policies` deploys the 9 policy files in [policies/](apps/security/kyverno/policies), written as CEL `ValidatingPolicy` and `MutatingPolicy` resources. The validating ones run in `Audit` mode: they report and do not block. Policy Reporter shows the results.

[policy-tests/](apps/security/kyverno/policy-tests) holds 6 CLI test suites that run in CI. Keep the CLI version there in step with the deployed Kyverno.

## CI

| Workflow | What it does |
| --- | --- |
| `validate-manifests.yml` | yamllint; kubeconform on the plain manifests; builds and validates every Flux Kustomization path |
| `validate-charts.yml` | `helm lint` on the in-repo charts; Kyverno policy tests |

## Known limits

- **Harbor is not deployed**: the CSI driver reports a new CubeFS volume as provisioned but it never appears on the CubeFS master, so the database volume cannot be mounted. Once that is solved, uncomment the entry in `apps/base/kustomization.yaml`.
- **Loki keeps 31 days of logs**; the compactor deletes anything older. Component volumes are only 1–2 GiB, which suits a lab and nothing more.
- **The Jenkins agents mount `/var/run/docker.sock`**, but nodes built by `bootstrap/` run containerd and have no such file. Pipelines that need docker have to build another way.
- The objectnode credentials in `apps/core/cubefs/values.yaml` are sample values. Replace them before exposing it.
- `scripts/kubeadm-k8s.yaml` is a reference from an earlier manual install; `bootstrap/` does not use it.
- IPs and domains in this repository come from the author's environment. Replace them in a fork.

## Layout

```
├── apps/
│   ├── flux/            # Flux entry point: GitRepository, HelmRepositories, Kustomizations
│   ├── base/            # base aggregator, a single kustomization.yaml
│   ├── core/            # platform base: namespaces, CubeFS, cert-manager, Capsule, ...
│   ├── security/        # kyverno (with policies/ and policy-tests/), trivy-operator, policy-reporter
│   ├── observability/   # metrics, logs, traces
│   ├── cicd/            # jenkins
│   └── charts/          # in-repo charts: base-ns, capsule-tenants, cert-manager-certificates, prometheus-rules, grafana-dashboards, grafana-datasources
├── flux/install/        # Flux install manifest
├── bootstrap/           # builds a cluster from bare VMs
└── scripts/             # preflight.py and other helpers
```

## References

- [hangx969/learning-notes](https://github.com/hangx969/learning-notes): deployment notes (Chinese)
- [Flux documentation](https://fluxcd.io/flux/)

## License

[MIT](./LICENSE) © 2026 hangx969
