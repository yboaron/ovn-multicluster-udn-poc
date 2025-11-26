#!/bin/bash

set -e

# Configuration
CLUSTER1_NAME="${CLUSTER1_NAME:-kind-west}"
CLUSTER2_NAME="${CLUSTER2_NAME:-kind-east}"
CLUSTER1_CIDR="${CLUSTER1_CIDR:-10.100.0.0/16}"
CLUSTER2_CIDR="${CLUSTER2_CIDR:-10.101.0.0/16}"
UDN_NAME="${UDN_NAME:-blue}"
NAMESPACE="${NAMESPACE:-blue-ns}"
UDN_TYPE="${UDN_TYPE:-cluster}"  # "cluster" or "namespace" - both create Primary networks
VNI="${VNI:-100}"
VXLAN_PORT="${VXLAN_PORT:-4800}"
TUNNEL_NET="${TUNNEL_NET:-10.255.1}"
WORK_DIR="${WORK_DIR:-$(pwd)}"

KUBECONFIG1="$WORK_DIR/kubeconfig-$(echo $CLUSTER1_NAME | sed 's/kind-//')"
KUBECONFIG2="$WORK_DIR/kubeconfig-$(echo $CLUSTER2_NAME | sed 's/kind-//')"

echo "=========================================="
echo "Configuring Inter-Cluster Connectivity"
echo "=========================================="
echo "UDN Name: $UDN_NAME"
echo "Cluster 1 CIDR: $CLUSTER1_CIDR"
echo "Cluster 2 CIDR: $CLUSTER2_CIDR"
echo "VNI: $VNI"
echo "VXLAN Port: $VXLAN_PORT"
echo ""

# Get gateway nodes (first worker from each cluster)
WORKER1=$(KUBECONFIG=$KUBECONFIG1 kubectl get nodes -l node-role.kubernetes.io/control-plane!= -o jsonpath='{.items[0].metadata.name}')
WORKER2=$(KUBECONFIG=$KUBECONFIG2 kubectl get nodes -l node-role.kubernetes.io/control-plane!= -o jsonpath='{.items[0].metadata.name}')

echo "Gateway Nodes:"
echo "  Cluster 1: $WORKER1"
echo "  Cluster 2: $WORKER2"
echo ""

# Get ovnkube-node pods
POD1=$(KUBECONFIG=$KUBECONFIG1 kubectl get pod -n ovn-kubernetes -l app=ovnkube-node --field-selector spec.nodeName=$WORKER1 -o jsonpath='{.items[0].metadata.name}')
POD2=$(KUBECONFIG=$KUBECONFIG2 kubectl get pod -n ovn-kubernetes -l app=ovnkube-node --field-selector spec.nodeName=$WORKER2 -o jsonpath='{.items[0].metadata.name}')

echo "OVN Pods:"
echo "  Cluster 1: $POD1"
echo "  Cluster 2: $POD2"
echo ""

# Get gateway node IPs from the 'kind' Docker network
GW1_IP=$(docker inspect ${CLUSTER1_NAME}-worker -f '{{.NetworkSettings.Networks.kind.IPAddress}}')
GW2_IP=$(docker inspect ${CLUSTER2_NAME}-worker -f '{{.NetworkSettings.Networks.kind.IPAddress}}')

echo "Gateway IPs (for VXLAN):"
echo "  Cluster 1: $GW1_IP"
echo "  Cluster 2: $GW2_IP"
echo ""

# Configure Cluster 1
echo "=========================================="
echo "Configuring Cluster 1 ($CLUSTER1_NAME)"
echo "=========================================="

echo "Step 1.1: Creating VXLAN tunnel on cluster 1..."
# Note: We need VRF name, so this step must come after Step 1.2 in actual execution
# For now, we'll do VXLAN setup after finding VRF

echo ""
echo "Step 1.2: Finding management port and VRF on cluster 1..."
# Find management port with IP in UDN CIDR (works for both CUDN and UDN)
CIDR_PREFIX=$(echo $CLUSTER1_CIDR | cut -d'.' -f1-2)  # e.g., "10.100"

MP_INFO=$(KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- \
  bash -c "ip addr show | grep -B2 'inet ${CIDR_PREFIX}' | grep 'ovn-k8s-mp' | grep -v 'ovn-k8s-mp0' | head -1")

MP_IF=$(echo "$MP_INFO" | awk '{print $2}' | tr -d ':')

# Get VRF name from management port
VRF_NAME=$(KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- \
  bash -c "ip link show $MP_IF | grep 'master' | sed 's/.*master \([^ ]*\).*/\1/'")

MP_IP=$(KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- \
  bash -c "ip addr show $MP_IF | grep 'inet ' | awk '{print \$2}' | cut -d'/' -f1")

GW_IP=$(echo "$MP_IP" | sed 's/\.[0-9]*$/\.1/')

echo "  Management Port: $MP_IF"
echo "  VRF: $VRF_NAME"
echo "  Management Port IP: $MP_IP"
echo "  OVN Gateway IP: $GW_IP"

echo ""
echo "Step 1.1b: Creating VXLAN tunnel on cluster 1..."
KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- bash -c "
  # Create VXLAN interface
  ip link add vxlan-${UDN_NAME} type vxlan id $VNI dstport $VXLAN_PORT dev breth0 nolearning || echo 'VXLAN interface already exists'

  # Add VXLAN to VRF
  ip link set vxlan-${UDN_NAME} master $VRF_NAME || true
  ip link set vxlan-${UDN_NAME} up

  # Configure tunnel endpoint IP
  ip addr add ${TUNNEL_NET}.1/30 dev vxlan-${UDN_NAME} || echo 'IP already assigned'

  # Set rp_filter to loose mode
  echo 2 > /proc/sys/net/ipv4/conf/vxlan-${UDN_NAME}/rp_filter

  # Add FDB entry for remote gateway
  bridge fdb append 00:00:00:00:00:00 dev vxlan-${UDN_NAME} dst $GW2_IP

  echo 'VXLAN configured on cluster 1'
"

echo ""
echo "Step 1.3: Configuring VRF routing on cluster 1..."
KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- bash -c "
  # Add route to remote cluster via VXLAN (table 100)
  ip route add $CLUSTER2_CIDR via ${TUNNEL_NET}.2 dev vxlan-${UDN_NAME} table 100 || echo 'Route already exists'

  # Add route from remote cluster to local OVN (table 150)
  ip route add $CLUSTER1_CIDR via $GW_IP dev $MP_IF table 150 || echo 'Route already exists'

  # Add IP rules for policy-based routing
  ip rule add from $CLUSTER1_CIDR to $CLUSTER2_CIDR lookup 100 prio 500 || echo 'Rule already exists'
  ip rule add from $CLUSTER2_CIDR to $CLUSTER1_CIDR lookup 150 prio 501 || echo 'Rule already exists'

  # Add route to local UDN CIDR via OVN gateway (for inbound traffic)
  ip route add $CLUSTER1_CIDR via $GW_IP dev $MP_IF vrf $VRF_NAME || echo 'Route already exists'

  echo 'VRF routing configured on cluster 1'
"

echo ""
echo "Step 1.4: Configuring OVN routing on cluster 1..."
# Router name differs between CUDN and UDN:
# - CUDN: cluster_udn_${UDN_NAME}_ovn_cluster_router
# - UDN:  ${UDN_NAME}.ns_${UDN_NAME}_ovn_cluster_router
if [ "$UDN_TYPE" = "cluster" ]; then
  CLUSTER_ROUTER=$(KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- \
    ovn-nbctl lr-list | grep "cluster_udn_${UDN_NAME}_ovn_cluster_router" | awk '{print $2}' | tr -d '()')
else
  CLUSTER_ROUTER=$(KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- \
    ovn-nbctl lr-list | grep "${UDN_NAME}\.ns_${UDN_NAME}_ovn_cluster_router" | awk '{print $2}' | tr -d '()')
fi

echo "  Cluster Router: $CLUSTER_ROUTER"

KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- bash -c "
  # Add static route to remote cluster
  ovn-nbctl --may-exist lr-route-add $CLUSTER_ROUTER $CLUSTER2_CIDR $MP_IP

  # Add router policy to reroute traffic to remote cluster (CRITICAL: priority 1000)
  ovn-nbctl --may-exist lr-policy-add $CLUSTER_ROUTER 1000 'ip4.dst == $CLUSTER2_CIDR' reroute $MP_IP

  echo 'OVN routing configured on cluster 1'
"

echo ""
echo "Step 1.4b: Adding route to remote cluster in VRF on cluster 1..."
KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- bash -c "
  # Add route to remote cluster in VRF routing table
  ip route add $CLUSTER2_CIDR via ${TUNNEL_NET}.2 dev vxlan-${UDN_NAME} vrf $VRF_NAME || echo 'Route already exists'

  # Add IP rules for VXLAN tunnel traffic
  ip rule add from $CLUSTER1_CIDR to ${TUNNEL_NET}.0/30 lookup 100 prio 502 || echo 'Rule already exists'
  ip rule add from ${TUNNEL_NET}.0/30 to $CLUSTER1_CIDR lookup 150 prio 503 || echo 'Rule already exists'

  echo 'VRF route and IP rules configured on cluster 1'
"

echo ""
echo "Step 1.5: Configuring SNAT exemptions on cluster 1..."
# Network label differs between CUDN and UDN
# CUDN: cluster_udn_{udn_name}
# UDN:  {namespace}_{udn_name}
if [ "$UDN_TYPE" = "cluster" ]; then
  NETWORK_LABEL="cluster_udn_${UDN_NAME}"
else
  NETWORK_LABEL="${NAMESPACE}_${UDN_NAME}"
fi

KUBECONFIG=$KUBECONFIG1 kubectl exec -n ovn-kubernetes "$POD1" -c ovnkube-controller -- bash -c "
  # Create Address_Set for remote cluster CIDR (remove old one if exists)
  ovn-nbctl destroy Address_Set ${UDN_NAME}_remote_cluster_cidr 2>/dev/null || true
  ADDR_SET_UUID=\$(ovn-nbctl create Address_Set name=${UDN_NAME}_remote_cluster_cidr addresses='$CLUSTER2_CIDR')

  echo \"Created Address_Set with UUID: \$ADDR_SET_UUID\"

  # Add exemptions to all SNAT rules for this UDN
  for SNAT_UUID in \$(ovn-nbctl --bare --columns=_uuid find NAT type=snat external_ids:k8s.ovn.org/network=${NETWORK_LABEL}); do
    echo \"Setting exemption on SNAT rule: \$SNAT_UUID\"
    ovn-nbctl set NAT \"\$SNAT_UUID\" exempted_ext_ips=\"\$ADDR_SET_UUID\"
  done

  echo 'SNAT exemptions configured on cluster 1'
"

# Configure Cluster 2
echo ""
echo "=========================================="
echo "Configuring Cluster 2 ($CLUSTER2_NAME)"
echo "=========================================="

echo "Step 2.1: Finding management port and VRF on cluster 2..."
# Find management port with IP in UDN CIDR (works for both CUDN and UDN)
CIDR_PREFIX=$(echo $CLUSTER2_CIDR | cut -d'.' -f1-2)  # e.g., "10.101"

MP_INFO=$(KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- \
  bash -c "ip addr show | grep -B2 'inet ${CIDR_PREFIX}' | grep 'ovn-k8s-mp' | grep -v 'ovn-k8s-mp0' | head -1")

MP_IF=$(echo "$MP_INFO" | awk '{print $2}' | tr -d ':')

# Get VRF name from management port
VRF_NAME=$(KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- \
  bash -c "ip link show $MP_IF | grep 'master' | sed 's/.*master \([^ ]*\).*/\1/'")

MP_IP=$(KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- \
  bash -c "ip addr show $MP_IF | grep 'inet ' | awk '{print \$2}' | cut -d'/' -f1")

GW_IP=$(echo "$MP_IP" | sed 's/\.[0-9]*$/\.1/')

echo "  Management Port: $MP_IF"
echo "  VRF: $VRF_NAME"
echo "  Management Port IP: $MP_IP"
echo "  OVN Gateway IP: $GW_IP"

echo ""
echo "Step 2.1b: Creating VXLAN tunnel on cluster 2..."
KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- bash -c "
  # Create VXLAN interface
  ip link add vxlan-${UDN_NAME} type vxlan id $VNI dstport $VXLAN_PORT dev breth0 nolearning || echo 'VXLAN interface already exists'

  # Add VXLAN to VRF
  ip link set vxlan-${UDN_NAME} master $VRF_NAME || true
  ip link set vxlan-${UDN_NAME} up

  # Configure tunnel endpoint IP
  ip addr add ${TUNNEL_NET}.2/30 dev vxlan-${UDN_NAME} || echo 'IP already assigned'

  # Set rp_filter to loose mode
  echo 2 > /proc/sys/net/ipv4/conf/vxlan-${UDN_NAME}/rp_filter

  # Add FDB entry for remote gateway
  bridge fdb append 00:00:00:00:00:00 dev vxlan-${UDN_NAME} dst $GW1_IP

  echo 'VXLAN configured on cluster 2'
"

echo ""
echo "Step 2.3: Configuring VRF routing on cluster 2..."
KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- bash -c "
  # Add route to remote cluster via VXLAN (table 100)
  ip route add $CLUSTER1_CIDR via ${TUNNEL_NET}.1 dev vxlan-${UDN_NAME} table 100 || echo 'Route already exists'

  # Add route from remote cluster to local OVN (table 150)
  ip route add $CLUSTER2_CIDR via $GW_IP dev $MP_IF table 150 || echo 'Route already exists'

  # Add IP rules for policy-based routing
  ip rule add from $CLUSTER2_CIDR to $CLUSTER1_CIDR lookup 100 prio 500 || echo 'Rule already exists'
  ip rule add from $CLUSTER1_CIDR to $CLUSTER2_CIDR lookup 150 prio 501 || echo 'Rule already exists'

  # Add route to local UDN CIDR via OVN gateway (for inbound traffic)
  ip route add $CLUSTER2_CIDR via $GW_IP dev $MP_IF vrf $VRF_NAME || echo 'Route already exists'

  echo 'VRF routing configured on cluster 2'
"

echo ""
echo "Step 2.4: Configuring OVN routing on cluster 2..."
# Router name differs between CUDN and UDN
if [ "$UDN_TYPE" = "cluster" ]; then
  CLUSTER_ROUTER=$(KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- \
    ovn-nbctl lr-list | grep "cluster_udn_${UDN_NAME}_ovn_cluster_router" | awk '{print $2}' | tr -d '()')
else
  CLUSTER_ROUTER=$(KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- \
    ovn-nbctl lr-list | grep "${UDN_NAME}\.ns_${UDN_NAME}_ovn_cluster_router" | awk '{print $2}' | tr -d '()')
fi

echo "  Cluster Router: $CLUSTER_ROUTER"

KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- bash -c "
  # Add static route to remote cluster
  ovn-nbctl --may-exist lr-route-add $CLUSTER_ROUTER $CLUSTER1_CIDR $MP_IP

  # Add router policy to reroute traffic to remote cluster (CRITICAL: priority 1000)
  ovn-nbctl --may-exist lr-policy-add $CLUSTER_ROUTER 1000 'ip4.dst == $CLUSTER1_CIDR' reroute $MP_IP

  echo 'OVN routing configured on cluster 2'
"

echo ""
echo "Step 2.4b: Adding route to remote cluster in VRF on cluster 2..."
KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- bash -c "
  # Add route to remote cluster in VRF routing table
  ip route add $CLUSTER1_CIDR via ${TUNNEL_NET}.1 dev vxlan-${UDN_NAME} vrf $VRF_NAME || echo 'Route already exists'

  # Add IP rules for VXLAN tunnel traffic
  ip rule add from $CLUSTER2_CIDR to ${TUNNEL_NET}.0/30 lookup 100 prio 502 || echo 'Rule already exists'
  ip rule add from ${TUNNEL_NET}.0/30 to $CLUSTER2_CIDR lookup 150 prio 503 || echo 'Rule already exists'

  echo 'VRF route and IP rules configured on cluster 2'
"

echo ""
echo "Step 2.5: Configuring SNAT exemptions on cluster 2..."
# Network label differs between CUDN and UDN
# CUDN: cluster_udn_{udn_name}
# UDN:  {namespace}_{udn_name}
if [ "$UDN_TYPE" = "cluster" ]; then
  NETWORK_LABEL="cluster_udn_${UDN_NAME}"
else
  NETWORK_LABEL="${NAMESPACE}_${UDN_NAME}"
fi

KUBECONFIG=$KUBECONFIG2 kubectl exec -n ovn-kubernetes "$POD2" -c ovnkube-controller -- bash -c "
  # Create Address_Set for remote cluster CIDR (remove old one if exists)
  ovn-nbctl destroy Address_Set ${UDN_NAME}_remote_cluster_cidr 2>/dev/null || true
  ADDR_SET_UUID=\$(ovn-nbctl create Address_Set name=${UDN_NAME}_remote_cluster_cidr addresses='$CLUSTER1_CIDR')

  echo \"Created Address_Set with UUID: \$ADDR_SET_UUID\"

  # Add exemptions to all SNAT rules for this UDN
  for SNAT_UUID in \$(ovn-nbctl --bare --columns=_uuid find NAT type=snat external_ids:k8s.ovn.org/network=${NETWORK_LABEL}); do
    echo \"Setting exemption on SNAT rule: \$SNAT_UUID\"
    ovn-nbctl set NAT \"\$SNAT_UUID\" exempted_ext_ips=\"\$ADDR_SET_UUID\"
  done

  echo 'SNAT exemptions configured on cluster 2'
"

echo ""
echo "=========================================="
echo "Configuration Summary"
echo "=========================================="
echo "Cluster 1:"
echo "  Gateway: $WORKER1 ($GW1_IP)"
echo "  Tunnel IP: ${TUNNEL_NET}.1"
echo "  CIDR: $CLUSTER1_CIDR"
echo ""
echo "Cluster 2:"
echo "  Gateway: $WORKER2 ($GW2_IP)"
echo "  Tunnel IP: ${TUNNEL_NET}.2"
echo "  CIDR: $CLUSTER2_CIDR"
echo ""
echo "Configuration completed successfully!"
echo "Next step: Run 4-test-connectivity.sh"
