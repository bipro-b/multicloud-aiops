# AKS: Azure CNI Overlay + Cilium dataplane, workload identity, cluster autoscaler,
# and an optional Spot user pool (scales to zero).

resource "azurerm_resource_group" "this" {
  name     = "${var.name}-rg"
  location = var.location
  tags     = var.tags
}

resource "azurerm_kubernetes_cluster" "this" {
  name                = var.name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  dns_prefix          = var.name
  kubernetes_version  = var.kubernetes_version # null = AKS default
  sku_tier            = "Free"

  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  oidc_issuer_enabled               = true
  workload_identity_enabled         = true
  role_based_access_control_enabled = true

  api_server_access_profile {
    authorized_ip_ranges = var.api_allowed_cidrs
  }

  default_node_pool {
    name                        = "system"
    vm_size                     = var.vm_size
    auto_scaling_enabled        = true
    min_count                   = var.node_min
    max_count                   = var.node_max
    os_disk_size_gb             = 64
    temporary_name_for_rotation = "systemtmp"

    upgrade_settings {
      max_surge = "33%"
    }
  }

  identity {
    type = "SystemAssigned"
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    load_balancer_sku   = "standard"
    pod_cidr            = "10.244.0.0/16"
  }

  auto_scaler_profile {
    expander                   = "least-waste"
    scale_down_unneeded        = "5m"
    scale_down_delay_after_add = "5m"
  }

  tags = var.tags

  lifecycle {
    ignore_changes = [default_node_pool[0].node_count]
  }
}

resource "azurerm_kubernetes_cluster_node_pool" "spot" {
  count = var.spot_enabled ? 1 : 0

  name                  = "spot"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.this.id
  vm_size               = var.vm_size
  priority              = "Spot"
  eviction_policy       = "Delete"
  spot_max_price        = -1 # pay up to on-demand price, never evicted for price
  auto_scaling_enabled  = true
  min_count             = 0
  max_count             = var.node_max

  # AKS adds the taint kubernetes.azure.com/scalesetpriority=spot:NoSchedule automatically;
  # workloads opt in via tolerations (see deploy/helm values-azure.yaml).
  node_labels = { "workload" = "apps" }

  tags = var.tags

  lifecycle {
    ignore_changes = [node_count, node_taints]
  }
}
