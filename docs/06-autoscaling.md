# 06. AI 지표 기반 오토스케일링

CPU가 아니라 **추론 서버의 대기열 길이**를 보고 파드 수를 자동으로 조절한다.

- 스크립트: [`scripts/08-install-autoscaling.sh`](../scripts/08-install-autoscaling.sh)
- 매니페스트: [`manifests/05-autoscaling/`](../manifests/05-autoscaling/), [`manifests/04-inference/01-vllm-sim.yaml`](../manifests/04-inference/01-vllm-sim.yaml) (수집 annotation)

## 왜 CPU 기준이 아닌가

쿠버네티스 기본 오토스케일러(HPA)는 CPU·메모리 사용률로 판단한다. 추론 서버는 GPU나 동시 처리 한도에 막혀 **CPU는 한가한데 요청이 줄줄이 밀려 있는** 상황이 흔하다. 그래서 `vllm:num_requests_waiting` 같은 AI 전용 지표로 판단해야 한다. KEDA는 Prometheus의 지표를 HPA가 쓸 수 있게 전달하는 역할을 한다.

## 구조

```
vllm-sim /metrics ──수집(15s)──▶ Prometheus ──조회(10s)──▶ KEDA ──external metric──▶ HPA ──▶ vllm-sim replicas
  (대기열 길이)                                                (keda-hpa-vllm-sim-scaler)       1 ~ 5
```

KEDA는 HPA를 대체하지 않는다. ScaledObject를 만들면 KEDA가 `keda-hpa-<이름>` HPA를 대신 만들고, external metrics API(`v1beta1.external.metrics.k8s.io`)로 값을 공급한다.

## 1. Prometheus (최소 구성)

4GB VM이라 kube-prometheus-stack 대신 `prometheus-community/prometheus` 차트를 서버만 올렸다.

| 설정 | 이유 |
|---|---|
| alertmanager · pushgateway · node-exporter · kube-state-metrics 끔 | 시뮬레이터 지표만 필요. RAM 절약 |
| `server.persistentVolume.enabled=false` | 이 클러스터엔 PVC를 자동으로 만들어주는 StorageClass가 없다 |
| `server.retention=1d` | 보관 기간이 길수록 메모리·디스크 사용 증가 |
| `server.global.scrape_interval=15s` | 기본 1분이면 오토스케일링 반응이 너무 느림 |
| `server.resources.limits.memory=512Mi` | VM 전체가 멈추는 것 방지 |
| `server.livenessProbeTimeout=30`, `FailureThreshold=6` | VM 멈춤 중 정상 Prometheus가 재시작당하는 것 방지 ([troubleshooting 10](troubleshooting.md#10-prometheus가-completed-exit-0으로-반복-재시작)) |

수집 대상 지정은 파드 annotation으로 한다. 차트 기본 규칙(`job="kubernetes-pods"`)이 이 annotation이 있는 파드를 찾는다.

```yaml
template:
  metadata:
    annotations:
      prometheus.io/scrape: "true"
      prometheus.io/port: "8000"
```

- 라벨은 리소스끼리 서로를 **고를 때**, annotation은 다른 프로그램에 **정보를 전달할 때** 쓴다.
- annotation 값은 문자열이어야 해서 따옴표로 감싼다.
- 느린 서버에는 붙이지 않았다. 오토스케일링 대상은 빠른 서버 Deployment다.

수집된 지표에는 파드 라벨이 그대로 따라온다 (`.`, `/`는 `_`로 변환).

```
vllm:num_requests_waiting{app="vllm-sim", inference_networking_k8s_io_engine_type="vllm",
  instance="10.244.0.77:8000", job="kubernetes-pods", model_name="Qwen/Qwen3-32B",
  namespace="ai", node="kube", pod="vllm-sim-55544d8484-h9d9q", ...}
```

### 브라우저로 보기

`kubectl port-forward`는 대상 컨테이너가 재시작되면 프로세스는 살아 있는데 연결만 끊긴 상태가 된다. SSH 터널의 목적지를 Service ClusterIP로 직접 지정해 중간 단계를 없앴다.

```powershell
# Windows
ssh -p 2222 -L 9090:<prometheus-server ClusterIP>:80 www@127.0.0.1
# 브라우저: http://localhost:9090
```

ClusterIP는 Service를 지우지 않는 한 바뀌지 않아서 Prometheus가 재시작돼도 터널을 계속 쓸 수 있다.

## 2. KEDA ScaledObject

```yaml
spec:
  scaleTargetRef:
    name: vllm-sim
  minReplicaCount: 1
  maxReplicaCount: 5
  pollingInterval: 10
  cooldownPeriod: 60
  advanced:
    horizontalPodAutoscalerConfig:
      behavior:
        scaleDown:
          stabilizationWindowSeconds: 60
  triggers:
    - type: prometheus
      metadata:
        serverAddress: http://prometheus-server.monitoring.svc.cluster.local:80
        query: sum(vllm:num_requests_waiting{app="vllm-sim"})
        threshold: "2"
```

| 항목 | 의미 |
|---|---|
| `query` | 빠른 서버들의 대기열 합계 |
| `threshold: "2"` | 파드 1대당 대기열 2개까지 허용. 필요 대수 = ⌈합계 ÷ 2⌉ |
| `minReplicaCount` / `maxReplicaCount` | 1 ~ 5대. 최대값은 지표 이상 시 폭주 방지 |
| `pollingInterval: 10` | KEDA가 Prometheus를 조회하는 간격 |
| `serverAddress` | `서비스.네임스페이스.svc.cluster.local` — 다른 네임스페이스의 Prometheus 접근 |
| `stabilizationWindowSeconds: 60` | 줄이기 전 지켜보는 시간. 기본 300초 |

### 줄이기 안정화 (stabilization window)

HPA는 늘릴 때는 즉시, 줄일 때는 **최근 window 동안의 추천값 중 최댓값**을 적용한다. 잠깐 한가해졌다고 줄였다가 다시 바빠지면 새 파드가 뜰 때까지 사용자가 기다려야 하기 때문이다.

이 VM에서는 기본 300초 동안 HPA가 3대를 유지하며 40분 넘게 줄이지 않았다 (`ScaleDownStabilized: recent recommendations were higher than current one`). 실습용으로 60초로 단축했다. 실제 추론 서버는 기동에 수 분이 걸리므로 운영에서는 오히려 더 길게 둔다.

## 결과

| 확인 | 결과 |
|---|---|
| 지표 수집 | Prometheus가 vllm-sim 3대의 대기열 지표 수집 |
| HPA 값 수신 | `TARGETS 0/2 (avg)` |
| 줄어듦 | 3대 → **1대** (부하 없음) |
| 늘어남 | 1대 → **3대** (요청 120개, 동시 12) |
| 다시 줄어듦 | 3대 → **1대** (부하 종료 후) |

부하 중 응답 시간:

```
요청 120개 | 평균 13.01s | 중간값 5.88s | 최대 85.84s | 3초 넘은 요청 89개
```

### 왜 5대가 아니라 3대였나

HPA는 계산 시점에 받은 값만으로 판단한다. 대기열 발생 → Prometheus 수집(≤15s) → KEDA 조회(≤10s) → HPA 계산(15s 주기)을 거치는 동안 대기열은 이미 줄어 있었고, 3대가 뜨자 처리량이 3배가 돼 더 늘릴 필요가 없어졌다. 필요한 만큼만 늘린 것이다.

### 늘어나는 동안의 지연

오토스케일링이 동작했는데도 초반 요청이 크게 밀렸다. 부하 시작 후 감지·파드 기동까지 1대가 혼자 버텨야 하기 때문이다. 시뮬레이터는 수 초 만에 뜨지만, 실제 추론 서버는 이미지가 수 GB(Ollama 5GB+)이고 모델을 메모리에 올려야 해서 수 분이 걸린다. 운영에서는:

- 최소 대수를 넉넉하게 유지 (0이나 1로 줄이지 않음)
- 줄이기를 천천히
- 이미지·모델을 노드에 미리 받아둠

## 이 환경의 한계

부하 테스트 중 VM이 멈추면서 Prometheus(4회), KEDA operator(3회), KEDA metrics apiserver(6회)가 재시작됐다. KEDA operator 로그에는 apiserver 응답 지연으로 인한 리더 선출 실패가 남았다.

```
Error retrieving lease lock ... 10.96.0.1:443 ... Client.Timeout exceeded while awaiting headers
```

그동안 HPA는 `TARGETS <unknown>`이 되고 파드 수를 바꾸지 않는다 (근거 없이 바꾸지 않는 안전한 동작). 5단계의 추론 게이트웨이·EPP·느린 서버를 0개로 줄여 부하를 덜어야 했다.
