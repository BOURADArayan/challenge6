#!/bin/bash

#==============================================================================
# Open5GS + UERANSIM Metrics Deployment Script
# Creates Services and ServiceMonitors for all components
# + Automatic Istio Injection
#==============================================================================

set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

NAMESPACE_OPEN5GS="open5gs"
NAMESPACE_MONITORING="monitoring"

# Complete list of components
# 5G Core Network Functions
CORE_COMPONENTS=("amf" "smf" "upf" "nrf" "ausf" "udm" "udr" "pcf" "nssf" "bsf" "scp")

# UERANSIM
UERANSIM_COMPONENTS=("gnb" "ue")

echo "=========================================="
echo "   OPEN5GS METRICS DEPLOYMENT"
echo "   + UERANSIM (gNodeB + UE)"
echo "=========================================="
echo ""
echo "5G Core Components: ${#CORE_COMPONENTS[@]}"
for comp in "${CORE_COMPONENTS[@]}"; do
    echo "  • open5gs-$comp"
done
echo ""
echo "UERANSIM Components: ${#UERANSIM_COMPONENTS[@]}"
for comp in "${UERANSIM_COMPONENTS[@]}"; do
    echo "  • ueransim-$comp"
done
echo ""
read -p "Continue? (y/n) " -n 1 -r
echo ""
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 1
fi

#==============================================================================
# PART 1: CHECKS
#==============================================================================

echo ""
echo -e "${GREEN}[1/6] Checks...${NC}"

# Check namespaces
for ns in $NAMESPACE_OPEN5GS $NAMESPACE_MONITORING; do
    if ! oc get namespace $ns &>/dev/null; then
        echo -e "  ${RED}❌ Namespace $ns does not exist${NC}"
        exit 1
    fi
    echo "  ✅ Namespace $ns exists"
done

# Check Prometheus
if ! oc get statefulset prometheus-prometheus -n $NAMESPACE_MONITORING &>/dev/null; then
    echo -e "  ${RED}❌ Prometheus not deployed${NC}"
    exit 1
fi
echo "  ✅ Prometheus deployed"

# Add label to monitoring namespace
echo ""
echo "Configuring monitoring namespace..."
oc label namespace $NAMESPACE_MONITORING name=monitoring --overwrite 2>/dev/null
echo "  ✅ Label name=monitoring added"

# NetworkPolicy
echo ""
echo "Configuring NetworkPolicy..."
echo "Existing NetworkPolicies:"
oc get networkpolicies -n $NAMESPACE_OPEN5GS -o custom-columns=NAME:.metadata.name --no-headers

cat <<EOF | oc apply -f -
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-prometheus
  namespace: $NAMESPACE_OPEN5GS
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          name: monitoring
    ports:
    - protocol: TCP
      port: 15020
EOF

echo "  ✅ NetworkPolicy allow-prometheus configured"

#==============================================================================
# PART 2: OPEN5GS CORE METRICS SERVICES
#==============================================================================

echo ""
echo -e "${GREEN}[2/6] Creating 5G Core metrics services...${NC}"

for comp in "${CORE_COMPONENTS[@]}"; do
    echo "  Creating service open5gs-${comp}-metrics..."
    
    cat <<EOF | oc apply -f -
apiVersion: v1
kind: Service
metadata:
  name: open5gs-${comp}-metrics
  namespace: $NAMESPACE_OPEN5GS
  labels:
    epc-mode: ${comp}
    component: metrics
    app: open5gs
spec:
  selector:
    epc-mode: ${comp}
  ports:
    - name: metrics
      port: 15020
      targetPort: 15020
      protocol: TCP
  type: ClusterIP
EOF
done

echo -e "  ${GREEN}✅ ${#CORE_COMPONENTS[@]} services created${NC}"

#==============================================================================
# PART 3: UERANSIM METRICS SERVICES
#==============================================================================

echo ""
echo -e "${GREEN}[3/6] Creating UERANSIM metrics services...${NC}"

for comp in "${UERANSIM_COMPONENTS[@]}"; do
    echo "  Creating service ueransim-${comp}-metrics..."
    
    cat <<EOF | oc apply -f -
apiVersion: v1
kind: Service
metadata:
  name: ueransim-${comp}-metrics
  namespace: $NAMESPACE_OPEN5GS
  labels:
    app: ueransim-${comp}
    component: metrics
spec:
  selector:
    app: ueransim-${comp}
  ports:
    - name: metrics
      port: 15020
      targetPort: 15020
      protocol: TCP
  type: ClusterIP
EOF
done

echo -e "  ${GREEN}✅ ${#UERANSIM_COMPONENTS[@]} services created${NC}"

#==============================================================================
# PART 4: SERVICEMONITORS
#==============================================================================

echo ""
echo -e "${GREEN}[4/6] Creating ServiceMonitors...${NC}"

# ServiceMonitors for 5G Core
for comp in "${CORE_COMPONENTS[@]}"; do
    echo "  Creating ServiceMonitor open5gs-${comp}..."
    
    cat <<EOF | oc apply -f -
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: open5gs-${comp}
  namespace: $NAMESPACE_MONITORING
  labels:
    release: prometheus
    component: open5gs
spec:
  selector:
    matchLabels:
      epc-mode: ${comp}
  namespaceSelector:
    matchNames:
      - $NAMESPACE_OPEN5GS
  endpoints:
    - port: metrics
      interval: 30s
      scrapeTimeout: 30s
      path: /stats/prometheus
EOF
done

# ServiceMonitors for UERANSIM
for comp in "${UERANSIM_COMPONENTS[@]}"; do
    echo "  Creating ServiceMonitor ueransim-${comp}..."
    
    cat <<EOF | oc apply -f -
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: ueransim-${comp}
  namespace: $NAMESPACE_MONITORING
  labels:
    release: prometheus
    component: ueransim
spec:
  selector:
    matchLabels:
      app: ueransim-${comp}
  namespaceSelector:
    matchNames:
      - $NAMESPACE_OPEN5GS
  endpoints:
    - port: metrics
      interval: 30s
      scrapeTimeout: 30s
      path: /stats/prometheus
EOF
done

TOTAL_SM=$((${#CORE_COMPONENTS[@]} + ${#UERANSIM_COMPONENTS[@]}))
echo -e "  ${GREEN}✅ $TOTAL_SM ServiceMonitors created${NC}"
echo "     • interval: 30s"
echo "     • scrapeTimeout: 30s"

#==============================================================================
# PART 5: ISTIO INJECTION
#==============================================================================

echo ""
echo -e "${GREEN}[5/6] Automatic Istio injection...${NC}"
echo ""

# Check pods without Istio
PODS_WITHOUT_ISTIO=()
DEPLOYMENTS_TO_ANNOTATE=()

echo "Checking Istio injection in pods..."

# Component to deployment mapping
declare -A COMP_TO_DEPLOY=(
    ["upf"]="open5gs-upf-deployment"
    ["pcf"]="open5gs-pcf-deployment"
    ["gnb"]="ueransim-gnb"
    ["ue"]="ueransim-ue"
)

for comp in upf pcf gnb ue; do
    if [ "$comp" = "gnb" ] || [ "$comp" = "ue" ]; then
        LABEL="app=ueransim-$comp"
    else
        LABEL="epc-mode=$comp"
    fi
    
    POD=$(oc get pod -n $NAMESPACE_OPEN5GS -l $LABEL -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
    
    if [ ! -z "$POD" ]; then
        CONTAINERS=$(oc get pod $POD -n $NAMESPACE_OPEN5GS -o jsonpath='{.spec.containers[*].name}')
        
        if ! echo "$CONTAINERS" | grep -q "istio-proxy"; then
            echo "  ❌ $comp ($POD): Istio MISSING"
            PODS_WITHOUT_ISTIO+=("$comp")
            DEPLOYMENTS_TO_ANNOTATE+=("${COMP_TO_DEPLOY[$comp]}")
        else
            echo "  ✅ $comp ($POD): Istio present"
        fi
    fi
done

# If some pods don't have Istio, add annotations
if [ ${#PODS_WITHOUT_ISTIO[@]} -gt 0 ]; then
    echo ""
    echo "Adding sidecar.istio.io/inject=true annotation to ${#DEPLOYMENTS_TO_ANNOTATE[@]} deployments..."
    
    for deploy in "${DEPLOYMENTS_TO_ANNOTATE[@]}"; do
        if oc get deployment $deploy -n $NAMESPACE_OPEN5GS &>/dev/null; then
            echo "  Annotating $deploy..."
            oc patch deployment $deploy -n $NAMESPACE_OPEN5GS -p '{"spec":{"template":{"metadata":{"annotations":{"sidecar.istio.io/inject":"true"}}}}}' >/dev/null 2>&1
            echo "    ✅ Annotated"
        fi
    done
    
    echo ""
    echo "Waiting for automatic redeployment (120 seconds)..."
    sleep 120
    
    # Verification after injection
    echo ""
    echo "Verification after injection..."
    ALL_OK=true
    
    for comp in "${PODS_WITHOUT_ISTIO[@]}"; do
        if [ "$comp" = "gnb" ] || [ "$comp" = "ue" ]; then
            LABEL="app=ueransim-$comp"
        else
            LABEL="epc-mode=$comp"
        fi
        
        POD=$(oc get pod -n $NAMESPACE_OPEN5GS -l $LABEL -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
        
        if [ ! -z "$POD" ]; then
            CONTAINERS=$(oc get pod $POD -n $NAMESPACE_OPEN5GS -o jsonpath='{.spec.containers[*].name}')
            
            if echo "$CONTAINERS" | grep -q "istio-proxy"; then
                echo "  ✅ $comp ($POD): Istio injected successfully"
            else
                echo "  ❌ $comp ($POD): Istio still missing"
                ALL_OK=false
            fi
        fi
    done
    
    if $ALL_OK; then
        echo -e "  ${GREEN}✅ All pods now have Istio${NC}"
    else
        echo -e "  ${YELLOW}⚠️  Some pods don't have Istio yet (wait 2-3 min)${NC}"
    fi
else
    echo "  ✅ All pods already have Istio"
fi

#==============================================================================
# PART 6: VALIDATION
#==============================================================================

echo ""
echo -e "${GREEN}[6/6] Validation...${NC}"

# Wait for discovery
echo ""
echo "Waiting for Prometheus discovery (90 seconds)..."
for i in {90..1}; do
    echo -ne "  $i seconds remaining...\r"
    sleep 1
done
echo ""

# Metrics services
echo ""
echo "=== Metrics Services ==="
SVC_COUNT=$(oc get svc -n $NAMESPACE_OPEN5GS -l component=metrics --no-headers 2>/dev/null | wc -l)
TOTAL_SVC=$((${#CORE_COMPONENTS[@]} + ${#UERANSIM_COMPONENTS[@]}))
echo "Total: $SVC_COUNT / $TOTAL_SVC"

echo ""
echo "5G Core:"
oc get svc -n $NAMESPACE_OPEN5GS -l component=metrics,app=open5gs -o custom-columns=NAME:.metadata.name,SELECTOR:.spec.selector.epc-mode,PORT:.spec.ports[0].port --no-headers 2>/dev/null || echo "  None"

echo ""
echo "UERANSIM:"
oc get svc -n $NAMESPACE_OPEN5GS -l component=metrics,app!=open5gs -o custom-columns=NAME:.metadata.name,SELECTOR:.spec.selector.app,PORT:.spec.ports[0].port --no-headers 2>/dev/null || echo "  None"

# ServiceMonitors
echo ""
echo "=== ServiceMonitors ==="
SM_CORE=$(oc get servicemonitors -n $NAMESPACE_MONITORING -l component=open5gs --no-headers 2>/dev/null | wc -l)
SM_UERANSIM=$(oc get servicemonitors -n $NAMESPACE_MONITORING -l component=ueransim --no-headers 2>/dev/null | wc -l)
SM_TOTAL=$((SM_CORE + SM_UERANSIM))

echo "Total: $SM_TOTAL / $TOTAL_SVC"
echo "  • 5G Core: $SM_CORE"
echo "  • UERANSIM: $SM_UERANSIM"

# Test Prometheus
PROM_URL="https://$(oc get route prometheus -n $NAMESPACE_MONITORING -o jsonpath='{.spec.host}')"

echo ""
echo "=== Prometheus Targets Test ==="
TARGETS_JSON=$(curl -k -s "$PROM_URL/api/v1/targets" 2>/dev/null)

if [ -z "$TARGETS_JSON" ]; then
    echo -e "${YELLOW}⚠️  Prometheus not yet accessible${NC}"
else
    TARGETS_UP=$(echo "$TARGETS_JSON" | jq -r '.data.activeTargets[] | select(.labels.namespace=="'$NAMESPACE_OPEN5GS'" and .health=="up") | .labels.job' 2>/dev/null | wc -l)
    TARGETS_DOWN=$(echo "$TARGETS_JSON" | jq -r '.data.activeTargets[] | select(.labels.namespace=="'$NAMESPACE_OPEN5GS'" and .health=="down") | .labels.job' 2>/dev/null | wc -l)
    TARGETS_TOTAL=$((TARGETS_UP + TARGETS_DOWN))
    
    echo "Detected targets: $TARGETS_TOTAL / $TOTAL_SVC"
    echo "  • UP: $TARGETS_UP"
    echo "  • DOWN: $TARGETS_DOWN"
    
    if [ "$TARGETS_UP" -gt 0 ]; then
        echo ""
        echo "UP Targets:"
        echo "$TARGETS_JSON" | jq -r '.data.activeTargets[] | select(.labels.namespace=="'$NAMESPACE_OPEN5GS'" and .health=="up") | "  • \(.labels.job)"'
    fi
fi

# Check Istio
echo ""
echo "=== Final Istio Verification ==="
ISTIO_COUNT=$(oc get pods -n $NAMESPACE_OPEN5GS -o jsonpath='{range .items[*]}{.spec.containers[*].name}{"\n"}{end}' 2>/dev/null | grep -c istio-proxy || echo 0)
TOTAL_PODS=$(oc get pods -n $NAMESPACE_OPEN5GS --no-headers 2>/dev/null | wc -l)
echo "Pods with istio-proxy: $ISTIO_COUNT / $TOTAL_PODS"

#==============================================================================
# SUMMARY
#==============================================================================

echo ""
echo "=========================================="
echo "   DEPLOYMENT COMPLETED"
echo "=========================================="
echo ""
echo -e "${GREEN}✅ Infrastructure deployed:${NC}"
echo ""
echo "Metrics services: $SVC_COUNT / $TOTAL_SVC"
echo "  • 5G Core (AMF, SMF, UPF, NRF, AUSF, UDM, UDR, PCF, NSSF, BSF, SCP)"
echo "  • UERANSIM (gNodeB, UE)"
echo ""
echo "ServiceMonitors: $SM_TOTAL / $TOTAL_SVC"
echo "  • 5G Core: $SM_CORE"
echo "  • UERANSIM: $SM_UERANSIM"
echo ""
echo "Network configuration:"
echo "  • NetworkPolicy: allow-prometheus"
echo "  • Namespace label: name=monitoring"
echo "  • Istio injection: enabled"
echo ""

if [ ! -z "$TARGETS_JSON" ]; then
    if [ "$TARGETS_UP" -ge 8 ]; then
        echo -e "${GREEN}✅ SUCCESS! Prometheus collecting $TARGETS_UP/$TARGETS_TOTAL targets${NC}"
    elif [ "$TARGETS_UP" -gt 0 ]; then
        echo -e "${YELLOW}⚠️  Prometheus collecting $TARGETS_UP/$TARGETS_TOTAL targets${NC}"
        echo "Wait 2-3 minutes for complete stabilization"
    else
        echo -e "${YELLOW}⚠️  No UP targets detected${NC}"
        echo "Wait an additional 2-3 minutes"
    fi
fi

echo ""
echo "=========================================="
echo "   ACCESS"
echo "=========================================="
echo ""
echo "Prometheus UI:"
echo "  $PROM_URL"
echo ""
echo "Check targets:"
echo "  $PROM_URL/targets"
echo ""
echo "Grafana (if deployed):"
echo "  https://grafana-grafana.apps-crc.testing"
echo ""
echo "Useful commands:"
echo ""
echo "1. List all metrics services:"
echo "   oc get svc -n $NAMESPACE_OPEN5GS -l component=metrics"
echo ""
echo "2. List all ServiceMonitors:"
echo "   oc get servicemonitors -n $NAMESPACE_MONITORING -l 'component in (open5gs,ueransim)'"
echo ""
echo "3. Test targets via API:"
echo "   curl -k '$PROM_URL/api/v1/targets' | jq -r '.data.activeTargets[] | select(.labels.namespace==\"$NAMESPACE_OPEN5GS\") | \"\(.labels.job): \(.health)\"'"
echo ""
echo "4. Check Istio in all pods:"
echo "   oc get pods -n $NAMESPACE_OPEN5GS -o jsonpath='{range .items[*]}{.metadata.name}{\"\\\t\"}{.spec.containers[*].name}{\"\\\n\"}{end}' | grep istio"
echo ""
echo "=========================================="

# Save report
cat > open5gs-metrics-deployment.txt <<EOF
========================================
OPEN5GS METRICS DEPLOYMENT
Date: $(date)
========================================

Monitored components:

5G Core (${#CORE_COMPONENTS[@]}):
$(for comp in "${CORE_COMPONENTS[@]}"; do echo "  - open5gs-$comp"; done)

UERANSIM (${#UERANSIM_COMPONENTS[@]}):
$(for comp in "${UERANSIM_COMPONENTS[@]}"; do echo "  - ueransim-$comp"; done)

Metrics services created: $SVC_COUNT
ServiceMonitors created: $SM_TOTAL
Targets UP: ${TARGETS_UP:-0} / ${TARGETS_TOTAL:-0}
Pods with Istio: $ISTIO_COUNT / $TOTAL_PODS

Configuration:
- NetworkPolicy: allow-prometheus
- Namespace label: name=monitoring
- ScrapeTimeout: 30s
- Istio injection: automatic

Prometheus URL: $PROM_URL

========================================
EOF

echo ""
echo "Report saved: open5gs-metrics-deployment.txt"
echo ""
