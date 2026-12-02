#!/bin/bash
# AI 지표 기반 오토스케일링 (Prometheus + KEDA)
# 실행: bash scripts/08-install-autoscaling.sh   (일반 사용자, kubectl·helm 필요)
#   사전 조건: 06-install-inference.sh 완료 (vllm-sim Deployment)
set -euo pipefail

# ---------- 0. RAM 확보: 오토스케일링 테스트에 필요 없는 것 끄기 ----------
#   테스트는 Cilium 게이트웨이(:8080)로 하므로 추론 게이트웨이·EPP·느린 서버는 잠시 0개
kubectl scale deployment -n ai inference-gateway sim-pool-epp vllm-sim-slow --replicas=0 || true

# ---------- 1. 시뮬레이터에 수집 annotation 반영 ----------
kubectl apply -f manifests/04-inference/01-vllm-sim.yaml

# ---------- 2. Prometheus (서버만) ----------
#   alertmanager·pushgateway·node-exporter·kube-state-metrics 끔 → RAM 절약
#   persistentVolume 끔 → 이 클러스터엔 동적 프로비저너(StorageClass)가 없음
#   liveness 완화 → VM이 수십 초 멈출 때 정상 Prometheus가 재시작당하는 것 방지
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm upgrade -i prometheus prometheus-community/prometheus \
  --namespace monitoring --create-namespace \
  --set alertmanager.enabled=false \
  --set prometheus-pushgateway.enabled=false \
  --set prometheus-node-exporter.enabled=false \
  --set kube-state-metrics.enabled=false \
  --set server.persistentVolume.enabled=false \
  --set server.retention=1d \
  --set server.global.scrape_interval=15s \
  --set server.resources.limits.memory=512Mi \
  --set server.livenessProbeTimeout=30 \
  --set server.livenessProbeFailureThreshold=6

# ---------- 3. KEDA ----------
helm repo add kedacore https://kedacore.github.io/charts
helm repo update
helm upgrade -i keda kedacore/keda --namespace keda --create-namespace

# ---------- 4. 오토스케일링 규칙 ----------
kubectl rollout status deployment/keda-operator -n keda --timeout=300s
kubectl apply -f manifests/05-autoscaling/01-scaledobject.yaml

# ---------- 확인 ----------
kubectl get scaledobject -n ai
kubectl get hpa -n ai
