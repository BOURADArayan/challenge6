#!/bin/bash
set -e

echo "=== Deploying Prometheus to Openshift ==="


# Create the monitoring namespace if it doesn't exist
oc create namespace monitoring --dry-run=client -o yaml | oc apply -f -

echo "[1/5] Creating Prometheus ServiceAccount..."
cat <<EOF | oc apply -f -
apiVersion: v1
kind: ServiceAccount
metadata:
  name: prometheus
  namespace: monitoring
EOF

echo "✅ ServiceAccount created"
echo ""

echo "[2/5] Creating Prometheus ClusterRole..."
cat <<EOF | oc apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: prometheus
rules:
  - apiGroups: [""]
    resources:
      - nodes
      - nodes/metrics
      - services
      - endpoints
      - pods
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources:
      - configmaps
    verbs: ["get"]
  - apiGroups: ["networking.k8s.io"]
    resources:
      - ingresses
    verbs: ["get", "list", "watch"]
  - nonResourceURLs: ["/metrics"]
    verbs: ["get"]
EOF

echo "✅ ClusterRole created"
echo ""

echo "[3/5] Creating Prometheus ClusterRoleBinding..."
cat <<EOF | oc apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: prometheus
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: prometheus
subjects:
  - kind: ServiceAccount
    name: prometheus
    namespace: monitoring
EOF

echo "✅ ClusterRoleBinding created"
echo ""

echo "[4/5] Creating Prometheus resource..."
cat <<EOF | oc apply -f -
apiVersion: monitoring.coreos.com/v1
kind: Prometheus
metadata:
  name: prometheus
  namespace: monitoring
spec:
  replicas: 1
  serviceAccountName: prometheus
  serviceMonitorSelector: {}
  serviceMonitorNamespaceSelector: {}
  podMonitorSelector: {}
  podMonitorNamespaceSelector: {}
  resources:
    requests:
      memory: 512Mi
      cpu: 200m
    limits:
      memory: 2Gi
      cpu: 1000m
  retention: 7d
  externalUrl: https://prometheus-monitoring.apps-crc.testing
EOF

echo "✅ Prometheus resource created"
echo ""

echo "[5/5] Creating Prometheus Route..."
cat <<EOF | oc apply -f -
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: prometheus
  namespace: monitoring
spec:
  to:
    kind: Service
    name: prometheus-operated
  port:
    targetPort: 9090
  tls:
    termination: edge
    insecureEdgeTerminationPolicy: Redirect
EOF

echo "✅ Route created"
echo ""
echo "✅ Prometheus deployed successfully!"
echo ""
