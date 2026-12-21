<div align="center">

# local-k8s-platform-tools

**用 GitHub Actions + Helm 把一整套 Kubernetes 平台组件声明式地装进本地集群**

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

## 这是什么

面向本地/实验集群的 Kubernetes 平台工具集。31 个 Helm release 的 values、命名空间、证书、告警规则、Grafana 仪表盘都在版本控制里，push 到 `main` 就跑完校验和部署。

- **单一版本来源**：所有 Helm Chart 版本集中在 [`.github/chart-versions.json`](./.github/chart-versions.json)，工作流运行时加载，改一处即可。
- **私有 chart 缓存**：chart 先推送到 Harbor OCI（`harbor.hanxux.local/platform-tools-local`），流水线只拉内网，不依赖公网仓库可用性。
- **策略即代码**：9 条 Kyverno 策略 + 6 组 CLI 单测，在流水线里执行。
- **静态校验**：`validate-manifests.yml` 用 yamllint + kubeconform 校验仓库内所有清单，PR 阶段即跑。
- **能力分层**：入口与认证、密钥与配置、策略与安全、多租户与资源治理、可观测性、消息队列、制品与存储、研发工具、GitOps 与分布式存储。

> 目标集群是作者本地 VMware 环境（域名 `*.hanxux.local`、VIP `192.168.40.199:16443`）。仓库里的 IP、域名、StorageClass 名称都带环境特征，fork 后需要按自己的环境替换。

## 架构

```mermaid
flowchart TB
  U["用户 / 浏览器"] --> ING
  CI["GitHub Actions<br/>self-hosted runner: windows-local"]

  subgraph K8S["Kubernetes v1.33.4 · kubeadm + keepalived/haproxy（VIP 192.168.40.199:16443）"]
    subgraph L1["入口与认证"]
      ING["ingress-nginx<br/>IngressClass: nginx-default"]
      AUTH["oauth2-proxy<br/>GitHub OAuth + Redis 会话"]
      CERT["cert-manager<br/>+ cert-manager-certificates"]
      DNS["external-dns"]
    end

    subgraph L2["密钥与配置"]
      ESO["external-secrets"]
      REL["reloader"]
      CS["config-syncer（kubed）"]
    end

    subgraph L3["策略与安全"]
      KYV["kyverno"]
      PR["policy-reporter"]
      TRIVY["trivy-operator"]
    end

    subgraph L4["多租户与资源治理"]
      CAP["capsule + capsule-tenants"]
      GOLD["goldilocks"]
      VPA["vpa"]
    end

    subgraph L5["可观测性"]
      PROM["kube-prometheus-stack<br/>+ prometheus-rules + grafana-dashboards"]
      LOGS["loki + promtail"]
      TRACES["tempo + alloy"]
      ECK["eck-operator"]
    end

    subgraph L6["消息队列"]
      KAFKA["kafka（Bitnami · ZooKeeper 模式）"]
      KUI["kafka-ui"]
    end

    subgraph L7["制品与存储"]
      HARBOR["harbor"]
      NFS["nfs-subdir-external-provisioner<br/>StorageClass: sc-nfs（默认）"]
    end

    subgraph L8["研发工具"]
      JENKINS["jenkins"]
    end

    subgraph L9["GitOps 与分布式存储"]
      ARGO["argocd<br/>+ guestbook 示例应用"]
      CUBEFS["cubefs<br/>master / meta / data / object / csi"]
    end
  end

  ING -->|"auth-url / auth-signin 前置认证"| AUTH
  ING --> PROM
  ING --> KUI
  ING --> JENKINS
  ING --> HARBOR
  NFS --> SRV[("NFS Server<br/>192.168.40.180:/data/nfs_pro/")]
  CI -->|"helm upgrade -i"| K8S
  CI -->|"helm pull / push"| HARBOR
```

## 组件清单

版本号与 `.github/chart-versions.json` 一致；`Chart` 列是 Harbor OCI 路径里的 `仓库名/chart 名`。

**部署方式说明**

| 标记 | 含义 |
| --- | --- |
| CI 自动 | `push main` 触发 `workflow-*.yml` → build → deploy |
| 手动工作流 | 由 `Deploy Specific Helm Charts`（`workflow-upgrade-specific-helm-charts.yml`）手动升级 |
| 已注释 | 部署步骤在工作流中被注释，当前不会部署 |
| 仅配置 | 仓库里只有 values/清单，没有任何工作流引用 |

### 平台基线

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| base-ns（release `commoninfra`） | 本仓库 chart | 1.0.0 | kube-system | CI 自动 |
| capsule-tenants | 本仓库 chart | 1.0.0 | capsule-system | CI 自动 |
| cert-manager-certificates | 本仓库 chart | 1.0.0 | cert-manager | CI 自动 |

`base-ns` 一次性创建 26 个命名空间，含 `argocd` 和 `cubefs`。`cert-manager-certificates` 创建 1 个 ClusterIssuer（selfsigned）和 7 张 Certificate：alertmanager、goldilocks、grafana、harbor、kafka-ui、oauth2proxy、policy-reporter。letsencrypt ClusterIssuer 和 app01 证书模板整份被注释掉了。`capsule-tenants` 创建 `hangx`、`hangx-2` 两个租户。

### 入口与认证

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| ingress-nginx | ingress-nginx/ingress-nginx | 4.13.0 | ingress-nginx | CI 自动 |
| oauth2-proxy | oauth2-proxy/oauth2-proxy | 7.12.19 | oauth2-proxy | CI 自动 |
| cert-manager | jetstack/cert-manager | v1.18.2 | cert-manager | CI 自动 |
| external-dns | external-dns/external-dns | 1.17.0 | external-dns | CI 自动 |

IngressClass 为 `nginx-default`（集群默认）。oauth2-proxy 作为 nginx 的 forward-auth 层：Grafana、Alertmanager、goldilocks、kafka-ui 的 Ingress 都带 `auth-url` / `auth-signin` 注解，登录走 GitHub OAuth，会话存 Redis。

### 密钥与配置

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| external-secrets | external-secrets/external-secrets | 0.18.2 | external-secrets | CI 自动 |
| reloader | stakater/reloader | 2.1.5 | reloader | CI 自动 |
| config-syncer（kubed） | appscode/kubed | v0.13.2 | config-syncer | 手动工作流 |

### 策略与安全

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| kyverno | kyverno/kyverno | 3.4.4 | kyverno | 手动工作流 |
| policy-reporter | policy-reporter/policy-reporter | 3.3.1 | policy-reporter | CI 自动 |
| trivy-operator | aqua/trivy-operator | 0.29.3 | trivy-system | CI 自动 |

### 多租户与资源治理

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| capsule | projectcapsule/capsule | 0.10.0 | capsule-system | CI 自动 |
| goldilocks | fairwinds-stable/goldilocks | 9.0.2 | goldilocks | CI 自动 |
| vpa | fairwinds-stable/vpa | 4.7.2 | vpa | 手动工作流 |

### 可观测性

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| kube-prometheus-stack | prometheus-community/kube-prometheus-stack | 75.10.0 | monitoring | CI 自动 |
| prometheus-rules | 本仓库 chart | 1.0.0 | monitoring | CI 自动（build 中 diff 已注释） |
| grafana-dashboards | 本仓库 chart | 1.0.0 | monitoring | CI 自动（build 中 diff 已注释） |
| loki | grafana/loki | 6.31.0 | monitoring | CI 自动 |
| promtail | grafana/promtail | 6.17.0 | monitoring | CI 自动 |
| tempo | grafana/tempo | 1.23.2 | monitoring | CI 自动 |
| alloy | grafana/alloy | 1.17.0 | monitoring | CI 自动 |
| eck-operator | elastic/eck-operator | 3.0.0 | eck-system | CI 自动 |
| jaeger | jaegertracing/jaeger | 3.4.1 | monitoring | 已注释 |

### 消息队列

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| kafka（Bitnami，ZooKeeper 模式，3 broker） | bitnami/kafka | 30.1.8 | logging | CI 自动 |
| kafka-ui | kafka-ui/kafka-ui | 0.7.6 | kafka | CI 自动 |
| strimzi-kafka-operator | strimzi/strimzi-kafka-operator | 0.46.1 | kafka | 已注释 |
| kafka-config / kafka-ui-config / apicurio | 本仓库 chart | 1.0.0 | kafka / apicurio | 已注释 |

### 制品与存储

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| harbor | harbor/harbor | 1.17.1 | harbor | 手动工作流（首次需手动安装） |
| nfs-subdir-external-provisioner | nfs-subdir-external-provisioner/nfs-subdir-external-provisioner | 4.0.18 | nfs-system | CI 自动 |

### 研发工具

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| jenkins | jenkins/jenkins | 5.8.68 | jenkins | CI 自动 |

### GitOps 与分布式存储

| 组件 | Chart | 版本 | 命名空间 | 部署方式 |
| --- | --- | --- | --- | --- |
| argocd | argo/argo-cd | 8.3.1 | argocd | CI 自动 |
| guestbook 示例（AppProject + 2 个 Application） | 清单（`base/external/argocd/`） | - | argocd | CI 自动（随 argocd 流水线 apply） |
| cubefs | cubefs-helm/cubefs（git） | commit `6a78f05`（tag v3.3.2.150.0） | cubefs | CI 自动 |

argocd 流水线在 `helm upgrade` 之后等待 `applications` / `applicationsets` / `appprojects` 三个 CRD 就绪，再 apply `appproject-demo.yaml` 与两个 guestbook Application（`guestbook` 走纯清单、`guestbook-helm` 走 `helm-guestbook` chart）。`appset-demo.yaml`、`argo-gateway.yaml`、`argo-vs.yaml` 未接入：前者的 dev / staging 目标集群是占位地址且不在 `appprj-demo` 允许列表内，后两者依赖 Istio CRD。

cubefs 的 chart 没有 Helm 仓库，工作流直接 clone `cubefs/cubefs-helm`，checkout 到 `chart-versions.json` 里 pin 的 commit。pin 在 tag 上，是因为 master 分支的 `statefulset-master.yaml` 有 `.Value` 拼写错误，渲染会失败。build 阶段先检查节点是否带齐 `component.cubefs.io/{master,metanode,datanode,objectnode,csi}=enabled` 标签，缺了就失败并打印 `kubectl label` 命令。datanode 用 hostPath `/data0`，这个目录要事先在节点上建好。csi 的 tolerations 模板在上游有缩进缺陷，nodeSelector 和 tolerations 同时设置时会渲染出非法 YAML，所以工作流在 clone 之后按行修正缩进，`base/external/cubefs/values.yaml` 不动。

### 仅保留配置（未接入流水线）

- `base/external/`：istio、gitlab
- `monitoring/external/`：elasticsearch、kibana、filebeat、logstash、skywalking、zookeeper

istio 的三个 values 只保留实际生效的安装参数（base 的 `enableCRDTemplates`、istiod 的镜像仓库 / 资源 / accessLog、gateway 的 NodePort 与最小副本数），其余与 chart 默认值一致。

<details>
<summary>完整版本矩阵（仓库地址 / Releases / ArtifactHub）</summary>

| Repo Name | Repo URL | Chart | 版本 | Releases | ArtifactHub |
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
| cubefs-helm（git，无 Helm 仓库） | https://github.com/cubefs/cubefs-helm | cubefs | v3.3.2.150.0（commit `6a78f05`） | [releases](https://github.com/cubefs/cubefs/releases) | N/A |
| jaegertracing | https://jaegertracing.github.io/helm-charts | jaeger | 3.4.1 | [releases](https://github.com/jaegertracing/helm-charts/releases) | [artifacthub](https://artifacthub.io/packages/helm/jaegertracing/jaeger) |
| jenkins | https://charts.jenkins.io | jenkins | 5.8.68 | [chart](https://github.com/jenkinsci/helm-charts/tree/main/charts/jenkins) | [artifacthub](https://artifacthub.io/packages/helm/jenkinsci/jenkins) |

</details>

<details>
<summary>各组件的部署笔记（hangx969/learning-notes）</summary>

| 组件 | 笔记 |
| --- | --- |
| cert-manager | [helm 部署 certmanager](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2certmanager.md) |
| config-syncer（kubed） | [helm 部署 config-syncer](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2config-syncer(kubed).md) |
| ingress-nginx | [helm 部署 ingress-nginx](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2ingress-nginx.md) |
| external-dns | [helm 部署 external-dns](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2external-dns.md) |
| external-secrets | [helm 部署 external-secrets](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2external-secrets.md) |
| oauth2-proxy | [helm 部署 oauth2-proxy](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2oauth2proxy.md) |
| trivy-operator | [helm 部署 trivy-operator](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2trivy-operator.md) |
| kyverno / policy-reporter | [helm 部署 kyverno 和 policy-reporter](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2kyverno%E5%92%8Cpolicy-reporter.md) |
| capsule | [helm 部署 capsule](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2capsule.md) |
| reloader | [helm 部署 reloader](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2reloader.md) |
| nfs-subdir-external-provisioner | [helm 部署 nfs-subdir-external-provisioner](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2nfs-subdir-external-provisioner.md) |
| harbor | [helm 部署 harbor](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm_E9%83%A8%E7%BD%B2harbor.md) |
| alloy（替代 grafana-agent） | [Loki / promtail / tempo / agent 全家桶](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2Loki-promtail-tempo-grafanaAgent%E5%85%A8%E5%AE%B6%E6%A1%B6.md) |
| kube-prometheus-stack | [helm 部署 prometheus-stack 全家桶](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署prometheus-stack全家桶.md) |
| loki / promtail / tempo | [helm 部署 Loki-promtail-tempo 全家桶](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署Loki-promtail-tempo-grafanaAgent全家桶.md) |
| strimzi / kafka-ui | [helm 部署 kafka](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署kafka.md) |
| vpa | [helm 部署 vpa](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署vpa.md) |
| goldilocks | [helm 部署 goldilocks](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署goldilock.md) |
| jaeger | [helm 部署 jaeger](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm部署jaeger.md) |
| jenkins | [helm 部署 jenkins](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2jenkins.md) |
| eck-operator | [Operator 部署 ECK 日志收集平台](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/Monitoring-Logging/Operator部署ECK日志收集平台.md) |
| 集群安装 | [基于 RockyLinux 安装 k8s 1.33](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/k8s-installation-management/%E5%AE%89%E8%A3%85k8s-1.33-%E5%9F%BA%E4%BA%8Erockylinux.md) |
| GitHub Actions 部署 helm chart | [使用 GitHub Action 部署 helm chart](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/k8s-CICD/%E4%BD%BF%E7%94%A8github%20action%E9%83%A8%E7%BD%B2helmchart.md) |

</details>

## 目录结构

```
local-k8s-platform-tools
├── .github/
│   ├── chart-versions.json               # 所有 Helm Chart 版本的唯一来源
│   └── workflows/
│       ├── workflow-base.yml             # base：build → deploy（push main / 手动）
│       ├── workflow-monitoring.yml       # monitoring：build → deploy
│       ├── workflow-kafka.yml            # kafka：build → deploy
│       ├── workflow-argocd.yml           # argocd：build → deploy（+ guestbook 清单）
│       ├── workflow-cubefs.yml           # cubefs：build → deploy（git chart）
│       ├── build-*.yml                   # 校验：helm lint / helm diff / kyverno test
│       ├── deploy-*.yml                  # 部署：CRD server-side apply + helm upgrade -i
│       ├── workflow-pull-push-to-harbor.yml          # 手动：拉取 chart 并推送到 Harbor
│       ├── workflow-upgrade-specific-helm-charts.yml # 手动：升级 4 个特定 release
│       ├── workflow-uninstall.yml        # 手动：卸载指定 release
│       ├── validate-manifests.yml        # PR / push：yamllint + kubeconform
│       └── diagnose-runner.yml           # 手动：runner 环境自检
├── base/
│   ├── external/                         # 外部 chart 的 values（按组件分目录）
│   └── helm-charts/                      # 自研 chart：base-ns / capsule-tenants / cert-manager-certificates
├── monitoring/
│   ├── external/                         # 外部 chart 的 values
│   └── helm-charts/                      # 自研 chart：prometheus-rules / grafana-dashboards / grafana-datasources
├── kafka/
│   ├── external/                         # 外部 chart 的 values
│   └── helm-charts/                      # 自研 chart：kafka-config / kafka-ui-config / apicurio
├── scripts/                              # kubeadm 参考配置、apiserver 探活、k9s 安装、3 个 Python 脚本与 chart 清单
├── bootstrap/                            # 从三台裸虚拟机搭集群：shell + ssh，按阶段执行
│   ├── bootstrap.sh                      # 驱动：check / os / runtime / k8s / nfs / init / cni / join / addons / verify
│   ├── cluster.env.example               # 节点、软件源、网络、插件的配置模板
│   └── README.md                         # 使用说明
├── .yamllint.yaml
├── LICENSE
└── README.md / README_en.md
```

## 集群自动化（bootstrap）

`bootstrap/` 用 shell + ssh 在三台已装好 Rocky Linux 9 或 10 的虚拟机上搭出集群，同时完成本仓库需要的前置配置：五个 `component.cubefs.io/*` 节点标签、`/data0` 数据目录、master 上的 NFS export、metrics-server 和 helm。虚拟机本身要手动创建，脚本只管虚拟机里面的配置。

```sh
cd bootstrap
cp cluster.env.example cluster.env   # 改节点名、IP、网卡
bash bootstrap.sh all --config cluster.env
```

当前版本支持 Rocky Linux 9/10、Kubernetes 1.35 和单 master；`--dry-run` 只打印将要执行的 ssh 命令。完整说明见 [bootstrap/README.md](bootstrap/README.md)。

## 部署流程

runner 要手工准备，集群和 NFS export 可以用上一节的 `bootstrap/` 搭出来，其余前置条件用脚本完成。脚本只用 Python 3 标准库，`set-github-secrets.py` 另需 `pynacl`。

| 脚本 | 作用 |
| --- | --- |
| `scripts/preflight.py` | 只读检查：本地工具、集群版本、节点标签、StorageClass、Harbor、GitHub secrets 与 runner |
| `scripts/set-github-secrets.py` | 从 `secrets.env` 上传第 2 节的 7 个 secret |
| `scripts/push-charts-to-harbor.py` | 按 `scripts/harbor-charts.json` 逐个触发第 6 节的推送工作流 |

后两个脚本要 token（设 `GITHUB_TOKEN` 或传 `--token-file`），也都支持 `--dry-run`。

### 1. 前置条件

1. 一个可用的 Kubernetes 集群，仓库验证版本是 v1.33.4，kubeconform 按 `1.33.0` 的 schema 校验。`scripts/kubeadm-k8s.yaml` 是作者的 kubeadm 参考配置：VIP `192.168.40.199:16443`、podSubnet `172.16.0.0/16`、serviceSubnet `10.96.0.0/16`、kube-proxy ipvs、cgroupDriver systemd。没有现成集群时用 `bootstrap/` 从三台虚拟机搭一个。
2. 本地已安装 [kubectl](https://kubernetes.io/docs/tasks/tools/) 和 [helm](https://helm.sh/docs/intro/install/)。
3. 一台 Windows self-hosted runner，标签 `windows-local`（安装方式见[笔记](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/k8s-CICD/%E4%BD%BF%E7%94%A8github%20action%E9%83%A8%E7%BD%B2helmchart.md#%E5%87%86%E5%A4%87%E5%B7%A5%E4%BD%9C)）。
4. 一台 NFS 服务器（本仓库配置为 `192.168.40.180:/data/nfs_pro/`）。用 `bootstrap/` 搭的集群，export 在 master 上，地址填 master 的 IP。

`python scripts/preflight.py` 会把这些连同第 2、3 节的 secret 与 runner 依赖一起检查，缺什么直接列出来。集群建好、runner 注册完之后先跑一遍。

### 2. GitHub Secrets

| Secret | 用途 | 使用位置 |
| --- | --- | --- |
| `HP_LOCAL_KUBECONFIG` | 集群管理员 kubeconfig（base64） | 所有 build / deploy / uninstall 工作流 |
| `HARBOR_USERNAME` / `HARBOR_PASSWORD` | Harbor 登录 | 所有 build / deploy 工作流 |
| `OAUTH2PROXY_CLIENT_ID` / `OAUTH2PROXY_CLIENT_SECRET` / `OAUTH2PROXY_COOKIE_SECRET` | oauth2-proxy 的 GitHub OAuth 应用与 cookie 密钥 | build / deploy base |
| `GRAFANA_ADMIN_PASSWORD` | Grafana admin 密码（覆盖 values 中的空值） | deploy monitoring |

在仓库根目录写一个 `secrets.env`（已在 `.gitignore` 里），每行一个 `NAME=value`，然后跑 `python scripts/set-github-secrets.py`。多行的 kubeconfig 用 `HP_LOCAL_KUBECONFIG_FILE=<路径>`，脚本会做 base64。值不会打印出来。

### 3. Runner 依赖

runner 上需要：`helm`（含 OCI registry 支持）、`kubectl`、`helm-diff` 插件、`kubectl-kyverno`（通过 krew 安装，工作流会把 `$env:KREW_ROOT\bin` 加入 PATH）、`tar`（解压 chart 里的 CRD）、PowerShell（`shell: pwsh`）。`preflight.py` 会逐个检查，runner 上也可以用 `diagnose-runner.yml` 自检。

### 4. 安装 Harbor（手动，一次性）

流水线从 Harbor OCI 拉 chart，所以 Harbor 必须先就绪：

```sh
helm repo add harbor https://helm.goharbor.io
helm repo update harbor
helm upgrade -i harbor -n harbor \
            harbor/harbor \
            --version 1.17.1 \
            -f ./base/external/harbor/values.yaml
```

Harbor 的 externalURL 为 `https://harbor.hanxux.local`，持久化走 `sc-nfs`。安装完成后，用 [`workflow-pull-push-to-harbor.yml`](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/workflow-pull-push-to-harbor.yml) 把 harbor 自己的 chart 也推一份到 Harbor。

### 5. 准备 NFS

按 [nfs-subdir-external-provisioner 笔记](https://github.com/hangx969/learning-notes/blob/main/Docker-Kubernetes/helm/helm%E9%83%A8%E7%BD%B2nfs-subdir-external-provisioner.md) 装好 NFS 服务并 export 目录；用 `bootstrap/` 搭的集群这一步已经做完，只需把 `base/external/nfs-subdir-external-provisioner/values.yaml` 里的 `server` 指向 master。provisioner 本身由流水线安装，它会创建默认 StorageClass `sc-nfs`（Harbor、Grafana、Loki、Tempo、Kafka 都依赖它）。

### 6. 推送 chart 到 Harbor

`python scripts/push-charts-to-harbor.py` 按 `scripts/harbor-charts.json` 逐个触发 [`workflow-pull-push-to-harbor.yml`](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/workflow-pull-push-to-harbor.yml)，版本号取自 `.github/chart-versions.json`。默认一次推一个，等上一个跑完再发下一个；`--no-wait` 全部排队，`--only cert-manager,argo-cd` 只推指定的，`--dry-run` 只打印计划。

Harbor 内的路径约定：

```
oci://harbor.hanxux.local/platform-tools-local/<helmRepoName>/<helmChartName>
```

新增或升级组件时都要先做这一步，否则流水线拉不到 chart。手工触发工作流时入参是 `helmRepoName` / `helmRepoURL` / `helmChartName` / `helmChartVersion`。cubefs 例外：它没有 Helm 仓库，流水线直接 clone git 仓库并按 commit checkout，不需要推 Harbor。

### 7. 触发流水线

```mermaid
flowchart LR
  subgraph TRIG["触发"]
    T1["push → main<br/>（paths 过滤）"]
    T2["workflow_dispatch"]
    T3["pull_request<br/>opened / synchronize"]
  end

  T1 --> W["workflow-base / -monitoring / -kafka / -argocd / -cubefs"]
  T2 --> W
  W --> B["build-*.yml<br/>1. helm lint（自研 chart）<br/>2. helm diff upgrade（预览）<br/>3. kubectl kyverno test"]
  B --> D["deploy-*.yml<br/>1. kubectl apply --server-side（CRD）<br/>2. helm upgrade -i --history-max 5"]
  D --> CLU[("Kubernetes 集群")]

  T3 --> B
  T3 --> V["validate-manifests.yml<br/>yamllint + kubeconform"]

  H[("Harbor OCI<br/>harbor.hanxux.local/platform-tools-local")] --- B
  H --- D
  M["workflow-upgrade-specific-helm-charts.yml<br/>手动升级 4 个 release"] --> CLU
  UN["workflow-uninstall.yml<br/>手动卸载"] --> CLU
```

- **push 到 `main`**：`workflow-base.yml` / `workflow-monitoring.yml` / `workflow-kafka.yml` / `workflow-argocd.yml` / `workflow-cubefs.yml` 按 `paths` 过滤触发，各自 `build → deploy`；同一分支用 `concurrency` 串行（`cancel-in-progress: false`）。cubefs 组不走 Harbor，chart 来自 git。
- **PR**：只跑 `build-*.yml`（lint / diff / 策略单测）和 `validate-manifests.yml`，不会部署。
- **手动**：`workflow_dispatch` 可直接跑任意工作流。
- **静态校验**：`validate-manifests.yml` 在 PR 与 push 时用 yamllint 1.38.0 + kubeconform v0.8.0 校验仓库内清单（Helm 模板目录与 Kyverno 测试夹具除外）。

## 日常操作

### 新增组件

1. 确认 chart 的仓库名、仓库 URL、chart 名、版本。
2. 在 `scripts/harbor-charts.json` 里加一条，用 `push-charts-to-harbor.py --only <chart 名>` 推到 Harbor。
3. 如需新命名空间，在 `base/helm-charts/base-ns/templates/` 下加一个 `<ns>_namespace.yaml`。
4. 新建组件目录与 `values.yaml`（参考同目录其他组件的写法）。
5. 在 `.github/chart-versions.json` 里加一个版本键。
6. 在 `build-*.yml` 加 `helm diff upgrade` 步骤，在 `deploy-*.yml` 加 `helm upgrade -i` 步骤（版本用 `"$env:<键名>"` 引用）。
7. push 到 `main` 触发部署。

### 升级组件

1. 用 `push-charts-to-harbor.py --only <chart 名>` 把新版本 chart 推到 Harbor。
2. 只改 `.github/chart-versions.json` 里的版本号（`paths` 过滤已包含该文件，改版本会触发对应流水线）。
3. 通过 PR 合并到 `main`。

### 手动升级特定组件

`config-syncer`、`harbor`、`kyverno`、`vpa` 走 [`workflow-upgrade-specific-helm-charts.yml`](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/workflow-upgrade-specific-helm-charts.yml)（`Deploy Specific Helm Charts`），手动触发即可。即使配置没变，这几个 release 也会因为 checksum 变化被重新升级，所以不放进自动流水线。

### 卸载组件

用 [`workflow-uninstall.yml`](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/workflow-uninstall.yml)，提供 release 名和命名空间。

## 策略即代码（Kyverno）

`base/external/kyverno/policies/` 下 9 条策略：

| 分类 | 策略 | 作用 |
| --- | --- | --- |
| image | `disallow-latest-tag-external-images` | 外部镜像禁止使用 `latest` 标签 |
| image | `disallow-latest-tag-pod` | Pod 镜像禁止使用 `latest` 标签 |
| image | `redirect-registry` | 镜像重定向到指定仓库 |
| resource | `container-request-limit` | 容器必须声明 requests / limits |
| security | `disable-default-servicetoken-automount` | 关闭 default ServiceAccount 的 token 自动挂载 |
| security | `psa` | Pod Security Admission 相关约束 |
| security | `require-secret-for-sensitive-data` | 敏感数据必须来自 Secret |
| security | `require-secret-for-sensitive-data-pod` | 同上（Pod 维度） |
| traceability | `require-capsule-config` | 资源必须带 Capsule 租户配置 |

`base/external/kyverno/policy-tests/` 下 6 组 CLI 单测（`kyverno-test-image` / `-resource` / `-mutate-security` / `-validate-security` / `-validate-security-baseline` / `-traceability`），在 build 与 deploy 阶段都会执行：

```sh
kubectl kyverno test . -f kyverno-test-image.yaml
```

> **注意**：这些策略只在流水线里做 CLI 单测，没有应用到集群，仓库里没有任何 `kubectl apply` 策略的步骤。要让策略生效，等 Kyverno 就绪后手动 apply `policies/` 目录。

## 可观测性

| 维度 | 组件 | 说明 |
| --- | --- | --- |
| 指标 | kube-prometheus-stack + prometheus-rules + grafana-dashboards | 8 套 PrometheusRule 模板、18 张 Grafana 仪表盘；Prometheus 开启 remote-write receiver |
| 日志 | promtail → loki | Loki 为 SingleBinary（filesystem 存储、保留 744h），ruler 指向 Alertmanager 并 remote-write 到 Prometheus；额外采集 `log-reader` Pod 日志 |
| 链路 | tempo + alloy | Grafana 已配置 Tempo 与 Loki 数据源（含 trace→logs 关联）；Tempo 开启 metrics generator 并回写 Prometheus |
| 入口 | Grafana / Alertmanager / Prometheus | `grafana.hanxux.local`、`alertmanager.hanxux.local`（均带 oauth2-proxy 前置认证与 TLS）、`prometheus.hanxux.local` |

## 已知限制与 Roadmap

**当前限制**

- Kyverno 策略只做 CLI 单测，未应用到集群；且单测步骤是 6 条顺序命令，PowerShell 不会因为中间某条非零退出而中断，**单测失败目前不会让流水线变红**（工作流注释里也提到需要显式设置 `$ErrorActionPreference`）。
- 部分策略的 preconditions / 排除列表已落后于当前组件清单（例如 `psa.yaml` 的前置条件、`require-capsule-config.yaml` 的排除列表），需要按现状复核。
- Alloy 目前使用 chart 自带的示例配置（`alloy.configMap.content` 为空），只做服务发现，没有实际采集；Ingress 引用了 Faro 端口 `12347`，但 Service 未暴露对应 `extraPorts`。
- external-dns 只开了 ServiceMonitor，没有配置 provider，域名需要手工维护；external-secrets 只装了 operator，仓库里没有 `SecretStore` / `ExternalSecret`。
- Prometheus Ingress 没有认证注解也没有 TLS（`annotations: {}` / `tls: []`），policy-reporter Ingress 同样没有 oauth2 注解。
- 6 个组件的部署步骤被注释（jaeger、strimzi-kafka-operator、apicurio、kafka-config、kafka-ui-config、grafana-datasources）；8 个目录只有配置没有工作流引用（istio、gitlab、elasticsearch、kibana、filebeat、logstash、skywalking、zookeeper）。
- ECK 只装了 operator，Elasticsearch / Kibana 等 CR（`monitoring/external/elasticsearch/es.yaml` 等）需要手动 apply。
- fork 的 PR 拿不到 secrets，build 阶段会在 kubeconfig / Harbor 登录处失败；只有 `validate-manifests.yml` 不依赖 secrets。
- argocd 的 `values.yaml` 是上游默认值的原样拷贝：没有 Ingress，server Service 为 ClusterIP，只能 `kubectl port-forward` 访问；guestbook 示例镜像来自 gcr.io（`guestbook-helm` 覆盖为 tag `1.0.0`），`values-production.yaml` 把 Service 设为 LoadBalancer，需要按环境调整。
- cubefs 的 chart pin 在 tag `v3.3.2.150.0`（master 的 `statefulset-master.yaml` 有 `.Value` 拼写错误，渲染会失败）；csi tolerations 缩进缺陷由工作流补丁修正，升级 chart commit 时若模板结构变化，补丁步骤会直接报错；`csi.storageClass.setToDefault: true` 会创建默认 StorageClass `cfs-sc`，与 `sc-nfs` 冲突；`auth_secret` 仍是示例值 `test-secret`。
- `base-ns` 已移除 `observability` 命名空间模板（随 pact-broker 一起移除），下次 base 流水线会把集群里的 `observability` 命名空间连同其中残留对象一起 prune 掉。
- Alloy 迁移遗留：旧 release `grafana-agent` 需要手动 `helm uninstall grafana-agent -n monitoring`；Ingress 域名沿用 `grafana-agent.hanxux.local`（为保留已有 DNS 记录）。
- `scripts/kubeadm-k8s.yaml` 里的内网 IP 是作者环境；bootstrap token 已改为占位符。

**Roadmap**

- 把 Kyverno 策略真正应用到集群，并让单测失败能阻断流水线。
- 为 Alloy 写入真实的采集配置（metrics / logs / traces），打通 Tempo 链路上报。
- 为 external-dns 配置 provider、为 external-secrets 配置 SecretStore。
- 给 Prometheus / policy-reporter 的 Ingress 补上 oauth2-proxy 前置认证与 TLS。
- 决定被注释组件与「仅配置」目录的去留（启用或删除）。
- 替换 `base/external/cubefs/values.yaml` 里的示例凭据（`auth_secret: test-secret`）。

## 贡献

1. Fork 后按自己的环境替换 IP、域名、StorageClass 名称。
2. 改 values / 清单 / 工作流后提 PR：PR 会跑 `build-*.yml`（lint、diff、策略单测）与 `validate-manifests.yml`（yamllint、kubeconform）。
3. 合并到 `main` 后自动部署。

## License

[MIT](./LICENSE) © 2026 hangx969

## 参考

- [hangx969/learning-notes](https://github.com/hangx969/learning-notes)：各组件的部署笔记与踩坑记录
- 各 chart 官方仓库与 ArtifactHub 页面：见上文「完整版本矩阵」
