# 05. Gateway API Inference Extension

추론 서버의 상태를 보고 요청을 나누는 **추론 게이트웨이**를 구성하고, 일반 게이트웨이와 성능을 비교한다.

- 스크립트: [`scripts/06-install-inference.sh`](../scripts/06-install-inference.sh), [`scripts/07-load-test.sh`](../scripts/07-load-test.sh)
- 매니페스트: [`manifests/04-inference/`](../manifests/04-inference/)

## 구성 버전

| 구성요소 | 버전 | 비고 |
|---|---|---|
| Gateway API Inference Extension CRD | v1.6.0 | InferencePool 등 |
| Agentgateway | v1.2.1 | 추론 게이트웨이 구현체 |
| llm-d router 차트 (`llm-d-router-gateway`) | v1.0.0 | InferencePool + EPP + HTTPRoute 생성 |
| vLLM 시뮬레이터 (`llm-d-inference-sim`) | v1.2.0 | GPU·모델 없이 vLLM API와 지표를 흉내 |
| Helm | v4.3.2 | `snap install helm --classic` |

> Inference Extension은 **알파** 프로젝트다. 버전을 모두 고정해서 설치했다.

## 왜 Cilium이 아니라 Agentgateway인가

Inference Extension 공식 가이드의 지원 구현체는 GKE, Istio, Agentgateway, NGINX Gateway Fabric이며 Cilium은 포함되지 않는다. 그래서 4단계의 Cilium 게이트웨이는 일반 트래픽용으로 두고, 추론 전용 게이트웨이를 하나 더 설치했다. 클러스터에는 GatewayClass가 두 개가 된다.

```
NAME           CONTROLLER                         ACCEPTED
agentgateway   agentgateway.dev/agentgateway      True
cilium         io.cilium/gateway-controller       True
```

## 개념

```
[일반 라우팅]
curl → Cilium Gateway(:8080) → Service → 서버들에 번갈아

[추론 라우팅]
curl → Agentgateway → EPP: "어디로 보낼까?"
                        ↓ 서버별 num_requests_waiting / running 확인
                     → 가장 한가한 서버
```

| 리소스 | 역할 |
|---|---|
| InferencePool | 추론 서버 묶음. Service의 AI 버전. `matchLabels`로 파드 선택 |
| EPP (Endpoint Picker) | 요청마다 보낼 서버를 고르는 컴포넌트. 서버의 Prometheus 지표를 계속 읽음 |
| vLLM 시뮬레이터 | OpenAI 호환 API(`/v1/completions`)와 vLLM 지표(`/metrics`)를 내보내는 가짜 서버 |

시뮬레이터 지표:

```
vllm:num_requests_running{model_name="Qwen/Qwen3-32B"} 0
vllm:num_requests_waiting{model_name="Qwen/Qwen3-32B"} 0
```

## 리소스 구성

| 파일 | 내용 |
|---|---|
| `01-vllm-sim.yaml` | 빠른 서버 3대: 첫 토큰 200ms, 토큰당 50ms, 동시 처리 2개 |
| `02-gateway.yaml` | `gatewayClassName: agentgateway`, :80 |
| `03-vllm-sim-slow.yaml` | 느린 서버 1대: 첫 토큰 2s, 토큰당 300ms, 동시 처리 2개 |
| `04-dumb-route.yaml` | 비교용 일반 Service + Cilium 게이트웨이의 `/v1` HTTPRoute |

포인트:
- 시뮬레이터에 `inference.networking.k8s.io/engine-type: vllm` 라벨 → EPP가 vLLM 형식으로 지표를 읽는다.
- 느린 서버도 `app: vllm-sim` 라벨을 가져서 **InferencePool과 일반 Service 양쪽에 똑같이 포함**된다. 두 길이 같은 서버 4대를 대상으로 한다.
- 느린 서버 Deployment의 selector에 `speed: slow`를 추가했다. selector가 `app: vllm-sim`만이면 빠른 서버 Deployment의 파드까지 자기 것으로 보고 두 Deployment가 충돌한다.
- `--max-num-seqs=2`로 동시 처리 한도를 낮춰 대기열이 쉽게 생기게 했다. 대기열이 있어야 EPP가 판단할 근거가 생긴다.

## 접근 방법

Agentgateway 프록시는 Service로 노출되는데 이 VM에는 LoadBalancer가 없다. `kubectl port-forward`로 접근했다. 8080은 Cilium 게이트웨이가 쓰고 있어서 8081 사용.

```bash
kubectl port-forward -n ai svc/inference-gateway 8081:80 > /dev/null 2>&1 &
curl -s localhost:8081/v1/completions -H 'Content-Type: application/json' \
  -d '{"model":"Qwen/Qwen3-32B","prompt":"hi","max_tokens":10}' | python3 -m json.tool
```

## 부하 테스트

같은 서버 4대(빠른 3 + 느린 1)에 두 길로 요청 24개를 동시 8개씩 보냈다.

```bash
bash scripts/07-load-test.sh localhost:8080    # 일반 라우팅
bash scripts/07-load-test.sh localhost:8081    # 추론 라우팅
```

### 결과

| 지표 | 일반 1회 | 추론 1회 | 일반 2회 | 추론 2회 |
|---|---|---|---|---|
| 평균 | 14.45s | **2.73s** | 5.86s | **4.78s** |
| 중간값 | **1.18s** | 3.15s | **1.15s** | 1.18s |
| 최대 | 93.84s | **6.05s** | 64.40s | **28.04s** |
| 3초 넘은 요청 | 6 | 12 | 4 | 8 |

### 분석

**1. 추론 라우팅은 꼬리 지연을 줄였다.**
두 회차 모두 최대값과 평균이 낮았다 (93.8s → 6.1s, 64.4s → 28.0s). 일반 라우팅은 느린 서버에 대기열이 쌓여도 계속 요청을 보내지만, EPP는 대기열이 쌓인 서버를 피한다.

**2. 일반 라우팅은 정확히 1/4을 느린 서버에 보냈다.**
1회차의 3초 넘은 요청이 24개 중 6개. Service는 서버 상태와 무관하게 균등 분배한다. 중간값(1.18s)은 빠른 서버의 예상 처리 시간(0.2 + 0.05 × 19 ≈ 1.2s)과 일치한다.

**3. 추론 라우팅 1회차의 중간값이 오히려 높았다.**
빠른 서버 3대의 동시 처리 한도 합은 6개인데 동시 요청은 8개다. 일반 라우팅은 넘치는 요청을 느린 서버로 보내 빠른 서버에 줄이 거의 없었고, 추론 라우팅은 느린 서버를 피하는 대신 빠른 서버 앞에 줄을 세웠다. "느린 서버에서 8초"보다 "빠른 서버 앞에서 2초 대기"를 택한 결과다. 같은 이유로 3초 기준선 근처에 요청이 몰려 "3초 넘은 요청" 수는 회차 간 비교 지표로 쓸 수 없게 됐다.

**4. 추론 라우팅도 느린 서버로 요청을 보냈다 (2회차 최대 28s).**
EPP는 서버의 **속도가 아니라 대기열 길이**를 본다. 빠른 서버들이 차서 줄이 생기면 대기열이 비어 있는 느린 서버가 "가장 한가한 서버"로 보인다. 서버 성능이 비슷한 일반적인 환경에서는 대기열 기준으로 충분하지만, 한 대만 6배 느린 극단적인 상황에서는 한계가 드러난다. 지연 시간 기반 라우팅이 이 상황을 위한 별도 기능이다.

### 측정의 한계

- 일반 라우팅은 VM 포트로 직접, 추론 라우팅은 `kubectl port-forward`(apiserver·kubelet 경유 터널)를 거친다. 추론 쪽에 추가 지연이 있다.
- VM이 간헐적으로 수십 초 멈추는 환경이라(soft lockup), 같은 조건에서도 일반 라우팅 평균이 14.45s → 5.86s로 흔들렸다. 절대값보다 경향을 봐야 한다.
- 회차당 요청 24개, 2회만 측정했다.

## 정리

| | 일반 라우팅 | 추론 라우팅 |
|---|---|---|
| 판단 기준 | 없음 (균등 분배) | 서버별 대기열 길이 |
| 운 좋은 요청 | 매우 빠름 | 조금 대기 |
| 운 나쁜 요청 | 1분 이상 대기 | 대폭 감소 |
| 한계 | 느린 서버를 알 수 없음 | 서버 속도 자체는 알 수 없음 |

추론 요청은 요청마다 처리 시간이 크게 다르고 서버의 대기열이 금방 쌓이기 때문에, 균등 분배는 일부 사용자에게 극단적인 대기를 만든다. Inference Extension은 서버 상태를 라우팅에 반영해서 이 꼬리 지연을 줄인다.
