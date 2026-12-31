<div align="center">

# local-k8s-platform-tools

**用 Flux CD 把一套 Kubernetes 平台组件声明式地部署到本地集群**

[简体中文](./README.md) · [English](./README_en.md)

![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)
![GitOps](https://img.shields.io/badge/GitOps-Flux%20v2.10-5468FF?logo=flux&logoColor=white)
[![Validate Manifests](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-manifests.yml/badge.svg)](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-manifests.yml)
[![Validate Charts](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-charts.yml/badge.svg)](https://github.com/hangx969/local-k8s-platform-tools/actions/workflows/validate-charts.yml)

</div>

## 这是什么

面向本地 / 实验集群的平台工具集，分两部分：

- **`bootstrap/`**：用 shell + ssh 在几台 Rocky Linux 虚拟机上从零搭出集群，见 [bootstrap/README.md](bootstrap/README.md)。
- **Flux 部署**：集群内的 Flux 持续拉取本仓库 `main` 分支，把下面的组件部署进集群。GitHub Actions 只做校验，不接触集群。

chart 来自公开的 Helm 仓库或本仓库，镜像来自公开镜像站。密码不进 Git，由你手工建成 Secret，HelmRelease 用 `valuesFrom` 引用。

## 架构

```mermaid
flowchart LR
  GIT["GitHub main 分支"] -->|"GitRepository，每 5 分钟"| FLUX
  subgraph CLUSTER["Kubernetes 集群"]
    FLUX["Flux<br/>source / kustomize / helm controller"]
    FLUX --> FS["flux-system<br/>HelmRepository 与各 Kustomization"]
    FS --> BASE["base<br/>命名空间、CubeFS、cert-manager、Capsule 等"]
    BASE --> MON["monitoring"]
    BASE --> ARGO["argocd"] --> APPS["argocd-apps"]
    BASE --> KYV["kyverno"] --> POL["kyverno-policies"]
  end
```

箭头是 `dependsOn` 顺序，定义在 [kustomizations.yaml](clusters/local/flux-system/kustomizations.yaml)。所有 HelmRelease、values ConfigMap 和 Secret 都在 `flux-apps` 命名空间，组件本身装到各自的目标命名空间。

可观测性的数据流：

```mermaid
flowchart LR
  PODS["Pod 日志"] --> ALLOY["Alloy（DaemonSet）"] --> LOKI["Loki"] --> GRAFANA["Grafana"]
  APPS["应用的 OTLP trace"] -->|"alloy.monitoring.svc 4317 / 4318"| ALLOY --> TEMPO["Tempo"] --> GRAFANA
  PROM["Prometheus"] --> GRAFANA
  LOKI & TEMPO -->|"规则与 trace 指标 remote-write"| PROM
```

## 组件清单

共 22 个 HelmRelease，部署 21 个，Harbor 暂不部署。版本以各组件目录下的 `helmrelease.yaml` 为准。

| 组件 | chart 版本 | 命名空间 | 来源 |
| --- | --- | --- | --- |
| base-ns | 本仓库 | kube-system | `base/helm-charts/base-ns`，创建 18 个命名空间 |
| cubefs | 本仓库（3.2.0，镜像 v3.5.0） | cubefs | `base/external/cubefs/chart`，提供默认 StorageClass `sc-cfs` |
| cert-manager | v1.22.0 | cert-manager | charts.jetstack.io |
| cert-manager-certificates | 本仓库 | cert-manager | 自签名 ClusterIssuer |
| capsule | 0.16.1 | capsule-system | projectcapsule.github.io |
| capsule-tenants | 本仓库 | capsule-system | 租户 `hangx`、`hangx-2` |
| reloader | 2.2.21 | reloader | stakater.github.io |
| policy-reporter | 3.11.2 | policy-reporter | kyverno.github.io |
| trivy-operator | 0.39.0 | trivy-system | aquasecurity.github.io |
| vpa | 5.2.3 | vpa | charts.fairwinds.com |
| goldilocks | 11.3.3 | goldilocks | charts.fairwinds.com |
| jenkins | 5.19.0 | jenkins | charts.jenkins.io |
| harbor（暂不部署） | 1.20.0 | harbor | helm.goharbor.io |
| kube-prometheus-stack | 97.0.0 | monitoring | prometheus-community.github.io |
| prometheus-rules | 本仓库 | monitoring | 7 个告警规则模板 |
| grafana-dashboards | 本仓库 | monitoring | 12 张仪表盘 |
| alloy | 1.17.0 | monitoring | grafana.github.io |
| loki | 22.8.3 | monitoring | grafana-community.github.io |
| tempo | 3.2.2 | monitoring | grafana-community.github.io |
| eck-operator | 3.6.0 | eck-system | helm.elastic.co |
| argocd | 10.21.2 | argocd | argoproj.github.io |
| kyverno | 3.9.2 | kyverno | kyverno.github.io |

Loki 和 Tempo 用社区仓库，因为 Grafana 官方仓库里的开源版 chart 已经移交给 `grafana-community`。Kyverno 暂时停在 3.9.x：集群里还有旧的 `ClusterPolicy` 时，3.10（Kyverno v1.20）的 chart 会拒绝升级。要先等 Flux 应用 CEL 策略并清理掉旧策略（`kubectl get clusterpolicy` 为空），再单独升级 chart。

### 只保留配置、未部署的清单

这些文件没有被任何 Flux Kustomization 引用。手动使用前要先补上依赖：

| 目录 | 缺少的依赖 |
| --- | --- |
| `monitoring/external/elasticsearch`、`kibana` | ECK operator 已部署；Kibana 的 Ingress 需要 IngressClass `nginx-default` |
| `monitoring/external/filebeat`、`logstash` | Kafka（`kafka.logging.svc.cluster.local:9092`）和上面的 Elasticsearch |
| `monitoring/external/jaeger`、`skywalking`、`zookeeper` | 没有对应的 HelmRelease |
| `monitoring/helm-charts/grafana-datasources` | PostgreSQL 数据源的连接信息 |
| `base/external/gitlab` | IngressClass `nginx-default`；初始 root 密码是占位符，apply 前要替换 |
| `base/external/istio`、`argocd/argo-gateway.yaml`、`argocd/argo-vs.yaml` | 后两个文件依赖 Istio 的 CRD |
| `base/external/argocd/appset-demo.yaml` | dev / staging 目标集群是占位地址 |

## 部署

### 1. 前置条件

- 一个 Kubernetes 集群。Flux v2.10 支持 1.35.2、1.36.1、1.37.0 及以上的补丁版本。没有集群时用 `bootstrap/` 搭一个。
- 每个节点带 `component.cubefs.io/{master,metanode,datanode,objectnode,csi}=enabled` 标签，并有 `/data0` 目录。`bootstrap/` 会做好这两件事。
- 本地有 `kubectl`、`helm` 和 Python 3。

### 2. 安装 Flux

```sh
kubectl apply --server-side -f flux/install/flux-system.yaml
```

这份清单由官方 v2.10.2 的 `install.yaml` 裁剪而来，只保留三个 controller。它不受 Flux 自己管理，升级时要手工替换文件再执行一次。

### 3. 创建 Secret

```sh
kubectl create namespace flux-apps
kubectl -n flux-apps create secret generic grafana-secret --from-literal=password='<Grafana admin 密码>'
kubectl -n flux-apps create secret generic jenkins-secret --from-literal=password='<Jenkins admin 密码>'
```

启用 Harbor 时还需要 `harbor-secret`，包含 `harborAdminPassword` 和 `secretKey`（16 个字符）两个键。

### 4. 开始同步

fork 之后先把 [gitrepository.yaml](clusters/local/flux-system/gitrepository.yaml) 里的地址改成自己的仓库。

```sh
kubectl apply -k clusters/local/flux-system
```

### 5. 检查结果

```sh
python3 scripts/preflight.py
kubectl get kustomizations,helmreleases -A
```

`preflight.py` 只读，检查节点标签、StorageClass、Flux controller、Secret 和同步状态。

## 访问界面

集群里没有 Ingress controller，用 port-forward 访问：

| 界面 | 命令 |
| --- | --- |
| Grafana | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80` |
| Prometheus | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090` |
| Alertmanager | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093:9093` |
| Alloy | `kubectl -n monitoring port-forward svc/alloy 12345:12345` |
| Argo CD | `kubectl -n argocd port-forward svc/argocd-server 8443:443` |
| Jenkins | `kubectl -n jenkins port-forward svc/jenkins 8080:8080` |
| Policy Reporter | `kubectl -n policy-reporter port-forward svc/policy-reporter-ui 8081:8080` |
| Goldilocks | `kubectl -n goldilocks port-forward svc/goldilocks-dashboard 8082:80` |

## 日常操作

- **升级组件**：改 `helmrelease.yaml` 里的 `version`，提 PR，合并后 Flux 自动升级。
- **改配置**：改组件的 `values.yaml`。values ConfigMap 带 `reconcile.fluxcd.io/watch` 标签，变更会立即触发对应的 HelmRelease。
- **新增组件**：建目录，放 `helmrelease.yaml`、`kustomization.yaml`、`values.yaml`；加进 `clusters/local/base` 或 `clusters/local/monitoring`；新的 chart 仓库加到 `helmrepositories.yaml`；新命名空间加到 `base-ns`。
- **移除组件**：从 `kustomization.yaml` 删掉引用。Flux 开了 `prune`，会卸载对应的 release。
- **立即同步**：`kubectl -n flux-apps annotate gitrepository platform-tools reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite`

## Kyverno 策略

[policies/](base/external/kyverno/policies) 下的 9 个策略文件由 `kyverno-policies` 部署到集群，类型是 CEL 的 `ValidatingPolicy` 和 `MutatingPolicy`。校验类策略都是 `Audit` 模式，只报告、不拦截。结果在 Policy Reporter 里看。

[policy-tests/](base/external/kyverno/policy-tests) 下有 6 组 CLI 单测，CI 会跑。CI 里的 CLI 版本要和部署的 Kyverno 版本一致。

## CI

| 工作流 | 内容 |
| --- | --- |
| `validate-manifests.yml` | yamllint；kubeconform 校验普通清单；构建并校验每个 Flux Kustomization 路径 |
| `validate-charts.yml` | `helm lint` 本仓库的 chart；Kyverno 策略单测 |

## 已知限制

- **Harbor 未部署**：CSI 报告新的 CubeFS 卷已创建，但 CubeFS master 上看不到，数据库卷挂不上。解决后在 `clusters/local/base/kustomization.yaml` 取消注释。
- **Loki 只保留 31 天日志**，超过的由 compactor 删除。各组件的卷只有 1–2 GiB，只适合实验环境。
- **Jenkins agent 挂载了 `/var/run/docker.sock`**，而 `bootstrap/` 搭出的节点用 containerd，没有这个文件，依赖 docker 的流水线要改用其他构建方式。
- `base/external/cubefs/values.yaml` 里 objectnode 的认证信息是示例值，对外使用前要替换。
- `scripts/kubeadm-k8s.yaml` 是早期手工建集群的参考，`bootstrap/` 不使用它。
- 仓库里的 IP 和域名来自作者的环境，fork 后要替换。

## 目录结构

```
├── clusters/local/     # Flux 入口：GitRepository、HelmRepository、Kustomization
├── flux/install/       # Flux 安装清单
├── base/
│   ├── external/       # 每个组件一个目录：HelmRelease + values
│   └── helm-charts/    # 自研 chart：base-ns、capsule-tenants、cert-manager-certificates
├── monitoring/
│   ├── external/
│   └── helm-charts/    # 自研 chart：prometheus-rules、grafana-dashboards、grafana-datasources
├── bootstrap/          # 从裸虚拟机搭集群
└── scripts/            # preflight.py 等辅助脚本
```

## 参考

- [hangx969/learning-notes](https://github.com/hangx969/learning-notes)：部署笔记与踩坑记录
- [Flux 文档](https://fluxcd.io/flux/)

## License

[MIT](./LICENSE) © 2026 hangx969
