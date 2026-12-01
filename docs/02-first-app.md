# 02. 첫 앱 배포 — Deployment · Service · 자가 치유

nginx로 쿠버네티스의 기본 동작 원리를 확인한다.

## 1. Deployment

```bash
kubectl apply -f manifests/01-nginx/deployment.yaml
kubectl get pods -o wide
```

- Deployment는 "이 앱을 N개 항상 유지하라"는 **선언**이다.
- 파드 IP가 `10.244.0.x`로 할당됨 → `kubeadm init`의 pod CIDR에서 Cilium이 IP를 나눠줬다는 증거.
- 처음엔 `ContainerCreating` — 이미지를 받는 중. 같은 노드에서 두 번째부터는 캐시를 쓴다.

파드 이름 규칙:

```
web-7887448d46-h67zv
│   │          └─ 파드마다 붙는 랜덤 문자
│   └─ ReplicaSet 해시 (Deployment 설정 버전)
└─ Deployment 이름
```

## 2. Service (NodePort)

```bash
kubectl apply -f manifests/01-nginx/service.yaml
kubectl get svc web
curl -s localhost:<NodePort> | grep title
```

- 파드는 다시 만들어질 때마다 **IP가 바뀐다.** Service는 그 앞에 변하지 않는 대표 주소를 둔다.
- NodePort는 노드의 30000~32767 포트 하나를 열어 외부에서 접근하게 한다.

## 3. 자가 치유

```bash
kubectl delete pod <파드 이름>
kubectl get pods -o wide
kubectl get endpointslices -l kubernetes.io/service-name=web
curl -s localhost:<NodePort> | grep title
```

| 관찰 | 의미 |
|---|---|
| 지운 파드 대신 새 이름·새 IP의 파드가 즉시 생성 | Deployment가 "2개 유지"라는 원하는 상태(desired state)를 계속 맞춘다 |
| EndpointSlice의 IP 목록이 새 파드 IP로 자동 변경 | Service가 실제로 요청을 보낼 대상 목록을 쿠버네티스가 관리한다 |
| 같은 NodePort로 계속 접속됨 | 클라이언트는 파드 교체를 알 필요가 없다 |

재부팅 직후 파드가 `Unknown`이었다가 Deployment가 새 파드로 교체한 것도 같은 원리.

## 정리

| 개념 | 한 줄 요약 |
|---|---|
| Deployment | 파드 개수를 원하는 상태로 계속 유지 |
| Service | 바뀌는 파드 IP 앞의 고정 주소 + 로드밸런싱 |
| EndpointSlice | Service 뒤의 실제 파드 IP 목록 (자동 갱신) |
| Label / Selector | 리소스끼리 서로를 찾는 방법 (`app=web`) |
