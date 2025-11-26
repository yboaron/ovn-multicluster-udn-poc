#!/bin/bash

set -e

# Configuration
CLUSTER1_NAME="${CLUSTER1_NAME:-kind-west}"
CLUSTER2_NAME="${CLUSTER2_NAME:-kind-east}"
CLUSTER1_CIDR="${CLUSTER1_CIDR:-10.100.0.0/16}"
CLUSTER2_CIDR="${CLUSTER2_CIDR:-10.101.0.0/16}"
UDN_NAME="${UDN_NAME:-blue}"
NAMESPACE="${NAMESPACE:-blue-ns}"
JOIN_SUBNET="${JOIN_SUBNET:-100.65.0.0/16}"
HOST_SUBNET="${HOST_SUBNET:-24}"
WORK_DIR="${WORK_DIR:-$(pwd)}"
# UDN_TYPE: "cluster" for ClusterUserDefinedNetwork, "namespace" for UserDefinedNetwork
# Both create PRIMARY networks with VRF and management port infrastructure
UDN_TYPE="${UDN_TYPE:-cluster}"

KUBECONFIG1="$WORK_DIR/kubeconfig-$(echo $CLUSTER1_NAME | sed 's/kind-//')"
KUBECONFIG2="$WORK_DIR/kubeconfig-$(echo $CLUSTER2_NAME | sed 's/kind-//')"

echo "=========================================="
echo "Creating UDN Resources"
echo "=========================================="
echo "UDN Type: $UDN_TYPE"
echo "UDN Name: $UDN_NAME"
echo "Namespace: $NAMESPACE"
echo "Cluster 1 CIDR: $CLUSTER1_CIDR"
echo "Cluster 2 CIDR: $CLUSTER2_CIDR"
echo "Join Subnet: $JOIN_SUBNET"
echo ""

# Check if kubeconfigs exist
if [ ! -f "$KUBECONFIG1" ] || [ ! -f "$KUBECONFIG2" ]; then
    echo "ERROR: Kubeconfig files not found. Please run 1-create-ic-clusters.sh first"
    exit 1
fi

if [ "$UDN_TYPE" = "cluster" ]; then
    echo "Step 1: Creating ClusterUserDefinedNetwork in cluster 1..."
    cat <<EOF | KUBECONFIG=$KUBECONFIG1 kubectl apply -f -
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: $UDN_NAME
spec:
  namespaceSelector:
    matchLabels:
      udn: $UDN_NAME
  network:
    topology: Layer3
    layer3:
      role: Primary
      subnets:
        - cidr: $CLUSTER1_CIDR
          hostSubnet: $HOST_SUBNET
      joinSubnets:
        - $JOIN_SUBNET
EOF

    echo ""
    echo "Step 2: Creating ClusterUserDefinedNetwork in cluster 2..."
    cat <<EOF | KUBECONFIG=$KUBECONFIG2 kubectl apply -f -
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: $UDN_NAME
spec:
  namespaceSelector:
    matchLabels:
      udn: $UDN_NAME
  network:
    topology: Layer3
    layer3:
      role: Primary
      subnets:
        - cidr: $CLUSTER2_CIDR
          hostSubnet: $HOST_SUBNET
      joinSubnets:
        - $JOIN_SUBNET
EOF

    echo ""
    echo "Step 3: Waiting for CUDN to be ready in cluster 1..."
    KUBECONFIG=$KUBECONFIG1 kubectl wait --for=condition=NetworkReady clusteruserdefinednetwork/$UDN_NAME --timeout=60s || true

    echo ""
    echo "Step 4: Waiting for CUDN to be ready in cluster 2..."
    KUBECONFIG=$KUBECONFIG2 kubectl wait --for=condition=NetworkReady clusteruserdefinednetwork/$UDN_NAME --timeout=60s || true

    echo ""
    echo "Step 5: Creating namespace in cluster 1 (with primary UDN label)..."
    cat <<EOF | KUBECONFIG=$KUBECONFIG1 kubectl apply -f -
apiVersion: v1
kind: Namespace
metadata:
  name: $NAMESPACE
  labels:
    udn: $UDN_NAME
    k8s.ovn.org/primary-user-defined-network: $UDN_NAME
EOF

    echo ""
    echo "Step 6: Creating namespace in cluster 2 (with primary UDN label)..."
    cat <<EOF | KUBECONFIG=$KUBECONFIG2 kubectl apply -f -
apiVersion: v1
kind: Namespace
metadata:
  name: $NAMESPACE
  labels:
    udn: $UDN_NAME
    k8s.ovn.org/primary-user-defined-network: $UDN_NAME
EOF

else
    echo "Step 1: Creating namespace in cluster 1 (with primary UDN label)..."
    cat <<EOF | KUBECONFIG=$KUBECONFIG1 kubectl apply -f -
apiVersion: v1
kind: Namespace
metadata:
  name: $NAMESPACE
  labels:
    k8s.ovn.org/primary-user-defined-network: $UDN_NAME
EOF

    echo ""
    echo "Step 2: Creating namespace in cluster 2 (with primary UDN label)..."
    cat <<EOF | KUBECONFIG=$KUBECONFIG2 kubectl apply -f -
apiVersion: v1
kind: Namespace
metadata:
  name: $NAMESPACE
  labels:
    k8s.ovn.org/primary-user-defined-network: $UDN_NAME
EOF

    echo ""
    echo "Step 3: Creating UserDefinedNetwork in cluster 1 namespace..."
    cat <<EOF | KUBECONFIG=$KUBECONFIG1 kubectl apply -f -
apiVersion: k8s.ovn.org/v1
kind: UserDefinedNetwork
metadata:
  name: $UDN_NAME
  namespace: $NAMESPACE
spec:
  topology: Layer3
  layer3:
    role: Primary
    subnets:
      - cidr: $CLUSTER1_CIDR
        hostSubnet: $HOST_SUBNET
    joinSubnets:
      - $JOIN_SUBNET
EOF

    echo ""
    echo "Step 4: Creating UserDefinedNetwork in cluster 2 namespace..."
    cat <<EOF | KUBECONFIG=$KUBECONFIG2 kubectl apply -f -
apiVersion: k8s.ovn.org/v1
kind: UserDefinedNetwork
metadata:
  name: $UDN_NAME
  namespace: $NAMESPACE
spec:
  topology: Layer3
  layer3:
    role: Primary
    subnets:
      - cidr: $CLUSTER2_CIDR
        hostSubnet: $HOST_SUBNET
    joinSubnets:
      - $JOIN_SUBNET
EOF

    echo ""
    echo "Step 5: Waiting for UDN to be ready in cluster 1..."
    KUBECONFIG=$KUBECONFIG1 kubectl wait --for=condition=NetworkReady userdefinednetwork/$UDN_NAME -n $NAMESPACE --timeout=60s || true

    echo ""
    echo "Step 6: Waiting for UDN to be ready in cluster 2..."
    KUBECONFIG=$KUBECONFIG2 kubectl wait --for=condition=NetworkReady userdefinednetwork/$UDN_NAME -n $NAMESPACE --timeout=60s || true
fi

echo ""
echo "Step 7: Deploying test pod in cluster 1..."
# Get first worker node name
WORKER1=$(KUBECONFIG=$KUBECONFIG1 kubectl get nodes -l node-role.kubernetes.io/control-plane!= -o jsonpath='{.items[0].metadata.name}')
echo "  Using node: $WORKER1"

# Primary UDN - no network annotation needed
cat <<EOF | KUBECONFIG=$KUBECONFIG1 kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: test-pod-$(echo $CLUSTER1_NAME | sed 's/kind-//')
  namespace: $NAMESPACE
spec:
  containers:
  - name: test
    image: registry.k8s.io/e2e-test-images/agnhost:2.43
    command: ["sleep", "infinity"]
  nodeSelector:
    kubernetes.io/hostname: $WORKER1
EOF

echo ""
echo "Step 8: Deploying test pod in cluster 2..."
# Get first worker node name
WORKER2=$(KUBECONFIG=$KUBECONFIG2 kubectl get nodes -l node-role.kubernetes.io/control-plane!= -o jsonpath='{.items[0].metadata.name}')
echo "  Using node: $WORKER2"

# Primary UDN - no network annotation needed
cat <<EOF | KUBECONFIG=$KUBECONFIG2 kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: test-pod-$(echo $CLUSTER2_NAME | sed 's/kind-//')
  namespace: $NAMESPACE
spec:
  containers:
  - name: test
    image: registry.k8s.io/e2e-test-images/agnhost:2.43
    command: ["sleep", "infinity"]
  nodeSelector:
    kubernetes.io/hostname: $WORKER2
EOF

echo ""
echo "Step 9: Waiting for pods to be ready..."
KUBECONFIG=$KUBECONFIG1 kubectl wait --for=condition=Ready pod/test-pod-$(echo $CLUSTER1_NAME | sed 's/kind-//') -n $NAMESPACE --timeout=120s
KUBECONFIG=$KUBECONFIG2 kubectl wait --for=condition=Ready pod/test-pod-$(echo $CLUSTER2_NAME | sed 's/kind-//') -n $NAMESPACE --timeout=120s

# Both CUDN and UDN (Primary) use ovn-udn1 interface
IFACE="ovn-udn1"

echo ""
echo "Step 10: Verifying UDN interfaces in pods..."
echo "Cluster 1 pod network interfaces:"
KUBECONFIG=$KUBECONFIG1 kubectl exec -n $NAMESPACE test-pod-$(echo $CLUSTER1_NAME | sed 's/kind-//') -- ip addr show $IFACE | grep "inet " || echo "WARNING: Interface $IFACE not found"

echo ""
echo "Cluster 2 pod network interfaces:"
KUBECONFIG=$KUBECONFIG2 kubectl exec -n $NAMESPACE test-pod-$(echo $CLUSTER2_NAME | sed 's/kind-//') -- ip addr show $IFACE | grep "inet " || echo "WARNING: Interface $IFACE not found"

echo ""
echo "=========================================="
echo "UDN resources created successfully!"
echo "=========================================="
echo "Gateway nodes:"
echo "  Cluster 1: $WORKER1"
echo "  Cluster 2: $WORKER2"
echo ""
echo "Next step: Run 3-configure-connectivity.sh"
