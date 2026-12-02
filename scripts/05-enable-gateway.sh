#!/bin/bash
# Cilium Gateway API 활성화 (CRD 설치 → Cilium 설정 변경 → 재시작)
# 실행: bash scripts/05-enable-gateway.sh   (일반 사용자, kubectl 설정 필요)
set -euo pipefail

GATEWAY_API_VERSION="v1.6.3"
CILIUM_VERSION="1.20.3"        # 설치된 버전 유지 (설정만 변경)
API_SERVER_IP="10.0.2.15"      # VM IP. kube-proxy 없이 Cilium이 apiserver에 직접 접속할 주소

# ---------- 1. Gateway API CRD ----------
# Cilium operator는 시작 시 CRD가 없으면 Gateway 기능을 끄므로 Cilium 설정보다 먼저 설치
for r in gatewayclasses gateways httproutes grpcroutes referencegrants backendtlspolicies tlsroutes; do
  kubectl apply --server-side -f \
    "https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/${GATEWAY_API_VERSION}/config/crd/standard/gateway.networking.k8s.io_${r}.yaml"
done

# ---------- 2. Cilium 설정 변경 ----------
#   kubeProxyReplacement       : Service 처리를 eBPF로 (Gateway API 전제 조건)
#   k8sServiceHost/Port        : kube-proxy를 거치지 않고 apiserver에 직접 접속
#   gatewayAPI.hostNetwork     : LoadBalancer가 없는 환경이라 노드 포트에 직접 리스너를 염
#   ipam.mode, operator.replicas : 기존 설정 유지 (기본값으로 덮어써지지 않게)
cilium upgrade --version "$CILIUM_VERSION" \
  --set kubeProxyReplacement=true \
  --set k8sServiceHost="$API_SERVER_IP" \
  --set k8sServicePort=6443 \
  --set gatewayAPI.enabled=true \
  --set gatewayAPI.hostNetwork.enabled=true \
  --set ipam.mode=kubernetes \
  --set operator.replicas=1

# ---------- 3. 재시작 (설정은 시작할 때만 읽음) ----------
kubectl -n kube-system rollout restart deployment/cilium-operator
kubectl -n kube-system rollout restart ds/cilium
cilium status --wait

# ---------- 확인 ----------
kubectl get gatewayclass
