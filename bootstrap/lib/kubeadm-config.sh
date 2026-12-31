#!/usr/bin/env bash
# Renders the kubeadm configuration. Sourced by master/50-init.sh.

# render_kubeadm_config prints the kubeadm v1beta4 configuration to stdout.
# Required: MASTER_IP, MASTER_NAME, K8S_VERSION, IMAGE_REPO, POD_SUBNET, SERVICE_SUBNET.
render_kubeadm_config() {
  local version="$K8S_VERSION"
  [[ "$version" == v* ]] || version="v$version"

  local taints="taints: null"
  if [[ "${MASTER_SCHEDULABLE:-true}" != "true" ]]; then
    taints="taints:
  - effect: NoSchedule
    key: node-role.kubernetes.io/control-plane"
  fi

  local cert_sans=""
  if [[ -n "${APISERVER_CERT_SANS:-}" ]]; then
    cert_sans="apiServer:
  certSANs:"
    local san
    for san in $APISERVER_CERT_SANS; do
      cert_sans="$cert_sans
  - $san"
    done
  fi

  cat <<EOF
apiVersion: kubeadm.k8s.io/v1beta4
kind: InitConfiguration
localAPIEndpoint:
  advertiseAddress: ${MASTER_IP}
  bindPort: 6443
nodeRegistration:
  criSocket: unix:///run/containerd/containerd.sock
  imagePullPolicy: IfNotPresent
  imagePullSerial: false
  name: ${MASTER_NAME}
  ${taints}
---
apiVersion: kubeadm.k8s.io/v1beta4
kind: ClusterConfiguration
EOF

  if [[ -n "$cert_sans" ]]; then
    printf '%s\n' "$cert_sans"
  fi

  # The control plane components serve their metrics on 127.0.0.1 by default,
  # where the kube-prometheus-stack ServiceMonitors cannot reach them.
  cat <<EOF
certificatesDir: /etc/kubernetes/pki
clusterName: kubernetes
controllerManager:
  extraArgs:
  - name: bind-address
    value: 0.0.0.0
scheduler:
  extraArgs:
  - name: bind-address
    value: 0.0.0.0
etcd:
  local:
    dataDir: /var/lib/etcd
    extraArgs:
    - name: listen-metrics-urls
      value: http://0.0.0.0:2381
imageRepository: ${IMAGE_REPO}
kubernetesVersion: ${version}
networking:
  dnsDomain: cluster.local
  podSubnet: ${POD_SUBNET}
  serviceSubnet: ${SERVICE_SUBNET}
certificateValidityPeriod: ${CERT_VALIDITY:-87600h}
caCertificateValidityPeriod: ${CA_CERT_VALIDITY:-175200h}
---
apiVersion: kubeproxy.config.k8s.io/v1alpha1
kind: KubeProxyConfiguration
mode: nftables
metricsBindAddress: 0.0.0.0:10249
---
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
cgroupDriver: systemd
EOF
}
