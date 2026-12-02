# 04. Gateway API로 추론 서버 라우팅

Cilium의 Gateway API 구현으로 Ollama 앞에 게이트웨이를 붙인다.

- 스크립트: [`scripts/05-enable-gateway.sh`](../scripts/05-enable-gateway.sh)
- 매니페스트: [`manifests/03-gateway/`](../manifests/03-gateway/)

## 구조

```
curl → VM:8080 (Gateway ai-gateway, Cilium Envoy)
         → HTTPRoute ollama-route: 경로가 /api로 시작?
             ├─ 예   → Service ollama:11434 → Ollama 파드
             └─ 아니오 → 404
```

## 개념

| 리소스 | 역할 | 관리 주체 (실무) |
|---|---|---|
| CRD | 쿠버네티스가 원래 모르는 리소스 종류(Gateway, HTTPRoute 등)를 정의 | 클러스터 관리자 |
| GatewayClass | 어떤 구현체가 게이트웨이를 처리할지 (`cilium`) | 클러스터 관리자 |
| Gateway | 클러스터의 정문. 받을 포트·프로토콜 정의 | 인프라 담당자 |
| HTTPRoute | 경로·헤더 조건으로 어느 Service에 보낼지 정의 | 각 앱 팀 |

예전 Ingress는 정문 설정과 라우팅 규칙이 한 리소스에 섞여 있었다. Gateway API는 이를 나눠서, 정문은 하나로 관리하고 각 팀은 자기 규칙만 붙이게 한다.

## 1. Cilium 설정

| 설정 | 이유 |
|---|---|
| Gateway API CRD v1.6.3 (standard) | Cilium 1.20 문서 기준 필수 CRD. **Cilium 설정 변경 전에** 설치 — operator가 시작 시 CRD가 없으면 Gateway 기능을 끈다 |
| `kubeProxyReplacement=true` | Gateway API의 전제 조건. Service 트래픽을 iptables 대신 eBPF로 처리 |
| `k8sServiceHost=10.0.2.15`, `k8sServicePort=6443` | Cilium이 kube-proxy를 거치지 않고 apiserver에 직접 접속할 주소 |
| `gatewayAPI.hostNetwork.enabled=true` | 기본 방식은 LoadBalancer Service를 만드는데, 이 VM에는 LoadBalancer가 없다. 대신 노드 포트에 리스너를 직접 연다 |
| `--version 1.20.3` 유지 | 설정만 바꾸고 이미지를 새로 받지 않기 위해 |

설정 변경 후 `cilium-operator`와 `cilium` DaemonSet을 `rollout restart` 해야 적용된다.

kube-proxy는 그대로 두었다. Cilium이 Service 트래픽을 먼저 처리하므로 공존해도 동작한다.

## 2. Gateway

```yaml
spec:
  gatewayClassName: cilium
  listeners:
    - name: http
      protocol: HTTP
      port: 8080
```

- 호스트 네트워크 모드라 VM의 8080 포트가 직접 열린다. 1023 이하 포트는 추가 권한이 필요해서 8080 사용.
- Ollama와 같은 `ai` 네임스페이스에 둔다. 다른 네임스페이스의 Service를 가리키려면 ReferenceGrant가 필요하다.

## 3. HTTPRoute

```yaml
spec:
  parentRefs:
    - name: ai-gateway
  rules:
    - matches:
        - path: { type: PathPrefix, value: /api }
      backendRefs:
        - name: ollama
          port: 11434
```

- `parentRefs`: 이 규칙을 붙일 Gateway
- `PathPrefix /api`: Ollama API(`/api/generate`, `/api/tags` 등)만 통과

## 동작 확인

```bash
kubectl get gatewayclass                 # cilium  ACCEPTED True
kubectl get gateway -n ai                # ADDRESS 10.0.2.15, PROGRAMMED True
kubectl get httproute ollama-route -n ai \
  -o jsonpath='{.status.parents[0].conditions[*].type}{"\n"}{.status.parents[0].conditions[*].status}{"\n"}'
# Accepted ResolvedRefs
# True True
```

| 조건 | 의미 |
|---|---|
| Accepted | Gateway가 이 HTTPRoute를 받아들임 |
| ResolvedRefs | `backendRefs`의 Service를 실제로 찾음 |

```bash
# /api → Ollama
curl -s localhost:8080/api/generate \
  -d '{"model":"qwen2.5:0.5b","prompt":"What is Kubernetes? Answer in one sentence.","stream":false}' \
  | python3 -c 'import sys, json; print(json.load(sys.stdin)["response"])'

# 규칙에 없는 경로 → 404
curl -s -o /dev/null -w "%{http_code}\n" localhost:8080/hello
```

## 한계

이 게이트웨이는 **경로만 보고** 요청을 보낸다. 뒤에 추론 서버가 여러 개 있어도 어느 서버가 바쁜지 모르고 순서대로 나눠줄 뿐이다. 추론 요청은 처리 시간이 요청마다 수십 배씩 차이 나기 때문에, 이 방식은 한 서버에 긴 요청이 몰려도 알 수 없다. 5단계에서 서버 상태를 보고 판단하는 Inference Extension과 비교한다.
