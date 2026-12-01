#!/bin/bash
# kubeadm, kubelet, kubectl 설치 (pkgs.k8s.io 공식 저장소)
# 실행: sudo bash scripts/03-install-kubeadm.sh
set -euo pipefail

K8S_MINOR="v1.36"   # 마이너 버전마다 저장소가 따로 있어서 변수로 분리
KEYRING=/etc/apt/keyrings/kubernetes-apt-keyring.gpg

apt-get update
apt-get install -y apt-transport-https ca-certificates curl gpg

# 저장소 서명 키 등록
mkdir -p -m 755 /etc/apt/keyrings
curl -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/Release.key" \
  | gpg --batch --yes --dearmor -o "$KEYRING"   # --batch --yes: 키 파일이 있어도 묻지 않고 덮어씀
chmod 644 "$KEYRING"                            # apt의 _apt 사용자도 읽을 수 있게

# 저장소 등록 (이 저장소는 위 키로만 검증)
echo "deb [signed-by=${KEYRING}] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/ /" \
  > /etc/apt/sources.list.d/kubernetes.list

# 설치 후 버전 고정 (셋의 버전이 어긋나지 않도록 apt upgrade에서 제외)
apt-get update
apt-get install -y kubelet kubeadm kubectl
apt-mark hold kubelet kubeadm kubectl

systemctl enable --now kubelet

# ---------- 확인 ----------
kubeadm version -o short
kubectl version --client
kubelet --version
