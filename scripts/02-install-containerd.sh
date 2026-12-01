#!/bin/bash
# containerd 설치 및 systemd cgroup 드라이버 설정
# 실행: sudo bash scripts/02-install-containerd.sh
set -euo pipefail

apt-get update
apt-get install -y containerd

# 기본 설정 파일 생성 후 필요한 부분만 수정하는 방식
mkdir -p /etc/containerd
containerd config default > /etc/containerd/config.toml

# Ubuntu는 cgroup을 systemd가 관리하므로 containerd도 systemd 방식으로 통일
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml

# 설정은 시작할 때만 읽으므로 재시작, 부팅 시 자동 실행 등록
systemctl restart containerd
systemctl enable containerd

# ---------- 확인 ----------
systemctl is-active containerd
grep SystemdCgroup /etc/containerd/config.toml
