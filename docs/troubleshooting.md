# Troubleshooting

실습 중 실제로 겪은 문제와 해결 과정.

---

## 1. 재부팅 후 swap이 다시 켜져 kubelet 기동 실패

**증상**

```
The connection to the server 10.0.2.15:6443 was refused
```

```
$ free -h | grep Swap
Swap:   3.8Gi   0B   3.8Gi
$ systemctl is-active kubelet
activating
```

**원인**

`/etc/fstab`의 swap 줄은 칸 사이가 **탭**이다.

```
/swap.img	none	swap	sw	0	0
```

처음 사용한 `sed -i '/ swap / s/^/#/'`은 **공백**으로 둘러싸인 `swap`만 찾기 때문에 매칭되지 않았다. `swapoff -a`로 당장은 꺼졌기 때문에 문제를 바로 알아채지 못했다.

**해결**

```bash
sudo swapoff -a
sudo sed -i 's|^/swap.img|#/swap.img|' /etc/fstab
grep swap /etc/fstab        # '#/swap.img'로 시작하는지 반드시 확인
sudo systemctl restart kubelet
```

- 탭·공백에 의존하지 않고 줄의 시작(`^`)으로 매칭
- 찾을 문자열에 `/`가 있어서 sed 구분자를 `|`로 변경

**교훈:** 파일을 수정하는 명령 뒤에는 반드시 결과를 눈으로 확인한다.

---

## 2. VM 멈춤 (soft lockup) → 컨트롤 플레인 재시작

**증상**

```
watchdog: BUG: soft lockup - CPU#0 stuck for 23s! [swapper/0:0]
```

```
cilium-operator-...         1/1   Running   1 (14s ago)
kube-controller-manager-... 0/1   Running   1 (14s ago)
```

**원인**

- Windows의 메모리 무결성(코어 격리)이 Hyper-V를 사용 → VirtualBox가 그 위에서 느린 모드로 동작 (상태 표시줄 거북이 아이콘)
- VM이 수십 초 멈추는 동안 controller-manager·cilium-operator가 리더 선출 lease를 갱신하지 못해 스스로 재시작

**결정**

보안(메모리 무결성)을 유지하고 느린 환경을 감수하기로 함.

**완화**

- 콘솔 경고 숨기기: `sudo dmesg -n 1`, 영구 적용은 `kernel.printk = 3 4 1 3`
- VM 반가상화 인터페이스 `KVM`, vCPU 2개, 다른 VM 종료
- 부팅 직후 3~5분 대기 후 작업, 무거운 작업은 하나씩
- (선택) controller-manager·scheduler의 리더 선출 시간 연장
  ```yaml
  - --leader-elect-lease-duration=60s
  - --leader-elect-renew-deadline=40s
  - --leader-elect-retry-period=5s
  ```

---

## 3. `kubeadm init` 중복 실행

**증상**

```
[ERROR Port-6443]: Port 6443 is in use
[ERROR FileAvailable--etc-kubernetes-manifests-kube-apiserver.yaml]: ... already exists
[ERROR DirAvailable--var-lib-etcd]: /var/lib/etcd is not empty
```

**원인:** 첫 번째 init이 이미 성공해 있었다.

**확인**

```bash
sudo kubectl --kubeconfig /etc/kubernetes/admin.conf get nodes
```

노드가 보이면 다시 init할 필요 없음. 실패한 상태라면 `sudo kubeadm reset -f` 후 `/etc/cni/net.d`, `~/.kube` 삭제하고 재실행.

---

## 4. apt 저장소 `NO_PUBKEY`

**증상**

```
NO_PUBKEY 234654DA9A296436
The repository 'https://pkgs.k8s.io/core:/stable:/v1.36/deb InRelease' is not signed.
```

**원인:** 서명 키 파일이 비어 있거나 잘못 생성됨.

**해결**

```bash
sudo rm -f /etc/apt/keyrings/kubernetes-apt-keyring.gpg
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.36/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
sudo chmod 644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg
sudo apt update
```

---

## 5. SSH `REMOTE HOST IDENTIFICATION HAS CHANGED`

**원인:** 이전 VM도 `127.0.0.1:2222`를 썼기 때문에, 새 VM의 호스트 키가 `known_hosts`의 기존 지문과 달랐다. 공격이 아니다.

**해결**

```powershell
ssh-keygen -R "[127.0.0.1]:2222"
```

---

## 6. 재부팅 후 파드 `Unknown`

**원인:** 재부팅으로 컨테이너는 모두 꺼졌지만 API 서버에는 이전 파드 기록이 남아 있다. kubelet이 다시 올라와 상태를 확인하기 전까지 Unknown으로 표시된다.

**해결:** Cilium이 준비되면 자동으로 정리된다. 오래 남으면 `kubectl delete pod -l app=web` → Deployment가 새로 생성.

---

## 7. Ollama 파드가 25분 동안 `ContainerCreating`

**원인:** `ollama/ollama` 이미지에 GPU 라이브러리가 포함돼 압축 해제 후 5GB 이상. 느린 VM에서 다운로드 + 압축 해제에 오래 걸림.

**확인 방법**

```bash
kubectl describe pod -n ai -l app=ollama | tail -n 10      # 마지막 이벤트가 Pulling이면 진행 중
sudo du -sh /var/lib/containerd/io.containerd.content.v1.content/ingest/
sudo du -sh /var/lib/containerd/io.containerd.snapshotter.v1.overlayfs/
```

| ingest | overlayfs | 상태 |
|---|---|---|
| 증가 | - | 다운로드 중 |
| 비어 있음(4.0K) | 증가 | 압축 해제 중 |
| 그대로 | 그대로 | 멈춤 → 파드 삭제로 재시작 (받은 조각은 이어받음) |

배포 직후의 `FailedScheduling: pod has unbound immediate PersistentVolumeClaims`는 PVC와 Deployment를 동시에 만들어서 생긴 일시적 경고. 바로 다음에 `Scheduled`가 나오면 무시해도 된다.

---

## 8. JSON 응답이 중간에 잘림

**증상**

```
"response":"우리는 \"
```

**원인:** 답변 안의 따옴표는 JSON에서 `\"`로 이스케이프된다. `grep -o '"response":"[^"]*"'`의 `[^"]*`가 그 따옴표에서 멈췄다.

**해결:** JSON은 JSON 파서로 다룬다.

```bash
... | python3 -c 'import sys, json; print(json.load(sys.stdin)["response"])'
```

---

## 9. port-forward 중복 실행 → `Exit 1`

**증상**

```
[1]-  Running   kubectl port-forward -n ai svc/inference-gateway 8081:80 ...
[2]+  Exit 1    kubectl port-forward -n ai svc/inference-gateway 8081:80 ...
```

**원인:** 8081을 이미 `[1]`이 사용 중이라 `[2]`가 포트를 열지 못하고 종료. 에러 메시지는 `> /dev/null 2>&1`로 버려져 보이지 않았다.

**해결:** 조치 불필요. `jobs`로 살아 있는 작업을 확인하고, 끌 때는 `kill %1`.

같은 이유로 port-forward 포트를 8081로 정했다. 8080은 Cilium 게이트웨이(hostNetwork)가 VM 포트를 직접 쓰고 있다.
