#!/bin/bash
# 노드 사전 준비: swap 끄기, 커널 모듈, 네트워크 커널 파라미터
# 실행: sudo bash scripts/01-node-prep.sh
set -euo pipefail

# ---------- 1. swap 끄기 ----------
# 지금 바로 끄기
swapoff -a
# 재부팅 후에도 꺼지도록 fstab의 swap 줄을 주석 처리
#   ^[^#]   : 아직 주석이 아닌 줄만
#   \sswap\s : 앞뒤가 공백 또는 탭인 'swap' (fstab은 탭 구분이라 \s 사용)
sed -i -E '/^[^#].*\sswap\s/ s/^/#/' /etc/fstab
echo "[fstab swap 줄]"
grep swap /etc/fstab || true   # 결과 눈으로 확인. swap 줄이 없어도 스크립트가 멈추지 않게 || true

# ---------- 2. 커널 모듈 ----------
# 부팅할 때마다 자동 로드
cat <<'EOF' > /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF
# 지금 바로 로드
modprobe overlay
modprobe br_netfilter

# ---------- 3. 네트워크 커널 파라미터 ----------
# br_netfilter가 로드된 뒤여야 bridge-nf-call-* 설정이 존재하므로 2번 다음에 위치
cat <<'EOF' > /etc/sysctl.d/k8s.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
sysctl --system > /dev/null

# ---------- 확인 ----------
echo "[swap]";    free -h | grep Swap
echo "[modules]"; lsmod | grep -E "overlay|br_netfilter"
echo "[sysctl]";  sysctl net.ipv4.ip_forward
