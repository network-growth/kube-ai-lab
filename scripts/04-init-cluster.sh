#!/bin/bash
# 클러스터 생성 + kubectl 설정 + Cilium 설치
# 실행: bash scripts/04-init-cluster.sh   (일반 사용자로 실행. 필요한 곳만 sudo)
#   kubectl 설정 파일을 실행한 사용자의 홈에 만들어야 해서 스크립트 전체를 sudo로 돌리지 않음
set -euo pipefail

POD_CIDR="10.244.0.0/16"   # VirtualBox NAT(10.0.2.0/24)와 겹치지 않는 대역

# ---------- 1. 클러스터 생성 (이미 있으면 건너뜀) ----------
if [ -f /etc/kubernetes/admin.conf ]; then
  echo "클러스터가 이미 있음 → kubeadm init 건너뜀"
else
  sudo kubeadm config images pull
  sudo kubeadm init --pod-network-cidr="$POD_CIDR"
fi

# ---------- 2. kubectl 설정 ----------
mkdir -p "$HOME/.kube"
sudo cp /etc/kubernetes/admin.conf "$HOME/.kube/config"
sudo chown "$(id -u):$(id -g)" "$HOME/.kube/config"

# ---------- 3. 단일 노드: 컨트롤 플레인에도 파드 배치 허용 ----------
kubectl taint nodes --all node-role.kubernetes.io/control-plane- || true   # 이미 제거됐으면 에러 → 무시

# ---------- 4. Cilium CLI 설치 ----------
if ! command -v cilium > /dev/null; then
  CILIUM_CLI_VERSION=$(curl -s https://raw.githubusercontent.com/cilium/cilium-cli/main/stable.txt)
  CLI_ARCH=amd64
  curl -L --fail --remote-name-all \
    "https://github.com/cilium/cilium-cli/releases/download/${CILIUM_CLI_VERSION}/cilium-linux-${CLI_ARCH}.tar.gz"{,.sha256sum}
  sha256sum --check "cilium-linux-${CLI_ARCH}.tar.gz.sha256sum"
  sudo tar xzvfC "cilium-linux-${CLI_ARCH}.tar.gz" /usr/local/bin
  rm "cilium-linux-${CLI_ARCH}.tar.gz"{,.sha256sum}
fi

# ---------- 5. Cilium 설치 ----------
#   ipam.mode=kubernetes : 파드 IP를 kubeadm이 노드에 정해준 POD_CIDR에서 할당
#   operator.replicas=1  : 노드가 하나라 operator 2개 중 하나가 Pending으로 남는 것 방지
cilium install --set ipam.mode=kubernetes --set operator.replicas=1
cilium status --wait

# ---------- 확인 ----------
kubectl get nodes
kubectl get pods -n kube-system
