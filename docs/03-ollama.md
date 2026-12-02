# 03. Ollama 추론 서버

쿠버네티스 위에 CPU로 동작하는 작은 LLM 추론 서버를 올린다.

- 모델: `qwen2.5:0.5b` (약 400MB) — 4GB RAM VM에서 돌릴 수 있는 크기
- 매니페스트: [`manifests/02-ollama/`](../manifests/02-ollama/)

## 리소스 구성

```
Namespace ai
 ├─ PVC ollama-pvc ──bound── PV ollama-pv (hostPath /data/ollama)
 ├─ Deployment ollama ── Pod (ollama/ollama, :11434, /root/.ollama ← PVC)
 └─ Service ollama (ClusterIP :11434)
```

| 파일 | 리소스 | 포인트 |
|---|---|---|
| `01-namespace.yaml` | Namespace `ai` | AI 관련 리소스를 별도 공간에 모음 |
| `02-storage.yaml` | PV + PVC | 파드가 재시작돼도 모델 파일 유지 |
| `03-deployment.yaml` | Deployment | 리소스 요청·제한, readinessProbe |
| `04-service.yaml` | Service (ClusterIP) | 나중에 게이트웨이가 앞에 붙을 내부 주소 |

## 핵심 개념

**PV / PVC**
- PV: 실제 저장 공간 (클러스터 전체 자원, 네임스페이스 없음)
- PVC: 저장 공간 요청서 (네임스페이스 소속). `storageClassName`이 같은 PV와 연결(Bound)된다.
- 저장소를 준비하는 쪽과 사용하는 쪽을 분리하기 위한 구조.

**requests / limits**
- `requests`: 최소 보장량. 스케줄러가 노드를 고를 때 사용.
- `limits.memory`: 초과하면 컨테이너가 강제 종료(OOMKilled). 모델이 메모리를 다 먹어 VM 전체가 멈추는 것을 방지.

**readinessProbe**
- 주기적으로 `/`에 요청해 응답이 오면 Ready로 판단. 준비 전에는 Service가 트래픽을 보내지 않는다.

## 배포와 테스트

```bash
kubectl apply -f manifests/02-ollama/
kubectl get pv,pvc -n ai
kubectl get pods -n ai -w

kubectl exec -n ai deploy/ollama -- ollama pull qwen2.5:0.5b

OLLAMA_IP=$(kubectl get svc ollama -n ai -o jsonpath='{.spec.clusterIP}')
curl -s http://$OLLAMA_IP:11434/api/generate \
  -d '{"model":"qwen2.5:0.5b","prompt":"쿠버네티스를 한 문장으로 설명해줘","stream":false}' \
  | python3 -c 'import sys, json; print(json.load(sys.stdin)["response"])'
```

- 응답은 JSON이다. 답변 안에 따옴표가 있으면 `\"`로 이스케이프되므로 `grep`으로 자르면 중간에서 끊긴다. JSON 파서로 꺼낸다.
- 첫 요청은 모델을 메모리에 올리는 시간까지 포함돼 1분 이상 걸릴 수 있다.

## 동작 확인

| 확인 | 결과 |
|---|---|
| `kubectl get pv,pvc -n ai` | 둘 다 `Bound`, RECLAIM POLICY `Retain` (PVC를 지워도 모델 파일 유지) |
| `kubectl get pods -n ai` | `1/1 Running` — readinessProbe 통과 |
| `ollama list` (컨테이너 안) | `qwen2.5:0.5b  397 MB` |
| `du -sh /data/ollama` (VM) | `380M` — 컨테이너의 `/root/.ollama`가 VM 디스크에 저장됨 (MB=10⁶, du의 M=2²⁰ 차이) |

첫 배포 시 `ollama/ollama` 이미지가 압축 해제 후 **5GB 이상**이라 `ContainerCreating`이 약 25분 걸렸다 (GPU 라이브러리 포함). 진행 여부는 아래로 확인했다.

```bash
sudo du -sh /var/lib/containerd/io.containerd.content.v1.content/ingest/       # 다운로드 중이면 증가
sudo du -sh /var/lib/containerd/io.containerd.snapshotter.v1.overlayfs/       # 압축 해제 중이면 증가
```

## 모델 크기의 한계

0.5B 모델은 한국어 질문에 사실과 다른 답(환각)을 자주 낸다. 영어로 질문하면 정확도가 확연히 나아진다 (학습 데이터 비중 차이). 이 프로젝트의 목적은 답변 품질이 아니라 **추론 서비스를 쿠버네티스로 운영하는 구조**이므로 모델은 그대로 둔다. 더 큰 모델은 4GB RAM VM에서 메모리 제한(2Gi)에 걸린다.

## AI 추론 지표

Ollama 응답에는 추론 성능 지표가 포함된다.

```bash
curl -s http://$OLLAMA_IP:11434/api/generate -d '{"model":"qwen2.5:0.5b","prompt":"안녕","stream":false}' \
  | python3 -c 'import sys, json; r = json.load(sys.stdin); print("생성 토큰 수:", r["eval_count"]); print("초당 토큰:", round(r["eval_count"] / r["eval_duration"] * 1e9, 1)); print("전체 시간(초):", round(r["total_duration"] / 1e9, 1))'
```

| 필드 | 의미 |
|---|---|
| `eval_count` | 생성한 토큰 수 |
| `eval_duration` | 토큰 생성 시간 (나노초) |
| `total_duration` | 요청 전체 시간 (나노초) |

**초당 토큰 수**는 웹 서버의 응답 시간에 해당하는 추론 서비스의 핵심 지표다.
