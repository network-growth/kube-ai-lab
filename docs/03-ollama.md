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
  | grep -o '"response":"[^"]*"'
```

CPU 추론이라 응답에 수십 초가 걸릴 수 있다.
