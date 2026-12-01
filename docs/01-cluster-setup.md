# 01. 클러스터 구축

VM 한 대에 kubeadm으로 단일 노드 쿠버네티스 클러스터를 만든다.

## 전체 흐름

```
VM 생성 → 노드 사전 준비 → containerd → kubeadm/kubelet/kubectl → kubeadm init → Cilium
```

| 구성요소 | 역할 |
|---|---|
| containerd | 컨테이너를 실제로 실행하는 런타임. 쿠버네티스는 컨테이너를 직접 띄우지 않고 containerd에게 시킨다 |
| kubelet | 모든 노드에서 상주하며 파드를 띄우고 감시하는 에이전트 |
| kubeadm | 클러스터를 처음 세팅하는 설치 도구 |
| kubectl | 사람이 클러스터에 명령을 내리는 CLI |
| Cilium | 파드 네트워크를 만드는 CNI. eBPF 기반 |

## 1. VM

| 항목 | 값 | 이유 |
|---|---|---|
| OS | Ubuntu Server 24.04 LTS (GUI 없음) | 자료가 많고, GUI를 빼면 RAM 절약 |
| CPU | 2 | kubeadm은 2코어 미만이면 preflight에서 실패 |
| RAM | 4096MB | 쿠버네티스 기본 구성요소만 1.5~2GB 사용 |
| 디스크 | 50GB 동적 할당 | 이미지·모델 파일 저장 |
| 호스트명 | `kube` | 쿠버네티스는 호스트명을 노드 이름으로 사용 |
| 설치 옵션 | OpenSSH server 체크, Featured snaps 선택 안 함 | microk8s 같은 다른 배포판이 섞이지 않게 |

> VirtualBox 무인 설치(Unattended Installation)는 건너뛴다. 무인 설치를 쓰면 OpenSSH·호스트명·계정을 직접 고를 수 없다.

SSH 포트포워딩: 호스트 `127.0.0.1:2222` → 게스트 `22`

```powershell
ssh -p 2222 www@127.0.0.1
```

## 2. 노드 사전 준비 — `scripts/01-node-prep.sh`

| 작업 | 이유 |
|---|---|
| swap 끄기 + fstab 주석 처리 | kubelet은 swap이 켜져 있으면 기동하지 않는다. 메모리 계산이 디스크로 새어나가 스케줄링이 틀어지기 때문 |
| `overlay` 모듈 | 컨테이너 이미지를 층층이 겹쳐 쓰는 파일시스템 |
| `br_netfilter` 모듈 | 브리지를 지나는 파드 트래픽을 iptables가 볼 수 있게 함 |
| `bridge-nf-call-iptables = 1` | 브리지 트래픽을 실제로 iptables로 보냄 (`br_netfilter`가 있어야 설정 가능) |
| `ip_forward = 1` | 노드가 라우터처럼 패킷을 다른 인터페이스로 넘김 |

모든 설정을 **"지금 바로"(swapoff, modprobe, sysctl --system)** 와 **"재부팅 후에도"(fstab, modules-load.d, sysctl.d)** 두 번 적용한다.

## 3. containerd — `scripts/02-install-containerd.sh`

- 기본 설정 파일을 `containerd config default`로 생성한 뒤 `SystemdCgroup = true`로 변경
- **이유:** Ubuntu는 cgroup을 systemd가 관리한다. containerd가 다른 방식(cgroupfs)을 쓰면 자원 관리자가 둘이 되어 파드가 이유 없이 재시작될 수 있다.

## 4. kubeadm · kubelet · kubectl — `scripts/03-install-kubeadm.sh`

- `pkgs.k8s.io`의 **v1.36** 저장소 사용 (마이너 버전마다 저장소가 따로 있음)
- 서명 키를 `/etc/apt/keyrings/`에 저장하고, 저장소 줄에 `signed-by`로 이 키만 쓰도록 지정
- `apt-mark hold`로 버전 고정 — 셋의 버전이 어긋나면 클러스터가 깨질 수 있어서 `apt upgrade`에서 제외
- 설치 직후 kubelet이 계속 재시작하는 것은 **정상**. `kubeadm init`이 설정을 만들어 줄 때까지 대기 중

## 5. 클러스터 생성 — `scripts/04-init-cluster.sh`

```bash
sudo kubeadm init --pod-network-cidr=10.244.0.0/16
```

- `10.244.0.0/16`을 쓰는 이유: VirtualBox NAT 대역이 `10.0.2.0/24`인데, Cilium 기본 대역(`10.0.0.0/8`)은 이와 겹친다.
- `kubeadm init`은 **한 번만** 실행한다. 두 번 실행하면 포트 사용 중, 매니페스트 존재 등의 preflight 에러가 난다.

kubectl 설정:

```bash
mkdir -p $HOME/.kube
sudo cp -i /etc/kubernetes/admin.conf $HOME/.kube/config
sudo chown $(id -u):$(id -g) $HOME/.kube/config
```

단일 노드라 컨트롤 플레인 taint 제거:

```bash
kubectl taint nodes --all node-role.kubernetes.io/control-plane-
```

이 시점에 노드는 **NotReady**, coredns는 **Pending** — CNI가 없어서 정상.

## 6. Cilium

```bash
cilium install --set ipam.mode=kubernetes --set operator.replicas=1
cilium status --wait
```

| 옵션 | 이유 |
|---|---|
| `ipam.mode=kubernetes` | 파드 IP를 Cilium 기본 대역이 아니라 kubeadm이 노드에 정해준 `10.244.0.0/24`에서 할당 |
| `operator.replicas=1` | 기본 2개인데, 노드가 하나면 두 번째 operator가 갈 곳이 없어 Pending으로 남음 |

Cilium 에이전트는 eBPF 프로그램 로드 등으로 시작이 느리다. 초반의 `cilium.sock: no such file` 에러는 에이전트가 아직 준비 중이라는 뜻이며, 몇 분 기다리면 OK가 된다.

## 결과

```
NAME   STATUS   ROLES           VERSION
kube   Ready    control-plane   v1.36.7
```
