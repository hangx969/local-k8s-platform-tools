<div align="center">

# local-k8s-platform-tools

**Declaratively install a full Kubernetes platform stack into a local cluster with GitHub Actions + Helm**

[简体中文](./README.md) · [English](./README_en.md)

![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)
![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.33.4-326CE5?logo=kubernetes&logoColor=white)
![Helm](https://img.shields.io/badge/Helm-3-0F1689?logo=helm&logoColor=white)
![CI](https://img.shields.io/badge/CI-GitHub%20Actions-2088FF?logo=githubactions&logoColor=white)
![Kyverno](https://img.shields.io/badge/Kyverno-9%20policies%20%C2%B7%206%20test%20suites-1F6FEB)
[![Validate Manifests](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-manifests.yml/badge.svg)](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-manifests.yml)
![Last commit](https://img.shields.io/github/last-commit/hangx969/local-k8s-platform-tools)

</div>

---

## What this is

Platform tooling for a local or lab Kubernetes cluster. The values, namespaces, certificates, alerting rules and Grafana dashboards behind 31 Helm releases are all in version control, and a push to `main` runs validation and deployment.

- **Single source of versions**: every Helm chart version lives in [`.github/chart-versions.json`](./.github/chart-versions.json) and is loaded at workflow runtime.
- **Private chart cache**: charts are pushed to Harbor OCI (`harbor.hanxux.local/platform-tools-local`) first, so pipelines only pull from the internal registry.
- **Policy as code**: 9 Kyverno policies + 6 CLI test suites run inside the pipeline.
- **Static validation**: `validate-manifests.yml` runs yamllint + kubeconform over every manifest in the repo, on pull requests too.
- **Layered capabilities**: ingress & auth, secrets & config, policy & security, multi-tenancy & resource governance, observability, messaging, artifacts & storage, dev tooling, GitOps & distributed storage.

> The target cluster is the author's local VMware environment (domain `*.hanxux.local`, VIP `192.168.40.199:16443`). IPs, domains and StorageClass names in this repo are environment-specific — replace them after forking.

## Architecture

```mermaid
flowchart TB
  U["Users / browsers"] --> ING
  CI["GitHub Actions<br/>self-hosted runner: windows-local"]

  subgraph K8S["Kubernetes v1.33.4 · kubeadm + keepalived/haproxy (VIP 192.168.40.199:16443)"]
    subgraph L1["Ingress & auth"]
      ING["ingress-nginx<br/>IngressClass: nginx-default"]
      AUTH["oauth2-proxy<br/>GitHub OAuth + Redis sessions"]
      CERT["cert-manager<br/>+ cert-manager-certificates"]
      DNS["external-dns"]
    end

    subgraph L2["Secrets & config"]
      ESO["external-secrets"]
      REL["reloader"]
      CS["config-syncer (kubed)"]
    end

    subgraph L3["Policy & security"]
      KYV["kyverno"]
      PR["policy-reporter"]
      TRIVY["trivy-operator"]
    end

    subgraph L4["Multi-tenancy & resource governance"]
      CAP["capsule + capsule-tenants"]
      GOLD["goldilocks"]
      VPA["vpa"]
    end

    subgraph L5["Observability"]
      PROM["kube-prometheus-stack<br/>+ prometheus-rules + grafana-dashboards"]
      LOGS["loki + promtail"]
      TRACES["tempo + alloy"]
      ECK["eck-operator"]
    end

    subgraph L6["Messaging"]
      KAFKA["kafka (Bitnami · ZooKeeper mode)"]
      KUI["kafka-ui"]
    end

    subgraph L7["Artifacts & storage"]
      HARBOR["harbor"]
      NFS["nfs-subdir-external-provisioner<br/>StorageClass: sc-nfs (default)"]
    end

    subgraph L8["Dev tooling"]
      JENKINS["jenkins"]
    end

    subgraph L9["GitOps & distributed storage"]
      ARGO["argocd<br/>+ guestbook sample apps"]
      CUBEFS["cubefs<br/>master / meta / data / object / csi"]
    end
  end

  ING -->|"auth-url / auth-signin forward auth"| AUTH
  ING --> PROM
  ING --> KUI
  ING --> JENKINS
  ING --> HARBOR
  NFS --> SRV[("NFS Server<br/>192.168.40.180:/data/nfs_pro/")]
  CI -->|"helm upgrade -i"| K8S
  CI -->|"helm pull / push"| HARBOR
```

## Components

Versions match `.github/chart-versions.json`. The `Chart` column is the `repo/chart` segment of the Harbor OCI path.

**Deployment method legend**

| Marker | Meaning |
| --- | --- |
| CI auto | `push main` triggers `workflow-*.yml` → build → deploy |
| Manual workflow | Upgraded by hand via `Deploy Specific Helm Charts` (`workflow-upgrade-specific-helm-charts.yml`) |
| Commented out | The deploy step is commented out in the workflow; not deployed today |
| Config only | Only values/manifests exist in the repo; no workflow references them |

### Platform baseline

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| base-ns (release `commoninfra`) | in-repo chart | 1.0.0 | kube-system | CI auto |
| capsule-tenants | in-repo chart | 1.0.0 | capsule-system | CI auto |
| cert-manager-certificates | in-repo chart | 1.0.0 | cert-manager | CI auto |

`base-ns` creates 26 namespaces in one go, including `argocd` and `cubefs`. `cert-manager-certificates` creates 1 ClusterIssuer (selfsigned) and 7 Certificates: alertmanager, goldilocks, grafana, harbor, kafka-ui, oauth2proxy, policy-reporter. The letsencrypt ClusterIssuer and the app01 certificate templates are commented out in full. `capsule-tenants` creates the `hangx` and `hangx-2` tenants.

### Ingress & auth

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| ingress-nginx | ingress-nginx/ingress-nginx | 4.13.0 | ingress-nginx | CI auto |
| oauth2-proxy | oauth2-proxy/oauth2-proxy | 7.12.19 | oauth2-proxy | CI auto |
| cert-manager | jetstack/cert-manager | v1.18.2 | cert-manager | CI auto |
| external-dns | external-dns/external-dns | 1.17.0 | external-dns | CI auto |

The IngressClass is `nginx-default` (cluster default). oauth2-proxy acts as the nginx forward-auth layer: the Grafana, Alertmanager, goldilocks and kafka-ui ingresses all carry `auth-url` / `auth-signin` annotations, log in through GitHub OAuth, and keep sessions in Redis.

### Secrets & config

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| external-secrets | external-secrets/external-secrets | 0.18.2 | external-secrets | CI auto |
| reloader | stakater/reloader | 2.1.5 | reloader | CI auto |
| config-syncer (kubed) | appscode/kubed | v0.13.2 | config-syncer | Manual workflow |

### Policy & security

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| kyverno | kyverno/kyverno | 3.4.4 | kyverno | Manual workflow |
| policy-reporter | policy-reporter/policy-reporter | 3.3.1 | policy-reporter | CI auto |
| trivy-operator | aqua/trivy-operator | 0.29.3 | trivy-system | CI auto |

### Multi-tenancy & resource governance

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| capsule | projectcapsule/capsule | 0.10.0 | capsule-system | CI auto |
| goldilocks | fairwinds-stable/goldilocks | 9.0.2 | goldilocks | CI auto |
| vpa | fairwinds-stable/vpa | 4.7.2 | vpa | Manual workflow |

### Observability

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| kube-prometheus-stack | prometheus-community/kube-prometheus-stack | 75.10.0 | monitoring | CI auto |
| prometheus-rules | in-repo chart | 1.0.0 | monitoring | CI auto (diff commented out in build) |
| grafana-dashboards | in-repo chart | 1.0.0 | monitoring | CI auto (diff commented out in build) |
| loki | grafana/loki | 6.31.0 | monitoring | CI auto |
| promtail | grafana/promtail | 6.17.0 | monitoring | CI auto |
| tempo | grafana/tempo | 1.23.2 | monitoring | CI auto |
| alloy | grafana/alloy | 1.17.0 | monitoring | CI auto |
| eck-operator | elastic/eck-operator | 3.0.0 | eck-system | CI auto |
| jaeger | jaegertracing/jaeger | 3.4.1 | monitoring | Commented out |

### Messaging

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| kafka (Bitnami, ZooKeeper mode, 3 brokers) | bitnami/kafka | 30.1.8 | logging | CI auto |
| kafka-ui | kafka-ui/kafka-ui | 0.7.6 | kafka | CI auto |
| strimzi-kafka-operator | strimzi/strimzi-kafka-operator | 0.46.1 | kafka | Commented out |
| kafka-config / kafka-ui-config / apicurio | in-repo charts | 1.0.0 | kafka / apicurio | Commented out |

### Artifacts & storage

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| harbor | harbor/harbor | 1.17.1 | harbor | Manual workflow (first install is manual) |
| nfs-subdir-external-provisioner | nfs-subdir-external-provisioner/nfs-subdir-external-provisioner | 4.0.18 | nfs-system | CI auto |

### Dev tooling

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| jenkins | jenkins/jenkins | 5.8.68 | jenkins | CI auto |

### GitOps & distributed storage

| Component | Chart | Version | Namespace | Deployment |
| --- | --- | --- | --- | --- |
| argocd | argo/argo-cd | 8.3.1 | argocd | CI auto |
| guestbook sample (AppProject + 2 Applications) | manifests (`base/external/argocd/`) | - | argocd | CI auto (applied by the argocd pipeline) |
| cubefs | cubefs-helm/cubefs (git) | commit `6a78f05` (tag v3.3.2.150.0) | cubefs | CI auto |

After `helm upgrade`, the argocd pipeline waits for the `applications` / `applicationsets` / `appprojects` CRDs to be established, then applies `appproject-demo.yaml` and the two guestbook Applications (`guestbook` uses plain manifests, `guestbook-helm` uses the `helm-guestbook` chart). `appset-demo.yaml`, `argo-gateway.yaml` and `argo-vs.yaml` are not wired in: the first targets placeholder dev / staging cluster URLs that `appprj-demo` does not allow, the other two need Istio CRDs.

CubeFS has no Helm repository, so the workflow clones `cubefs/cubefs-helm` and checks out the commit pinned in `chart-versions.json`. The pin sits on a tag because master's `statefulset-master.yaml` has a `.Value` typo that breaks rendering. The build stage first checks that nodes carry all of `component.cubefs.io/{master,metanode,datanode,objectnode,csi}=enabled` and fails with a `kubectl label` hint if any is missing. Datanodes use the `/data0` hostPath, which has to exist on the nodes beforehand. The upstream csi tolerations template is mis-indented: setting nodeSelector and tolerations together renders invalid YAML, so the workflow re-indents those lines after cloning. `base/external/cubefs/values.yaml` stays untouched.

### Config only (not wired into any workflow)

- `base/external/`: istio, gitlab
- `monitoring/external/`: elasticsearch, kibana, filebeat, logstash, skywalking, zookeeper

The three istio values files keep only the parameters that actually change the install (base `enableCRDTemplates`, istiod image registry / resources / accessLog, gateway NodePorts and minimum replicas); everything else matches the chart defaults.

<details>
<summary>Full version matrix (repo URL / releases / ArtifactHub)</summary>

| Repo Name | Repo URL | Chart | Version | Releases | ArtifactHub |
| --- | --- | --- | --- | --- | --- |
| jetstack | https://charts.jetstack.io | cert-manager | v1.18.2 | [releases](https://github.com/cert-manager/cert-manager/releases) | [artifacthub](https://artifacthub.io/packages/helm/cert-manager/cert-manager) |
| appscode | https://charts.appscode.com/stable/ | kubed | v0.13.2 | [repo](https://github.com/config-syncer/config-syncer) | [artifacthub](https://artifacthub.io/packages/helm/appscode/kubed) |
| ingress-nginx | https://kubernetes.github.io/ingress-nginx | ingress-nginx | 4.13.0 | [releases](https://github.com/kubernetes/ingress-nginx/releases) | [artifacthub](https://artifacthub.io/packages/helm/ingress-nginx/ingress-nginx) |
| external-dns | https://kubernetes-sigs.github.io/external-dns | external-dns | 1.17.0 | [releases](https://github.com/kubernetes-sigs/external-dns/releases) | [artifacthub](https://artifacthub.io/packages/helm/external-dns/external-dns) |
| external-secrets | https://charts.external-secrets.io | external-secrets | 0.18.2 | [releases](https://github.com/external-secrets/external-secrets/releases) | [artifacthub](https://artifacthub.io/packages/helm/external-secrets-operator/external-secrets) |
| oauth2-proxy | https://oauth2-proxy.github.io/manifests | oauth2-proxy | 7.12.19 | [releases](https://github.com/oauth2-proxy/manifests/releases) | [artifacthub](https://artifacthub.io/packages/helm/oauth2-proxy/oauth2-proxy) |
| aqua | https://aquasecurity.github.io/helm-charts/ | trivy-operator | 0.29.3 | [releases](https://github.com/aquasecurity/trivy-operator/releases) | [artifacthub](https://artifacthub.io/packages/helm/trivy-operator/trivy-operator) |
| kyverno | https://kyverno.github.io/kyverno/ | kyverno | 3.4.4 | [releases](https://github.com/kyverno/kyverno/releases) | [artifacthub](https://artifacthub.io/packages/helm/kyverno/kyverno) |
| policy-reporter | https://kyverno.github.io/policy-reporter | policy-reporter | 3.3.1 | [releases](https://github.com/kyverno/policy-reporter/releases) | [artifacthub](https://artifacthub.io/packages/helm/policy-reporter/policy-reporter) |
| projectcapsule | https://projectcapsule.github.io/charts | capsule | 0.10.0 | [releases](https://github.com/projectcapsule/capsule/releases) | [artifacthub](https://artifacthub.io/packages/helm/projectcapsule/capsule) |
| stakater | https://stakater.github.io/stakater-charts | reloader | 2.1.5 | [releases](https://github.com/stakater/Reloader/releases) | [artifacthub](https://artifacthub.io/packages/helm/stakater/reloader) |
| nfs-subdir-external-provisioner | https://kubernetes-sigs.github.io/nfs-subdir-external-provisioner | nfs-subdir-external-provisioner | 4.0.18 | [releases](https://github.com/kubernetes-sigs/nfs-subdir-external-provisioner/releases) | [artifacthub](https://artifacthub.io/packages/helm/nfs-subdir-external-provisioner/nfs-subdir-external-provisioner) |
| harbor | https://helm.goharbor.io | harbor | 1.17.1 | [releases](https://github.com/goharbor/harbor-helm/releases) | [artifacthub](https://artifacthub.io/packages/helm/harbor/harbor) |
| grafana | https://grafana.github.io/helm-charts | alloy | 1.17.0 | [releases](https://github.com/grafana/alloy/releases) | [artifacthub](https://artifacthub.io/packages/helm/grafana/alloy) |
| grafana | https://grafana.github.io/helm-charts | loki | 6.31.0 | [releases](https://github.com/grafana/loki/releases) | [artifacthub](https://artifacthub.io/packages/helm/grafana/loki) |
| grafana | https://grafana.github.io/helm-charts | promtail | 6.17.0 | [releases](https://github.com/grafana/loki/releases) | [artifacthub](https://artifacthub.io/packages/helm/grafana/promtail) |
| grafana | https://grafana.github.io/helm-charts | tempo | 1.23.2 | [releases](https://github.com/grafana/tempo/releases) | [artifacthub](https://artifacthub.io/packages/helm/grafana/tempo) |
| prometheus-community | https://prometheus-community.github.io/helm-charts | kube-prometheus-stack | 75.10.0 | [releases](https://github.com/prometheus-community/helm-charts/releases) | [artifacthub](https://artifacthub.io/packages/helm/prometheus-community/kube-prometheus-stack) |
| elastic | https://helm.elastic.co | eck-operator | 3.0.0 | [repo](https://github.com/elastic/cloud-on-k8s) | [artifacthub](https://artifacthub.io/packages/helm/elastic/eck-operator) |
| bitnami | https://charts.bitnami.com/bitnami | kafka | 30.1.8 | [releases](https://github.com/bitnami/charts/releases) | [artifacthub](https://artifacthub.io/packages/helm/bitnami/kafka) |
| strimzi | https://strimzi.io/charts/ | strimzi-kafka-operator | 0.46.1 | [releases](https://github.com/strimzi/strimzi-kafka-operator/releases) | [artifacthub](https://artifacthub.io/packages/helm/strimzi-kafka-operator/strimzi-kafka-operator) |
| kafka-ui | https://provectus.github.io/kafka-ui-charts | kafka-ui | 0.7.6 | [releases](https://github.com/provectus/kafka-ui/releases) | [artifacthub](https://artifacthub.io/packages/helm/kafka-ui/kafka-ui) |
| fairwinds-stable | https://charts.fairwinds.com/stable | vpa | 4.7.2 | [releases](https://github.com/kubernetes/autoscaler/releases) | [artifacthub](https://artifacthub.io/packages/helm/fairwinds-stable/vpa) |
| fairwinds-stable | https://charts.fairwinds.com/stable | goldilocks | 9.0.2 | [releases](https://github.com/FairwindsOps/goldilocks/releases) | [artifacthub](https://artifacthub.io/packages/helm/fairwinds-stable/goldilocks) |
| argo | https://argoproj.github.io/argo-helm | argo-cd | 8.3.1 | [releases](https://github.com/argoproj/argo-helm/releases) | [artifacthub](https://artifacthub.io/packages/helm/argoproj/argo-cd) |
| cubefs-helm (git, no Helm repo) | https://github.com/cubefs/cubefs-helm | cubefs | v3.3.2.150.0 (commit `6a78f05`) | [releases](https://github.com/cubefs/cubefs/releases) | N/A |
| jaegertracing | https://jaegertracing.github.io/helm-charts | jaeger | 3.4.1 | [releases](https://github.com/jaegertracing/helm-charts/releases) | [artifacthub](https://artifacthub.io/packages/helm/jaegertracing/jaeger) |
| jenkins | https://charts.jenkins.io | jenkins | 5.8.68 | [chart](https://github.com/jenkinsci/helm-charts/tree/main/charts/jenkins) | [artifacthub](https://artifacthub.io/packages/helm/jenkinsci/jenkins) |

</details>

<details>
<summary>Deployment notes for each component (hangx969/learning-notes, Chinese)</summary>

| Component | Notes |
| --- | --- |
| cert-manager | [helm deploy certmanager](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2certmanager.md) |
| config-syncer (kubed) | [helm deploy config-syncer](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2config-syncer(kubed).md) |
| ingress-nginx | [helm deploy ingress-nginx](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2ingress-nginx.md) |
| external-dns | [helm deploy external-dns](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2external-dns.md) |
| external-secrets | [helm deploy external-secrets](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2external-secrets.md) |
| oauth2-proxy | [helm deploy oauth2-proxy](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2oauth2proxy.md) |
| trivy-operator | [helm deploy trivy-operator](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2trivy-operator.md) |
| kyverno / policy-reporter | [helm deploy kyverno and policy-reporter](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2kyverno%E5%92%8Cpolicy-reporter.md) |
| capsule | [helm deploy capsule](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2capsule.md) |
| reloader | [helm deploy reloader](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2reloader.md) |
| nfs-subdir-external-provisioner | [helm deploy nfs-subdir-external-provisioner](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2nfs-subdir-external-provisioner.md) |
| harbor | [helm deploy harbor](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2harbor.md) |
| alloy (replaces grafana-agent) | [Loki / promtail / tempo / agent stack](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2Loki-promtail-tempo-grafanaAgent%E5%85%A8%E5%AE%B6%E6%A1%B6.md) |
| kube-prometheus-stack | [helm deploy prometheus-stack](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署prometheus-stack全家桶.md) |
| loki / promtail / tempo | [helm deploy Loki-promtail-tempo](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署Loki-promtail-tempo-grafanaAgent全家桶.md) |
| strimzi / kafka-ui | [helm deploy kafka](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署kafka.md) |
| vpa | [helm deploy vpa](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署vpa.md) |
| goldilocks | [helm deploy goldilocks](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署goldilock.md) |
| jaeger | [helm deploy jaeger](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署jaeger.md) |
| jenkins | [helm deploy jenkins](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2jenkins.md) |
| eck-operator | [Operator deploy ECK logging platform](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/Monitoring-Logging/Operator部署ECK日志收集平台.md) |
| cluster install | [install k8s 1.33 on RockyLinux](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/k8s-installation-management/%E5%AE%89%E8%A3%85k8s-1.33-%E5%9F%BA%E4%BA%8Erockylinux.md) |
| GitHub Actions + helm | [deploy helm charts with GitHub Actions](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/k8s-CICD/%E4%BD%BF%E7%94%A8github%20action%E9%83%A8%E7%BD%B2helmchart.md) |

</details>

## Repository layout

```
local-k8s-platform-tools
├── .github/
│   ├── chart-versions.json               # single source of truth for chart versions
│   └── workflows/
│       ├── workflow-base.yml             # base: build → deploy (push main / manual)
│       ├── workflow-monitoring.yml       # monitoring: build → deploy
│       ├── workflow-kafka.yml            # kafka: build → deploy
│       ├── workflow-argocd.yml           # argocd: build → deploy (+ guestbook manifests)
│       ├── workflow-cubefs.yml           # cubefs: build → deploy (git chart)
│       ├── build-*.yml                   # validate: helm lint / helm diff / kyverno test
│       ├── deploy-*.yml                  # deploy: CRD server-side apply + helm upgrade -i
│       ├── workflow-pull-push-to-harbor.yml          # manual: pull charts and push to Harbor
│       ├── workflow-upgrade-specific-helm-charts.yml # manual: upgrade 4 specific releases
│       ├── workflow-uninstall.yml        # manual: uninstall a release
│       ├── validate-manifests.yml        # PR / push: yamllint + kubeconform
│       └── diagnose-runner.yml           # manual: runner environment self-check
├── base/
│   ├── external/                         # values for external charts, one dir per component
│   └── helm-charts/                      # in-repo charts: base-ns / capsule-tenants / cert-manager-certificates
├── monitoring/
│   ├── external/                         # values for external charts
│   └── helm-charts/                      # in-repo charts: prometheus-rules / grafana-dashboards / grafana-datasources
├── kafka/
│   ├── external/                         # values for external charts
│   └── helm-charts/                      # in-repo charts: kafka-config / kafka-ui-config / apicurio
├── scripts/                              # kubeadm reference config, apiserver health check, k9s install, 3 Python scripts and the chart list
├── bootstrap/                            # builds a cluster from three bare VMs: shell + ssh, run stage by stage
│   ├── bootstrap.sh                      # driver: check / os / runtime / k8s / nfs / init / cni / join / addons / verify
│   ├── cluster.env.example               # config template for nodes, package sources, networking and addons
│   └── README.md                         # usage guide
├── .yamllint.yaml
├── LICENSE
└── README.md / README_en.md
```

## Cluster automation (bootstrap)

`bootstrap/` uses shell and ssh to build a cluster on three VMs that already run Rocky Linux 9 or 10, and takes care of the prerequisites this repo needs: the five `component.cubefs.io/*` node labels, the `/data0` data directory, the NFS export on the master, metrics-server and helm. The VMs themselves are created by hand; the scripts only configure what runs inside them.

```sh
cd bootstrap
cp cluster.env.example cluster.env   # set node names, IPs and the NIC
bash bootstrap.sh all --config cluster.env
```

This version targets Rocky Linux 9/10, Kubernetes 1.35 and a single master; `--dry-run` only prints the ssh commands it would run. See [bootstrap/README.md](bootstrap/README.md) for the full guide.

## Deployment

The runner has to be set up by hand, while the cluster and the NFS export can be built with `bootstrap/` from the previous section. The rest of the prerequisites can be scripted. The scripts use only the Python 3 standard library, except `set-github-secrets.py`, which also needs `pynacl`.

| Script | What it does |
| --- | --- |
| `scripts/preflight.py` | Read-only checks: local tools, cluster version, node labels, StorageClass, Harbor, GitHub secrets and runner |
| `scripts/set-github-secrets.py` | Uploads the 7 secrets from section 2 out of `secrets.env` |
| `scripts/push-charts-to-harbor.py` | Dispatches the push workflow from section 6 once per chart in `scripts/harbor-charts.json` |

The last two need a token (set `GITHUB_TOKEN` or pass `--token-file`) and both support `--dry-run`.

### 1. Prerequisites

1. A working Kubernetes cluster. This repo is validated against v1.33.4, and kubeconform validates against the `1.33.0` schemas. `scripts/kubeadm-k8s.yaml` is the author's kubeadm reference config: VIP `192.168.40.199:16443`, podSubnet `172.16.0.0/16`, serviceSubnet `10.96.0.0/16`, kube-proxy ipvs, cgroupDriver systemd. Without an existing cluster, build one from three VMs with `bootstrap/`.
2. [kubectl](https://kubernetes.io/docs/tasks/tools/) and [helm](https://helm.sh/docs/intro/install/) installed locally.
3. A Windows self-hosted runner labelled `windows-local` (setup notes [here](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/k8s-CICD/%E4%BD%BF%E7%94%A8github%20action%E9%83%A8%E7%BD%B2helmchart.md#%E5%87%86%E5%A4%87%E5%B7%A5%E4%BD%9C)).
4. An NFS server (configured here as `192.168.40.180:/data/nfs_pro/`). A cluster built with `bootstrap/` exports from the master, so the address is the master IP.

`python scripts/preflight.py` checks all of this together with the secrets from section 2 and the runner dependencies from section 3, and lists whatever is missing. Run it once after the cluster is up and the runner is registered.

### 2. GitHub secrets

| Secret | Purpose | Used by |
| --- | --- | --- |
| `HP_LOCAL_KUBECONFIG` | cluster-admin kubeconfig (base64) | all build / deploy / uninstall workflows |
| `HARBOR_USERNAME` / `HARBOR_PASSWORD` | Harbor login | all build / deploy workflows |
| `OAUTH2PROXY_CLIENT_ID` / `OAUTH2PROXY_CLIENT_SECRET` / `OAUTH2PROXY_COOKIE_SECRET` | oauth2-proxy GitHub OAuth app and cookie secret | build / deploy base |
| `GRAFANA_ADMIN_PASSWORD` | Grafana admin password (overrides the empty value in values.yaml) | deploy monitoring |

Write a `secrets.env` in the repo root (it is already in `.gitignore`), one `NAME=value` per line, then run `python scripts/set-github-secrets.py`. For the multi-line kubeconfig use `HP_LOCAL_KUBECONFIG_FILE=<path>` and the script base64-encodes it. Values are never printed.

### 3. Runner dependencies

The runner needs: `helm` (with OCI registry support), `kubectl`, the `helm-diff` plugin, `kubectl-kyverno` (installed via krew — workflows append `$env:KREW_ROOT\bin` to PATH), `tar` (to extract CRDs from charts) and PowerShell (`shell: pwsh`). `preflight.py` checks each one; on the runner itself you can also use `diagnose-runner.yml`.

### 4. Install Harbor (manual, one-off)

Pipelines pull charts from Harbor OCI, so Harbor must exist first:

```sh
helm repo add harbor https://helm.goharbor.io
helm repo update harbor
helm upgrade -i harbor -n harbor \
            harbor/harbor \
            --version 1.17.1 \
            -f ./base/external/harbor/values.yaml
```

Harbor's externalURL is `https://harbor.hanxux.local` and persistence uses `sc-nfs`. Afterwards, push Harbor's own chart into Harbor with [`workflow-pull-push-to-harbor.yml`](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/workflow-pull-push-to-harbor.yml).

### 5. Prepare NFS

Install an NFS server and export the directory following the [nfs-subdir-external-provisioner notes](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2nfs-subdir-external-provisioner.md). A cluster built with `bootstrap/` already has this; only point `server` in `base/external/nfs-subdir-external-provisioner/values.yaml` at the master. The provisioner itself is installed by the pipeline and creates the default StorageClass `sc-nfs` (required by Harbor, Grafana, Loki, Tempo and Kafka).

### 6. Push charts to Harbor

`python scripts/push-charts-to-harbor.py` dispatches [`workflow-pull-push-to-harbor.yml`](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/workflow-pull-push-to-harbor.yml) once per entry in `scripts/harbor-charts.json`, taking versions from `.github/chart-versions.json`. It pushes one chart at a time and waits for each run to finish; `--no-wait` queues them all, `--only cert-manager,argo-cd` limits the set, `--dry-run` just prints the plan.

The Harbor path convention is:

```
oci://harbor.hanxux.local/platform-tools-local/<helmRepoName>/<helmChartName>
```

This step is mandatory whenever you add or upgrade a component, otherwise the pipeline cannot pull the chart. When you trigger the workflow by hand the inputs are `helmRepoName` / `helmRepoURL` / `helmChartName` / `helmChartVersion`. cubefs is the exception: it has no Helm repository, so the pipeline clones the git repo and checks out a commit — nothing to push to Harbor.

### 7. Triggering the pipelines

```mermaid
flowchart LR
  subgraph TRIG["Triggers"]
    T1["push → main<br/>(paths filter)"]
    T2["workflow_dispatch"]
    T3["pull_request<br/>opened / synchronize"]
  end

  T1 --> W["workflow-base / -monitoring / -kafka / -argocd / -cubefs"]
  T2 --> W
  W --> B["build-*.yml<br/>1. helm lint (in-repo charts)<br/>2. helm diff upgrade (preview)<br/>3. kubectl kyverno test"]
  B --> D["deploy-*.yml<br/>1. kubectl apply --server-side (CRDs)<br/>2. helm upgrade -i --history-max 5"]
  D --> CLU[("Kubernetes cluster")]

  T3 --> B
  T3 --> V["validate-manifests.yml<br/>yamllint + kubeconform"]

  H[("Harbor OCI<br/>harbor.hanxux.local/platform-tools-local")] --- B
  H --- D
  M["workflow-upgrade-specific-helm-charts.yml<br/>manually upgrade 4 releases"] --> CLU
  UN["workflow-uninstall.yml<br/>manual uninstall"] --> CLU
```

- **push to `main`**: `workflow-base.yml` / `workflow-monitoring.yml` / `workflow-kafka.yml` / `workflow-argocd.yml` / `workflow-cubefs.yml` fire (with `paths` filters) and each runs `build → deploy`; runs on the same ref are serialized by `concurrency` (`cancel-in-progress: false`). The cubefs group skips Harbor and takes its chart from git.
- **PR**: only `build-*.yml` (lint / diff / policy tests) and `validate-manifests.yml` run — nothing is deployed.
- **Manual**: `workflow_dispatch` can run any workflow directly.
- **Static validation**: `validate-manifests.yml` runs yamllint 1.38.0 + kubeconform v0.8.0 on PRs and pushes (Helm template dirs and Kyverno test fixtures excluded).

## Day-to-day operations

### Add a component

1. Collect the chart's repo name, repo URL, chart name and version.
2. Add an entry to `scripts/harbor-charts.json` and push the chart to Harbor with `push-charts-to-harbor.py --only <chart name>`.
3. If a new namespace is needed, add `<ns>_namespace.yaml` under `base/helm-charts/base-ns/templates/`.
4. Create the component directory and its `values.yaml` (follow the style of sibling components).
5. Add a version key to `.github/chart-versions.json`.
6. Add a `helm diff upgrade` step to `build-*.yml` and a `helm upgrade -i` step to `deploy-*.yml` (reference the version as `"$env:<key>"`).
7. Push to `main` to deploy.

### Upgrade a component

1. Push the new chart version to Harbor with `push-charts-to-harbor.py --only <chart name>`.
2. Change only the version in `.github/chart-versions.json` (the `paths` filters already include that file, so a version bump triggers the matching pipeline).
3. Merge through a PR into `main`.

### Manually upgrade specific components

`config-syncer`, `harbor`, `kyverno` and `vpa` are upgraded via [`workflow-upgrade-specific-helm-charts.yml`](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/workflow-upgrade-specific-helm-charts.yml) (`Deploy Specific Helm Charts`), triggered manually. These releases get re-upgraded on every run because of checksum changes even when nothing changed, which is why they are kept out of the automatic pipelines.

### Uninstall a component

Use [`workflow-uninstall.yml`](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/workflow-uninstall.yml) and provide the release name and namespace.

## Policy as code (Kyverno)

9 policies under `base/external/kyverno/policies/`:

| Category | Policy | Purpose |
| --- | --- | --- |
| image | `disallow-latest-tag-external-images` | external images must not use the `latest` tag |
| image | `disallow-latest-tag-pod` | pod images must not use the `latest` tag |
| image | `redirect-registry` | rewrite images to a designated registry |
| resource | `container-request-limit` | containers must declare requests / limits |
| security | `disable-default-servicetoken-automount` | disable token automount on the default ServiceAccount |
| security | `psa` | Pod Security Admission constraints |
| security | `require-secret-for-sensitive-data` | sensitive data must come from a Secret |
| security | `require-secret-for-sensitive-data-pod` | same, at Pod level |
| traceability | `require-capsule-config` | resources must carry Capsule tenant configuration |

6 CLI test suites live in `base/external/kyverno/policy-tests/` (`kyverno-test-image` / `-resource` / `-mutate-security` / `-validate-security` / `-validate-security-baseline` / `-traceability`) and run in both the build and deploy stages:

```sh
kubectl kyverno test . -f kyverno-test-image.yaml
```

> **Note**: these policies are only unit-tested in the pipeline and never applied to the cluster; no workflow step applies `policies/`. To make them effective, apply the `policies/` directory manually once Kyverno is up.

## Observability

| Pillar | Components | Notes |
| --- | --- | --- |
| Metrics | kube-prometheus-stack + prometheus-rules + grafana-dashboards | 8 PrometheusRule templates, 18 Grafana dashboards; Prometheus has the remote-write receiver enabled |
| Logs | promtail → loki | Loki runs as SingleBinary (filesystem storage, 744h retention); its ruler points at Alertmanager and remote-writes to Prometheus; `log-reader` pod logs are scraped additionally |
| Traces | tempo + alloy | Grafana is preconfigured with Tempo and Loki datasources (including trace→logs correlation); Tempo's metrics generator writes back to Prometheus |
| Entry points | Grafana / Alertmanager / Prometheus | `grafana.hanxux.local`, `alertmanager.hanxux.local` (both behind oauth2-proxy with TLS), `prometheus.hanxux.local` |

## Known limitations & roadmap

**Current limitations**

- Kyverno policies are only CLI-tested and never applied to the cluster; the test step runs 6 commands sequentially and PowerShell does not abort on a non-zero exit in the middle, so **a failing test does not turn the pipeline red today** (the workflow comment also mentions setting `$ErrorActionPreference` explicitly).
- Some policy preconditions / exclusion lists have drifted from the current component inventory (e.g. the preconditions in `psa.yaml` and the exclusion list in `require-capsule-config.yaml`) and need a review.
- Alloy currently runs the chart's bundled example config (`alloy.configMap.content` is empty): discovery only, no actual collection. Its ingress references Faro port `12347`, but the Service does not expose the matching `extraPorts`.
- external-dns only enables its ServiceMonitor — no provider is configured, so DNS records are maintained manually; external-secrets installs the operator only, there is no `SecretStore` / `ExternalSecret` in the repo.
- The Prometheus ingress has neither auth annotations nor TLS (`annotations: {}` / `tls: []`); the policy-reporter ingress has no oauth2 annotations either.
- 6 components have their deploy steps commented out (jaeger, strimzi-kafka-operator, apicurio, kafka-config, kafka-ui-config, grafana-datasources); 8 directories hold configuration that no workflow references (istio, gitlab, elasticsearch, kibana, filebeat, logstash, skywalking, zookeeper).
- ECK installs the operator only; Elasticsearch / Kibana CRs (`monitoring/external/elasticsearch/es.yaml` and friends) must be applied manually.
- PRs from forks cannot read secrets, so the build stage fails at kubeconfig / Harbor login; only `validate-manifests.yml` is secret-free.
- argocd's `values.yaml` is a verbatim copy of the upstream defaults: no ingress and a ClusterIP server Service, so it is reachable only through `kubectl port-forward`; the guestbook sample images come from gcr.io (`guestbook-helm` overrides the tag to `1.0.0`) and `values-production.yaml` sets the Service to LoadBalancer, so both need adjusting for your environment.
- cubefs is pinned to tag `v3.3.2.150.0` (master's `statefulset-master.yaml` has a `.Value` typo that breaks rendering); the csi tolerations indentation bug is patched by the workflow, and that patch step fails loudly if the template layout changes when you bump the commit; `csi.storageClass.setToDefault: true` creates a default StorageClass `cfs-sc` that conflicts with `sc-nfs`; `auth_secret` is still the sample value `test-secret`.
- `base-ns` no longer templates the `observability` namespace (removed together with pact-broker), so the next base pipeline run prunes the `observability` namespace in the cluster along with anything left in it.
- Leftovers from the Alloy migration: the old `grafana-agent` release needs a manual `helm uninstall grafana-agent -n monitoring`; the ingress host stays `grafana-agent.hanxux.local` so the existing DNS record keeps resolving.
- The private IPs in `scripts/kubeadm-k8s.yaml` are the author's environment; the bootstrap token is now a placeholder.

**Roadmap**

- Actually apply the Kyverno policies to the cluster and make failing policy tests fail the pipeline.
- Write a real Alloy collection config (metrics / logs / traces) so the Tempo trace path is live.
- Configure an external-dns provider and an external-secrets SecretStore.
- Put the Prometheus / policy-reporter ingresses behind oauth2-proxy with TLS.
- Decide the fate of the commented-out components and the config-only directories (enable or delete).
- Replace the sample credentials in `base/external/cubefs/values.yaml` (`auth_secret: test-secret`).

## Contributing

1. Fork and replace IPs, domains and StorageClass names with your own environment.
2. Open a PR after changing values / manifests / workflows: the PR runs `build-*.yml` (lint, diff, policy tests) and `validate-manifests.yml` (yamllint, kubeconform).
3. Merging into `main` deploys automatically.

## License

[MIT](./LICENSE) © 2026 hangx969

## References

- [hangx969/learning-notes](https://github.com/hangx969/learning-notes): deployment notes and pitfalls for each component (Chinese)
- Upstream chart repositories and ArtifactHub pages: see "Full version matrix" above
