#!/bin/bash
# Gateway API Inference Extension 구성 (Agentgateway + InferencePool/EPP)
# 실행: bash scripts/06-install-inference.sh   (일반 사용자, kubectl·helm 필요)
#   사전 조건: 05-enable-gateway.sh 완료 (Gateway API CRD), manifests/02-ollama 적용 (ai 네임스페이스)
set -euo pipefail

GIE_VERSION="v1.6.0"           # Gateway API Inference Extension (InferencePool CRD)
AGW_VERSION="v1.2.1"           # Agentgateway (Cilium은 Inference Extension 미지원이라 별도 게이트웨이 사용)
ROUTER_CHART_VERSION="v1.0.0"  # llm-d router 차트 (InferencePool + EPP + HTTPRoute 생성)

# ---------- 0. RAM 확보: Ollama 파드 0개로 (모델은 PV에 남음) ----------
kubectl scale deployment ollama -n ai --replicas=0 || true

# ---------- 1. 모델 서버: vLLM 시뮬레이터 (빠른 3대 + 느린 1대) ----------
kubectl apply -f manifests/04-inference/01-vllm-sim.yaml
kubectl apply -f manifests/04-inference/03-vllm-sim-slow.yaml

# ---------- 2. Inference Extension CRD ----------
kubectl apply -f "https://github.com/kubernetes-sigs/gateway-api-inference-extension/releases/download/${GIE_VERSION}/manifests.yaml"

# ---------- 3. Agentgateway (CRD 먼저, 컨트롤러 나중) ----------
helm upgrade -i agentgateway-crds oci://cr.agentgateway.dev/charts/agentgateway-crds \
  --create-namespace --namespace agentgateway-system \
  --version "$AGW_VERSION"
helm upgrade -i agentgateway oci://cr.agentgateway.dev/charts/agentgateway \
  --namespace agentgateway-system \
  --version "$AGW_VERSION" \
  --set inferenceExtension.enabled=true    # InferencePool을 backend로 쓸 수 있게

# ---------- 4. 추론 게이트웨이 ----------
kubectl apply -f manifests/04-inference/02-gateway.yaml

# ---------- 5. InferencePool + EPP + HTTPRoute ----------
#   matchLabels.app=vllm-sim : 이 라벨의 파드를 풀에 포함 (느린 서버도 같은 라벨)
#   provider.name=none       : GKE/Istio 전용 리소스를 만들지 않음
helm upgrade -i sim-pool oci://ghcr.io/llm-d/charts/llm-d-router-gateway \
  --namespace ai \
  --version "$ROUTER_CHART_VERSION" \
  --set router.modelServers.matchLabels.app=vllm-sim \
  --set router.epp.resources.requests.cpu=100m \
  --set router.epp.resources.requests.memory=128Mi \
  --set router.epp.resources.limits.memory=512Mi \
  --set provider.name=none \
  --set httpRoute.create=true \
  --set httpRoute.inferenceGatewayName=inference-gateway

# ---------- 6. 비교용 일반 라우팅 (Cilium 게이트웨이 /v1 → Service) ----------
kubectl apply -f manifests/04-inference/04-dumb-route.yaml

# ---------- 확인 ----------
kubectl get gatewayclass
kubectl get inferencepool,httproute -n ai
kubectl get pods -n ai
