#!/bin/bash

set -e

# Configuration
CLUSTER1_NAME="${CLUSTER1_NAME:-kind-west}"
CLUSTER2_NAME="${CLUSTER2_NAME:-kind-east}"
NUM_WORKERS="${NUM_WORKERS:-2}"
OVN_IMAGE="${OVN_IMAGE:-local}"
KIND_SCRIPT="${KIND_SCRIPT:-../contrib/kind.sh}"
WORK_DIR="${WORK_DIR:-$(pwd)}"

echo "=========================================="
echo "Creating OVN Interconnect Clusters"
echo "=========================================="
echo "Cluster 1: $CLUSTER1_NAME"
echo "Cluster 2: $CLUSTER2_NAME"
echo "Workers per cluster: $NUM_WORKERS"
echo "Working directory: $WORK_DIR"
echo ""

# Check if KIND script exists
if [ ! -f "$KIND_SCRIPT" ]; then
    echo "ERROR: Kind script not found at $KIND_SCRIPT"
    echo "Please set KIND_SCRIPT environment variable to the correct path"
    exit 1
fi

echo "Step 1: Creating cluster $CLUSTER1_NAME..."
cd $(dirname $KIND_SCRIPT)
KIND_CLUSTER_NAME="$CLUSTER1_NAME" KIND_NUM_WORKER=$NUM_WORKERS OVN_IMAGE="$OVN_IMAGE" \
    ./$(basename $KIND_SCRIPT) -wk $NUM_WORKERS -ic -mne -nse

echo ""
echo "Step 2: Creating cluster $CLUSTER2_NAME..."
KIND_CLUSTER_NAME="$CLUSTER2_NAME" KIND_NUM_WORKER=$NUM_WORKERS OVN_IMAGE="$OVN_IMAGE" \
    ./$(basename $KIND_SCRIPT) -wk $NUM_WORKERS -ic -mne -nse

echo ""
echo "Step 3: Copying kubeconfigs to working directory..."
cd "$WORK_DIR"

# Export kubeconfigs
kind export kubeconfig --name $CLUSTER1_NAME --kubeconfig kubeconfig-$(echo $CLUSTER1_NAME | sed 's/kind-//')
kind export kubeconfig --name $CLUSTER2_NAME --kubeconfig kubeconfig-$(echo $CLUSTER2_NAME | sed 's/kind-//')

KUBECONFIG1="$WORK_DIR/kubeconfig-$(echo $CLUSTER1_NAME | sed 's/kind-//')"
KUBECONFIG2="$WORK_DIR/kubeconfig-$(echo $CLUSTER2_NAME | sed 's/kind-//')"

echo ""
echo "Step 4: Verifying clusters..."
echo "Cluster 1 nodes:"
KUBECONFIG=$KUBECONFIG1 kubectl get nodes

echo ""
echo "Cluster 2 nodes:"
KUBECONFIG=$KUBECONFIG2 kubectl get nodes

echo ""
echo "Step 5: Verifying OVN-IC components..."
echo "Cluster 1 OVN pods:"
KUBECONFIG=$KUBECONFIG1 kubectl get pods -n ovn-kubernetes -l app=ovnkube-control-plane

echo ""
echo "Cluster 2 OVN pods:"
KUBECONFIG=$KUBECONFIG2 kubectl get pods -n ovn-kubernetes -l app=ovnkube-control-plane

echo ""
echo "=========================================="
echo "Cluster creation completed successfully!"
echo "=========================================="
echo "Cluster 1 kubeconfig: $KUBECONFIG1"
echo "Cluster 2 kubeconfig: $KUBECONFIG2"
echo ""
echo "To use these clusters:"
echo "  export KUBECONFIG=$KUBECONFIG1  # for cluster 1"
echo "  export KUBECONFIG=$KUBECONFIG2  # for cluster 2"
