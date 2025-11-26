#!/bin/bash

# Configuration
CLUSTER1_NAME="${CLUSTER1_NAME:-kind-west}"
CLUSTER2_NAME="${CLUSTER2_NAME:-kind-east}"
NAMESPACE="${NAMESPACE:-blue-ns}"
WORK_DIR="${WORK_DIR:-$(pwd)}"
UDN_TYPE="${UDN_TYPE:-cluster}"  # "cluster" or "namespace" - both create Primary networks

KUBECONFIG1="$WORK_DIR/kubeconfig-$(echo $CLUSTER1_NAME | sed 's/kind-//')"
KUBECONFIG2="$WORK_DIR/kubeconfig-$(echo $CLUSTER2_NAME | sed 's/kind-//')"

echo "=========================================="
echo "Testing Inter-Cluster Connectivity"
echo "=========================================="
echo "UDN Type: $UDN_TYPE"
echo ""

# Check if kubeconfig files exist
if [ ! -f "$KUBECONFIG1" ]; then
    echo "ERROR: Kubeconfig not found: $KUBECONFIG1"
    echo "Please run ./1-create-ic-clusters.sh first"
    return 1 2>/dev/null || exit 1
fi

if [ ! -f "$KUBECONFIG2" ]; then
    echo "ERROR: Kubeconfig not found: $KUBECONFIG2"
    echo "Please run ./1-create-ic-clusters.sh first"
    return 1 2>/dev/null || exit 1
fi

# Get pod names
POD1="test-pod-$(echo $CLUSTER1_NAME | sed 's/kind-//')"
POD2="test-pod-$(echo $CLUSTER2_NAME | sed 's/kind-//')"

# Check if pods exist
echo "Checking if pods exist..."
if ! KUBECONFIG=$KUBECONFIG1 kubectl get pod -n $NAMESPACE $POD1 &>/dev/null; then
    echo "ERROR: Pod $POD1 not found in namespace $NAMESPACE (cluster 1)"
    echo "Please run ./2-create-udn-resources.sh first"
    return 1 2>/dev/null || exit 1
fi

if ! KUBECONFIG=$KUBECONFIG2 kubectl get pod -n $NAMESPACE $POD2 &>/dev/null; then
    echo "ERROR: Pod $POD2 not found in namespace $NAMESPACE (cluster 2)"
    echo "Please run ./2-create-udn-resources.sh first"
    return 1 2>/dev/null || exit 1
fi

# Both CUDN and UDN (Primary) use ovn-udn1 interface
IFACE="ovn-udn1"

# Get UDN IPs
echo "Step 1: Getting pod UDN IP addresses (interface: $IFACE)..."
IP1=$(KUBECONFIG=$KUBECONFIG1 kubectl exec -n $NAMESPACE $POD1 -- ip addr show $IFACE 2>/dev/null | grep "inet " | awk '{print $2}' | cut -d'/' -f1)
IP2=$(KUBECONFIG=$KUBECONFIG2 kubectl exec -n $NAMESPACE $POD2 -- ip addr show $IFACE 2>/dev/null | grep "inet " | awk '{print $2}' | cut -d'/' -f1)

if [ -z "$IP1" ] || [ -z "$IP2" ]; then
    echo "ERROR: Could not get UDN IP addresses"
    echo "  Cluster 1 pod ($POD1): $IP1"
    echo "  Cluster 2 pod ($POD2): $IP2"
    echo ""
    echo "Troubleshooting:"
    echo "  - All Primary UDNs use interface: ovn-udn1"
    echo "  - Check pod interfaces: kubectl exec -n $NAMESPACE $POD1 -- ip addr"
    echo "  - Verify UDN is ready: kubectl get userdefinednetwork -A"
    return 1 2>/dev/null || exit 1
fi

echo "  Cluster 1 pod ($POD1): $IP1"
echo "  Cluster 2 pod ($POD2): $IP2"
echo ""

# Test connectivity from cluster 1 to cluster 2
echo "=========================================="
echo "Test 1: Ping from Cluster 1 to Cluster 2"
echo "=========================================="
echo "Command: kubectl exec -n $NAMESPACE $POD1 -- ping -c 5 $IP2"
echo ""

TEST_FAILED=0

if KUBECONFIG=$KUBECONFIG1 kubectl exec -n $NAMESPACE $POD1 -- ping -c 5 -W 3 $IP2; then
    echo ""
    echo "✓ SUCCESS: Cluster 1 → Cluster 2 connectivity working!"
else
    echo ""
    echo "✗ FAILED: Cluster 1 → Cluster 2 connectivity failed"
    TEST_FAILED=1
fi

echo ""
echo "=========================================="
echo "Test 2: Ping from Cluster 2 to Cluster 1"
echo "=========================================="
echo "Command: kubectl exec -n $NAMESPACE $POD2 -- ping -c 5 $IP1"
echo ""

if KUBECONFIG=$KUBECONFIG2 kubectl exec -n $NAMESPACE $POD2 -- ping -c 5 -W 3 $IP1; then
    echo ""
    echo "✓ SUCCESS: Cluster 2 → Cluster 1 connectivity working!"
else
    echo ""
    echo "✗ FAILED: Cluster 2 → Cluster 1 connectivity failed"
    TEST_FAILED=1
fi

echo ""
echo "=========================================="
echo "Test 3: HTTP connectivity test"
echo "=========================================="
echo "Starting HTTP server on cluster 2 pod..."

# Start a simple HTTP server in background
KUBECONFIG=$KUBECONFIG2 kubectl exec -n $NAMESPACE $POD2 -- bash -c "nohup agnhost netexec --http-port=8080 > /dev/null 2>&1 &" || true
sleep 2

echo "Testing HTTP request from cluster 1 to cluster 2..."
if KUBECONFIG=$KUBECONFIG1 kubectl exec -n $NAMESPACE $POD1 -- wget -q -O- http://$IP2:8080/hostname --timeout=5; then
    echo ""
    echo "✓ SUCCESS: HTTP connectivity working!"
else
    echo ""
    echo "✗ FAILED: HTTP connectivity failed"
fi

echo ""
echo "=========================================="
echo "Connectivity Test Summary"
echo "=========================================="

if [ $TEST_FAILED -eq 0 ]; then
    echo "✓ Cluster 1 → Cluster 2: PASS"
    echo "✓ Cluster 2 → Cluster 1: PASS"
    echo "✓ Bidirectional connectivity: WORKING"
    echo ""
    echo "All connectivity tests passed successfully!"
    exit 0
else
    echo "✗ Some connectivity tests FAILED"
    echo ""
    echo "Troubleshooting:"
    echo "  1. Check if connectivity script was run: ./3-configure-connectivity.sh"
    echo "  2. Verify VXLAN tunnel: kubectl exec -n ovn-kubernetes <pod> -- ping 10.255.1.2"
    echo "  3. Check OVN router policies: ovn-nbctl lr-policy-list cluster_udn_blue_ovn_cluster_router"
    echo "  4. See OVN-IC-UDN-MULTICLUSTER.md for detailed troubleshooting"
    return 1 2>/dev/null || exit 1
fi
