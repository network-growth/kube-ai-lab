#!/bin/bash
# 추론 게이트웨이 부하 테스트: 동시 요청을 보내고 응답 시간 통계를 출력
# 사용법: bash scripts/07-load-test.sh <게이트웨이 주소> [요청 수] [동시 요청 수]
#   예) bash scripts/07-load-test.sh localhost:8080          # 일반 라우팅 (Cilium)
#       bash scripts/07-load-test.sh localhost:8081          # 추론 라우팅 (Agentgateway, port-forward)
set -euo pipefail

URL="$1"
N="${2:-24}"   # 값을 안 주면 24
P="${3:-8}"    # 값을 안 주면 8

# seq로 N개의 줄을 만들고, xargs -P로 P개씩 동시에 curl 실행
# 응답 본문은 버리고 요청별 전체 소요 시간만 출력
seq "$N" | xargs -P "$P" -I{} \
  curl -s -o /dev/null -w "%{time_total}\n" "$URL/v1/completions" \
    -H 'Content-Type: application/json' \
    -d '{"model":"Qwen/Qwen3-32B","prompt":"hi","max_tokens":20}' \
| python3 -c '
import sys
t = sorted(float(x) for x in sys.stdin)
slow = sum(1 for x in t if x > 3)
print(f"요청 {len(t)}개 | 평균 {sum(t)/len(t):.2f}s | 중간값 {t[len(t)//2]:.2f}s | 최대 {t[-1]:.2f}s | 3초 넘은 요청 {slow}개")
'
