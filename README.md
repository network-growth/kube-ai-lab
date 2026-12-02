# kube-ai-lab

VirtualBox VM 한 대에 **kubeadm으로 쿠버네티스 클러스터를 직접 구축**하고, 그 위에 **AI 추론 서비스(Ollama)**와 **AI 게이트웨이(Gateway API Inference Extension)**를 올려보는 프로젝트.

## 목표

- 관리형 쿠버네티스나 minikube 없이 클러스터를 직접 세우면서 각 구성요소의 역할을 이해한다.
- 2026년 쿠버네티스의 핵심 화두인 **AI 추론 워크로드**를 작은 규모로 직접 운영해본다.
- 일반 라우팅과 **모델·서버 상태를 보고 판단하는 라우팅**을 비교해서, Inference Extension이 왜 필요한지 체감한다.

## 환경

| 항목 | 값 |
|---|---|
| 하이퍼바이저 | VirtualBox (Windows 호스트) |
| VM | `kube` / Ubuntu Server 24.04 LTS / 2 vCPU / 4GB RAM / 50GB |
| 네트워크 | NAT + 포트포워딩 (호스트 2222 → 게스트 22) |
| 쿠버네티스 | v1.36.7 (kubeadm, 단일 노드) |
| 컨테이너 런타임 | containerd (SystemdCgroup = true) |
| CNI | Cilium 1.20.3 (`ipam.mode=kubernetes`, `kubeProxyReplacement=true`) |
| Gateway | Cilium Gateway API (CRD v1.6.3, hostNetwork 모드, :8080) |
| 추론 게이트웨이 | Agentgateway v1.2.1 + Inference Extension v1.6.0 (llm-d router 차트 v1.0.0) |
| 패키지 관리 | Helm v4.3.2 |
| 관측 · 오토스케일링 | Prometheus (서버만, `prometheus-community/prometheus`) + KEDA |
| Pod CIDR | `10.244.0.0/16` |

## 진행 단계

| 단계 | 내용 | 상태 | 문서 |
|---|---|---|---|
| 1 | VM 준비 · containerd · kubeadm 클러스터 · Cilium | ✅ | [01-cluster-setup](docs/01-cluster-setup.md) |
| 2 | 첫 앱 배포: Deployment · Service · 자가 치유 | ✅ | [02-first-app](docs/02-first-app.md) |
| 3 | Ollama 추론 서버 (PV/PVC, 리소스 제한, readinessProbe) | ✅ | [03-ollama](docs/03-ollama.md) |
| 4 | 일반 Gateway API로 추론 서버 라우팅 | ✅ | [04-gateway](docs/04-gateway.md) |
| 5 | Gateway API Inference Extension (vLLM 시뮬레이터) · 일반 라우팅과 성능 비교 | ✅ | [05-inference-extension](docs/05-inference-extension.md) |
| 6 | AI 지표(대기열) 기반 오토스케일링: Prometheus + KEDA | ✅ | [06-autoscaling](docs/06-autoscaling.md) |

## 구조

```
kube-ai-lab/
├── README.md
├── docs/                   # 단계별 정리 문서
│   ├── 01-cluster-setup.md
│   ├── 02-first-app.md
│   ├── 03-ollama.md
│   ├── 04-gateway.md
│   ├── 05-inference-extension.md
│   ├── 06-autoscaling.md
│   └── troubleshooting.md  # 겪은 장애와 해결
├── scripts/                # 클러스터 구축 스크립트
│   ├── 01-node-prep.sh
│   ├── 02-install-containerd.sh
│   ├── 03-install-kubeadm.sh
│   ├── 04-init-cluster.sh
│   ├── 05-enable-gateway.sh
│   ├── 06-install-inference.sh
│   ├── 07-load-test.sh
│   └── 08-install-autoscaling.sh
└── manifests/              # 쿠버네티스 YAML
    ├── 01-nginx/
    ├── 02-ollama/
    ├── 03-gateway/
    ├── 04-inference/
    └── 05-autoscaling/
```

## 빠른 재현

```bash
# VM 안에서 순서대로 실행
sudo bash scripts/01-node-prep.sh
sudo bash scripts/02-install-containerd.sh
sudo bash scripts/03-install-kubeadm.sh
bash scripts/04-init-cluster.sh        # 일반 사용자로 실행 (내부에서 sudo 사용)
bash scripts/05-enable-gateway.sh

kubectl apply -f manifests/02-ollama/
kubectl exec -n ai deploy/ollama -- ollama pull qwen2.5:0.5b
kubectl apply -f manifests/03-gateway/

sudo snap install helm --classic
bash scripts/06-install-inference.sh
bash scripts/08-install-autoscaling.sh
```

## 주요 결과

같은 추론 서버 4대(빠른 3 + 느린 1)에 요청 24개를 동시 8개씩 보낸 결과 ([상세](docs/05-inference-extension.md#부하-테스트)):

| | 일반 라우팅 (Cilium + Service) | 추론 라우팅 (Agentgateway + EPP) |
|---|---|---|
| 최대 응답 시간 | 93.84s / 64.40s | **6.05s / 28.04s** |
| 평균 응답 시간 | 14.45s / 5.86s | **2.73s / 4.78s** |

- 일반 라우팅은 느린 서버에도 균등하게(정확히 1/4) 요청을 보내 꼬리 지연이 커진다.
- EPP는 대기열이 쌓인 서버를 피해 꼬리 지연을 줄인다. 단, 판단 기준이 서버 속도가 아니라 **대기열 길이**라서 빠른 서버가 모두 바쁘면 느린 서버로도 보낸다.

대기열 길이로 파드 수를 조절한 결과 ([상세](docs/06-autoscaling.md#결과)):

| 상황 | 파드 수 |
|---|---|
| 부하 없음 | 3 → **1** |
| 요청 120개, 동시 12 | 1 → **3** |
| 부하 종료 | 3 → **1** |

- CPU가 아니라 `vllm:num_requests_waiting`으로 판단 (필요 대수 = ⌈대기열 합계 ÷ 2⌉).
- 감지·기동까지 걸리는 시간 동안 초반 요청이 밀린다. 실제 추론 서버는 기동에 수 분이 걸려 이 문제가 더 크다.

## 겪은 문제

자세한 내용은 [troubleshooting.md](docs/troubleshooting.md).

- fstab의 swap 줄이 **탭**으로 구분돼 있어 `sed '/ swap /'` 패턴이 매칭되지 않음 → 재부팅 후 swap 부활, kubelet 기동 실패
- VirtualBox가 Windows 메모리 무결성(Hyper-V) 위에서 느린 모드로 동작 → soft lockup, 리더 선출 실패로 컨트롤 플레인 재시작
- `ollama/ollama` 이미지가 압축 해제 후 5GB 이상 → `ContainerCreating` 25분
- `grep`으로 JSON 응답을 자르다가 답변 속 `\"`에서 잘림 → Python `json`으로 파싱
- KEDA 설정 필드명 오타로 apply 거부 → HPA 기본 안정화(5분) + VM 멈춤이 겹쳐 40분 넘게 축소 안 됨
- 부하 중 VM 멈춤 → Prometheus·KEDA 재시작, HPA `TARGETS <unknown>`
- `kubeadm init` 중복 실행, apt 저장소 `NO_PUBKEY`, SSH `REMOTE HOST IDENTIFICATION HAS CHANGED`
