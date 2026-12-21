# bootstrap：在三台虚拟机上搭出集群

这套脚本把三台已经装好系统的虚拟机变成一个可用的 Kubernetes 集群，并完成本仓库流水线需要的前置配置：节点标签、`/data0` 数据目录、NFS export、metrics-server 和 helm。

虚拟机本身要手动创建（VMware 里装 Rocky Linux 9 或 10、配好固定 IP 和 ssh 免密），脚本只负责虚拟机里面的配置。

当前版本的范围：

- Rocky Linux 9 / 10，Kubernetes 1.35，单 master + 任意数量 worker。
- 镜像和软件源默认走阿里云与 daocloud 镜像，改 `cluster.env` 就能换成官方源。
- 不做的事：创建虚拟机、改节点网络配置、装 Harbor、装 nfs-subdir provisioner、注册 runner、多 master 高可用。

## 前置条件

| 项 | 要求 |
| --- | --- |
| 虚拟机 | 三台（1 master + 2 worker），Rocky Linux 9 或 10，固定 IP，互相能通 |
| ssh | 从执行脚本的机器能免密登录三台；`root` 直接登录，或普通用户 + 免密 sudo（`REMOTE_SUDO="sudo -n"`） |
| 执行机 | 有 `ssh` 和 `tar`（Git Bash、Linux、macOS 都可以） |
| DNS | 节点能解析镜像仓库域名；`/etc/resolv.conf` 的第一个 nameserver 最好是公网 DNS |

最后一条容易踩坑：containerd 用 Go 的 resolver，只读第一个 nameserver。VMware NAT 环境下第一个往往是 `192.168.x.1`，它不转发外部域名，镜像拉取会失败。`check` 和 `os` 阶段都会检查并给出警告，把 `114.114.114.114` 之类的公网 DNS 放在前面即可。

## 快速开始

```sh
cd bootstrap
cp cluster.env.example cluster.env
# 改 cluster.env 里的节点名、IP、网卡名
bash bootstrap.sh check --config cluster.env     # 只读检查，不改任何东西
bash bootstrap.sh all --config cluster.env       # 依次跑完所有阶段
bash bootstrap.sh kubeconfig --config cluster.env  # 导出 kubeconfig 到 bootstrap/out/
```

`--dry-run` 只打印将要执行的 ssh 命令，不动节点，建议先跑一遍确认节点和路径都对：

```sh
bash bootstrap.sh all --config cluster.env --dry-run
```

`all` 包含下面所有阶段，按顺序执行。任何阶段失败都会停下，修好后可以单独重跑该阶段。

## 阶段

| 阶段 | 做什么 | 节点 |
| --- | --- | --- |
| `check` | 报告系统信息、swap、chrony、DNS、已安装组件版本；不支持的系统或解析不了镜像仓库会直接失败 | 全部 |
| `os` | 换阿里云源、装基础包、改主机名和 `/etc/hosts`、关 swap、设 SELinux、关 firewalld、配 chrony、加载 ipvs 与 br_netfilter、写 sysctl 和 limits、建 `/data0` | 全部 |
| `runtime` | 装 containerd，`SystemdCgroup=true`，配 `/etc/containerd/certs.d/*/hosts.toml` 镜像加速 | 全部 |
| `k8s` | 写 `kubernetes.repo`，装 kubelet / kubeadm / kubectl / cri-tools，写 `/etc/crictl.yaml` | 全部 |
| `nfs` | 装 nfs-utils 与 rpcbind；master 上起 nfs-server 并 export `/data/nfs_pro` | 全部 |
| `init` | 渲染 kubeadm 配置、拉控制面镜像、`kubeadm init` | master |
| `cni` | 下载 Calico，改 IP pool 为 `POD_SUBNET`，加 `IP_AUTODETECTION_METHOD=interface=<NODE_IFACE>`，等节点 Ready | master |
| `join` | 用 master 生成的 join 命令把 worker 加进集群 | worker |
| `addons` | worker 角色标签、五个 `component.cubefs.io/*` 标签、metrics-server、helm | master |
| `verify` | 验收：节点 Ready、kube-system pod、集群内 DNS、`kubectl top`、CubeFS 标签、NFS export | master |
| `kubeconfig` | 把 master 的 `admin.conf` 拉到 `bootstrap/out/kubeconfig`（0600） | master |
| `destroy` | `kubeadm reset`，清掉 `/etc/kubernetes`、`/var/lib/etcd`、`/var/lib/kubelet`、CNI 目录 | 全部 |

脚本会先把 `bootstrap/` 整个目录打包传到各节点的 `/tmp/lkpt-bootstrap`，再在节点上执行对应脚本。`--config` 指定的配置文件一定会以 `cluster.env` 的名字落到节点上，所以配置文件放在仓库外也没问题；`out/` 目录不会传过去。

## 配置

全部配置项都在 `bootstrap/cluster.env.example` 里，逐项有注释。必须改的通常只有这几项：

| 变量 | 说明 |
| --- | --- |
| `MASTER_NAME` / `MASTER_IP` | master 的主机名和固定 IP |
| `WORKERS` | worker 列表，`"名字:IP 名字:IP"` |
| `NODE_IFACE` | 承载节点 IP 的网卡名，Calico 靠它做 BGP 邻居发现 |
| `SSH_USER` / `SSH_KEY` / `REMOTE_SUDO` | 登录方式 |

几个影响行为的默认值：

- `MASTER_SCHEDULABLE=true`：master 不加控制面污点。CubeFS 的组件要能调度到 master，否则三节点集群放不下。
- `POD_SUBNET=172.16.0.0/16`、`SERVICE_SUBNET=10.96.0.0/16`：与仓库里 `scripts/kubeadm-k8s.yaml` 一致，Calico 的 IP pool 会被同步改成 `POD_SUBNET`。
- `CERT_VALIDITY=87600h`、`CA_CERT_VALIDITY=175200h`：证书 10 年 / CA 20 年，实验集群不用每年续期。
- `DISABLE_FIREWALL=true`、`SELINUX_MODE=disabled`：省掉端口放行和 SELinux 排错。
- `INSTALL_METRICS_SERVER` / `INSTALL_HELM`：下载失败只告警，不会让整个阶段失败。

`APISERVER_CERT_SANS`、`FORCE_INIT`、`FORCE_JOIN`、`PURGE_CONTAINERD`、`ALLOW_OTHER_OS` 这些不常用的开关也在示例文件末尾。

## 单独执行某一步

阶段可以单独跑，例如只重装 CNI：

```sh
bash bootstrap.sh cni --config cluster.env
```

节点已经同步过脚本时，也可以直接登录节点手动执行，便于排错：

```sh
ssh root@192.168.164.100
cd /tmp/lkpt-bootstrap
NODE_NAME=rm1 NODE_IP=192.168.164.100 NODE_ROLE=master bash master/60-cni.sh
```

`init` 和 `join` 发现节点已在集群里会直接跳过，要重做就设 `FORCE_INIT=true` / `FORCE_JOIN=true`。其他阶段都是幂等的，重复执行不会破坏已有状态；改过的配置文件会被覆盖，旧的留一份 `.bak`。

## 集群建好之后

`bootstrap/out/kubeconfig` 是集群管理员凭据，不要提交（已在 `.gitignore` 里）。接着做仓库 README 里的事，其中两处要按新集群调整：

- `base/external/nfs-subdir-external-provisioner/values.yaml` 里的 `server` 改成 master 的 IP，因为 export 是 bootstrap 建在 master 上的。
- `HP_LOCAL_KUBECONFIG` 用导出的 kubeconfig 重新生成一次。

## 排错

| 现象 | 原因与处理 |
| --- | --- |
| 拉镜像超时或解析失败 | 第一个 nameserver 是内网地址，或镜像源不可达；改 `/etc/resolv.conf` 或换 `IMAGE_REPO` / `DOCKER_REPO_BASE` |
| Calico 起不来、跨节点不通 | `NODE_IFACE` 不是承载节点 IP 的网卡；`ip addr` 确认后重跑 `cni` |
| `kubectl top` 报证书错误 | metrics-server 已自动加 `--kubelet-insecure-tls`；若手动装了别的版本，检查参数 |
| `kubeadm init` 卡在 swap | 脚本只关 swap 并注释 fstab，没有删 swap 逻辑卷；全新虚拟机建议装机时不建 swap |
| join 报 token 过期 | 重跑 `bash bootstrap.sh join`，它会重新生成 token |
| 脚本报 `\r` 或 `invalid option` | 换行被改成了 CRLF；`.gitattributes` 已把 `bootstrap/` 固定为 LF，用编辑器改 `cluster.env` 时也保持 LF |
| 想推倒重来 | `bash bootstrap.sh destroy --config cluster.env`，再跑 `all` |

## 目录

```
bootstrap/
├── bootstrap.sh          # 驱动：通过 ssh 调度各阶段
├── cluster.env.example   # 配置模板，复制成 cluster.env 再改
├── verify.sh             # 验收检查，在 master 上跑
├── lib/
│   ├── common.sh         # 日志、配置加载、系统识别等公共函数
│   └── kubeadm-config.sh # 渲染 kubeadm v1beta4 配置
├── node/                 # 所有节点都要跑的阶段
│   ├── 00-check.sh
│   ├── 10-os.sh
│   ├── 20-containerd.sh
│   ├── 30-kubeadm.sh
│   ├── 40-nfs.sh
│   └── 99-destroy.sh
├── master/               # 只在 master 上跑
│   ├── 50-init.sh
│   ├── 60-cni.sh
│   └── 70-addons.sh
└── worker/
    └── 90-join.sh
```
