#!/usr/bin/env bash
# Live demonstration in one command: opens Grafana and Argo CD in the browser, then runs five
# named 2-minute tests one after another, printing what happens every 5 seconds, and ends with
# a summary table. Everything is put back as it was afterwards.
#
# Usage (Git Bash, from anywhere):  bash autoscale-lab/scripts/demo.sh
# Optional: DEMO_GAP=15 (seconds between tests), DEMO_TESTS="1 2 3 4 5" (which tests to run),
#           DEMO_OPEN=0 (do not open browser tabs)
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh

GAP=${DEMO_GAP:-10}
SETTLE=${DEMO_SETTLE:-40}
TESTS=${DEMO_TESTS:-"1 2 3 4 5"}
OUT="demo-results/$(date +%Y%m%d-%H%M%S)"
GRAFANA_URL="http://localhost:3000/d/autoscale-lab/autoscale-lab?from=now-10m&to=now&refresh=5s"
ARGO_URL="https://localhost:8080/applications"

T_NAME[1]="Fixed 4 pods, steady 12 requests/s";        T_POL[1]=fixed;      T_PAT[1]=demo_steady; T_START[1]=4; T_CHAOS[1]=0
T_NAME[2]="Fixed 4 pods, sudden spike to 36 req/s";    T_POL[2]=fixed;      T_PAT[2]=demo_spike;  T_START[2]=4; T_CHAOS[2]=0
T_NAME[3]="HPA (scales on CPU), sudden spike";         T_POL[3]=hpa;        T_PAT[3]=demo_spike;  T_START[3]=2; T_CHAOS[3]=0
T_NAME[4]="KEDA (scales on requests/s), sudden spike"; T_POL[4]=keda;       T_PAT[4]=demo_spike;  T_START[4]=2; T_CHAOS[4]=0
T_NAME[5]="Predictive, sudden spike + 3 pods killed";  T_POL[5]=predictive; T_PAT[5]=demo_spike;  T_START[5]=2; T_CHAOS[5]=1

T_LOOK[1]="4 pods can serve about 20 req/s, so 12 req/s is easy: no scaling needed, latency stays low."
T_LOOK[2]="4 pods cannot serve 36 req/s. Watch latency climb and requests fail: nothing adds pods."
T_LOOK[3]="HPA waits for CPU to rise on the existing pods, so it adds pods late."
T_LOOK[4]="KEDA watches the request rate itself, so it starts adding pods earlier than HPA."
T_LOOK[5]="Predictive forecasts 20 s ahead and scales before the pods are overloaded. Pods are killed at 0:40, 1:00, 1:20."

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
line() { printf '%.0s─' $(seq 1 78); echo; }

# offered load in requests/s at second t of a pattern (for the live readout)
rate_at() {
  awk -v t="$2" -v p="$1" 'BEGIN{
    if (p=="demo_steady") r=12;
    else if (t<15) r=5; else if (t<25) r=5+(t-15)*3.1; else if (t<105) r=36; else if (t<110) r=36-(t-105)*6.2; else r=5;
    printf "%d", r+0.5 }'
}

remove_policies() {
  kc delete hpa workload-hpa --ignore-not-found >/dev/null 2>&1
  kc delete scaledobject workload-keda --ignore-not-found >/dev/null 2>&1
  kc delete -f k8s/policies/predictive.yaml --ignore-not-found >/dev/null 2>&1
}
reset_pods() {   # exactly $1 fresh, idle pods, no policy
  remove_policies
  kc scale deployment/workload --replicas="$1" >/dev/null
  # fresh pods drop requests still queued from the previous test
  kc rollout restart deployment/workload >/dev/null
  kc rollout status deployment/workload --timeout=180s >/dev/null 2>&1
  for _ in $(seq 1 60); do
    ready=$(kc get deploy workload -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
    total=$(kc get pods -l app=workload --no-headers 2>/dev/null | wc -l)
    [[ "${ready:-0}" -eq "$1" && "$total" -eq "$1" ]] && return 0
    sleep 2
  done
}
# After an overload, requests that were queued in Docker's port forwarding keep reaching the
# fresh pods for a minute or more. Wait until every pod is idle (and at least SETTLE seconds),
# so the next policy starts from a clean state and is not fooled by leftover load.
wait_idle() {
  local t0=$(date +%s) quiet=0 cpu el
  while :; do
    el=$(( $(date +%s) - t0 ))
    cpu=$(kc top pods -l app=workload --no-headers 2>/dev/null | awk '{v=$2; sub("m","",v); if (v+0>m) m=v+0} END{print m+0}')
    if (( cpu < 50 )); then quiet=$((quiet+1)); else quiet=0; fi
    printf '\r Preparing: %s pods, policy %s ... waiting for idle pods (busiest %4sm CPU, %3ds) ' "$1" "$2" "$cpu" "$el"
    (( el >= SETTLE && quiet >= 3 )) && break
    (( el >= 300 )) && break
    sleep 5
  done
}
apply_policy() {
  case "$1" in
    hpa)        kc apply -f k8s/policies/hpa-cpu.yaml >/dev/null 2>&1 ;;
    keda)       kc apply -f k8s/policies/keda-prometheus.yaml >/dev/null 2>&1 ;;
    predictive) kc apply -f k8s/policies/predictive.yaml >/dev/null
                kc rollout status deploy/predictor --timeout=60s >/dev/null ;;
  esac
}

PF_PID=""
restore() {
  echo; bold "Putting the cluster back as it was..."
  [[ -n "$PF_PID" ]] && kill "$PF_PID" 2>/dev/null
  jobs -p | xargs -r kill 2>/dev/null
  remove_policies
  kc scale deployment/workload --replicas=2 >/dev/null 2>&1
  kc apply -f gitops/applications/ >/dev/null 2>&1   # Argo CD back on; it restores the KEDA policy from Git
  echo "Done. Results of this demo: autoscale-lab/$OUT"
}
trap restore EXIT
trap 'exit 130' INT

# ---------------------------------------------------------------- preparation
clear 2>/dev/null; line; bold " Autoscale Lab: live demonstration"; line
if ! docker info >/dev/null 2>&1; then
  echo "Docker is not running. Start Docker Desktop, wait for 'Engine running', and run this again."
  trap - EXIT; exit 1
fi
if ! kc get nodes >/dev/null 2>&1; then
  echo "Starting the cluster nodes..."
  docker start autoscale-lab-control-plane autoscale-lab-worker autoscale-lab-worker2 >/dev/null 2>&1
  for _ in $(seq 1 60); do kc get nodes >/dev/null 2>&1 && break; sleep 3; done
fi
if kc get nodes >/dev/null 2>&1; then
  kc wait --for=condition=Ready nodes --all --timeout=180s >/dev/null 2>&1
  for ns in default monitoring keda argocd; do
    kc -n "$ns" wait --for=condition=Available deploy --all --timeout=300s >/dev/null 2>&1
  done
fi
if ! kc get nodes >/dev/null 2>&1; then
  echo "The cluster is not reachable."
  echo "(If the cluster was deleted, rebuild it first: scripts/setup.sh -var enable_grafana=true -var enable_argocd=true)"
  trap - EXIT; exit 1
fi
echo "Cluster: $(kc get nodes --no-headers | wc -l) nodes ready"
mkdir -p "$OUT"

# Grafana and Argo CD read-only without logging in (no-op when already set)
kc -n monitoring set env deploy/grafana GF_AUTH_ANONYMOUS_ENABLED=true GF_AUTH_ANONYMOUS_ORG_ROLE=Viewer >/dev/null 2>&1
kc -n argocd patch configmap argocd-cm --type merge -p '{"data":{"users.anonymous.enabled":"true"}}' >/dev/null 2>&1
kc -n argocd patch configmap argocd-rbac-cm --type merge -p '{"data":{"policy.default":"role:readonly"}}' >/dev/null 2>&1
kc -n monitoring rollout status deploy/grafana --timeout=120s >/dev/null 2>&1

# The tests install their own policies and restart pods, so Argo CD must not undo that meanwhile
for app in scaling-policy workload; do
  kc -n argocd patch application "$app" --type merge -p '{"spec":{"syncPolicy":null}}' >/dev/null 2>&1
done

kc -n argocd port-forward svc/argocd-server 8080:443 >/dev/null 2>&1 &
PF_PID=$!
sleep 3
if [[ "${DEMO_OPEN:-1}" == "1" ]]; then
  cmd.exe /c start "" "$GRAFANA_URL" >/dev/null 2>&1
  cmd.exe /c start "" "$ARGO_URL" >/dev/null 2>&1
fi
echo "Grafana dashboard: $GRAFANA_URL"
echo "Argo CD:           $ARGO_URL  (accept the self-signed certificate warning)"
echo
bold "Tests:"
for i in $TESTS; do echo "  $i. ${T_NAME[$i]}  (2 min)"; done
echo
echo "test,policy,pattern,requests,failed_pct,p95_ms,first_new_pod_s,peak_pods" > "$OUT/summary.csv"

# ---------------------------------------------------------------- tests
for i in $TESTS; do
  line; bold " TEST $i of 5: ${T_NAME[$i]}"; line
  echo " What to look for: ${T_LOOK[$i]}"
  printf " Preparing: %s pods, policy %s ..." "${T_START[$i]}" "${T_POL[$i]}"
  reset_pods "${T_START[$i]}"
  wait_idle "${T_START[$i]}" "${T_POL[$i]}"
  apply_policy "${T_POL[$i]}"
  printf '\r Preparing: %s pods, policy %s ... ready.%50s\n' "${T_START[$i]}" "${T_POL[$i]}"
  echo
  printf '  %-6s %-16s %-10s %s\n' "time" "traffic sent" "pods" "note"

  k6 run -q -e PATTERN="${T_PAT[$i]}" --summary-export "$OUT/test$i-k6.json" load/k6-scenarios.js > "$OUT/test$i-k6.txt" 2>&1 &
  K6=$!
  CHAOS=""
  if [[ "${T_CHAOS[$i]}" == "1" ]]; then
    scripts/chaos.sh 40 1 3 20 > "$OUT/test$i-chaos.log" 2>&1 &
    CHAOS=$!
  fi

  start=$(date +%s); peak=0; first=""; start_pods=${T_START[$i]}; seen_kills=0
  while kill -0 "$K6" 2>/dev/null; do
    t=$(( $(date +%s) - start ))
    row=$(kc get deploy workload -o jsonpath='{.status.readyReplicas}/{.spec.replicas}' 2>/dev/null)
    ready=${row%%/*}; ready=${ready:-0}
    (( ready > peak )) && peak=$ready
    note=""
    if [[ -z "$first" && "$ready" -gt "$start_pods" ]]; then first=$t; note="first new pod ready"; fi
    if [[ -n "$CHAOS" ]]; then
      kills=$(grep -c CHAOS "$OUT/test$i-chaos.log" 2>/dev/null); kills=${kills:-0}
      (( kills > seen_kills )) && { note="pod killed (${kills} of 3)"; seen_kills=$kills; }
    fi
    printf '  %d:%02d   %-16s %-10s %s\n' $((t/60)) $((t%60)) "$(rate_at "${T_PAT[$i]}" "$t") req/s" "$row" "$note"
    sleep 5
  done
  [[ -n "$CHAOS" ]] && kill "$CHAOS" 2>/dev/null

  # result of this test, from the k6 summary
  read -r reqs failed p95 < <(python -I - "$OUT/test$i-k6.json" <<'EOF'
import json, sys
m = json.load(open(sys.argv[1]))["metrics"]
reqs = m["http_reqs"]["count"]
failed = m["http_req_failed"]["value"] * 100
p95 = m["http_req_duration"]["p(95)"]
print(int(reqs), f"{failed:.1f}", int(round(p95)))
EOF
)
  echo
  bold " Result: ${reqs} requests, ${failed}% failed, p95 latency ${p95} ms, peak ${peak} pods${first:+, first new pod after ${first} s}"
  echo "$i,${T_POL[$i]},${T_PAT[$i]},$reqs,$failed,$p95,${first:-},$peak" >> "$OUT/summary.csv"
  if [[ "$i" != "${TESTS##* }" ]]; then echo; echo " Next test in ${GAP} s..."; sleep "$GAP"; fi
done

# ---------------------------------------------------------------- summary
echo; line; bold " Summary"; line
printf '  %-44s %9s %8s %10s %7s\n' "test" "failed %" "p95 ms" "first pod" "peak"
for i in $TESTS; do
  IFS=, read -r _ _ _ _ f p fp pk < <(grep "^$i," "$OUT/summary.csv")
  printf '  %-44s %9s %8s %10s %7s\n' "$i. ${T_NAME[$i]}" "$f" "$p" "${fp:+${fp} s}" "$pk"
done
echo
echo " Same story as the report: fixed is fine until the load outgrows it; on a spike the"
echo " predictive policy reacts first and loses the fewest requests."
