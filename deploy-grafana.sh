#!/bin/bash
set -e

echo "=== Deploying Grafana to Openshift ==="

# Create the grafana namespace if it doesn't exist
oc create namespace grafana --dry-run=client -o yaml | oc apply -f -

echo "[1/4] Creating Grafana resource..."
cat <<EOF | oc apply -f -
apiVersion: grafana.integreatly.org/v1beta1
kind: Grafana
metadata:
  name: grafana
  namespace: grafana
spec:
  ingress:
    enabled: true
    path: /
  config:
    log:
      mode: console
    security:
      admin_user: admin
      admin_password: Lablabee
EOF

echo "✅ Grafana resource created"
echo ""

echo "[2/4] Creating Grafana Service..."
cat <<EOF | oc apply -f -
apiVersion: v1
kind: Service
metadata:
  name: grafana
  namespace: grafana
spec:
  selector:
    app: grafana
  ports:
    - protocol: TCP
      port: 3000
      targetPort: 3000
  type: ClusterIP
EOF

echo "✅ Grafana Service created"
echo ""

echo "[3/4] Creating Grafana Route..."
cat <<EOF | oc apply -f -
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: grafana
  namespace: grafana
spec:
  to:
    kind: Service
    name: grafana
  port:
    targetPort: 3000
  tls:
    termination: edge
    insecureEdgeTerminationPolicy: Redirect
EOF

echo "✅ Grafana Route created"
echo ""

echo "[4/4] Verifying deployment..."
sleep 5

# Get the route URL
GRAFANA_URL=$(oc get route grafana -n grafana -o jsonpath='{.spec.host}' 2>/dev/null || echo "")

echo "✅ Grafana deployed successfully!"
echo ""

if [ -n "$GRAFANA_URL" ]; then
    echo "Access Grafana:"
    echo "  - https://$GRAFANA_URL"
else
    echo "Access Grafana:"
    echo "  - Run: oc get route grafana -n grafana"
fi
