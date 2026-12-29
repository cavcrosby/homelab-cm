terraform {
  required_providers {
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = ">= 0.9.9"
    }
    talos = {
      source  = "siderolabs/talos"
      version = ">= 0.9.0"
    }
  }

  # renovate: datasource=github-releases packageName=opentofu/opentofu versioning=hashicorp
  required_version = "~> 1.13.2"
}

provider "libvirt" {
  uri = "qemu:///system"
}

provider "talos" {}

locals {
  network_configs        = yamldecode(file("../.vagrant/network_configs.yml"))
  k8s_controlplane_count = 3
  k8s_worker_count       = 3
  networks = {
    "${var.libvirt_prefix}${local.network_configs.homelab_network_name}" = {
      is_managed_externally = true
      configs = {
        ips  = [local.network_configs.homelab_network_subnet]
        mode = "nat"
      }
      tags = {
        k8s_endpoint_vip    = local.network_configs.homelab_network_k8s_endpoint_vip
        is_k8s_network      = false
        is_nodeport_network = true
      }
    }
    "${var.libvirt_prefix}localhost-k8s-cluster" = {
      is_managed_externally = false
      configs = {
        ips  = ["192.168.2.0/24"]
        mode = "none"
      }
      tags = {
        is_k8s_network      = true
        is_nodeport_network = false
      }
    }
    "${var.libvirt_prefix}${local.network_configs.mgmt_network_name}" = {
      is_managed_externally = true
      configs = {
        ips  = []
        mode = "nat"
      }
      tags = {
        is_k8s_network      = false
        is_mgmt_network     = true
        is_nodeport_network = false
      }
    }
    "${var.libvirt_prefix}${local.network_configs.vpn_network_name}" = {
      is_managed_externally = true
      configs = {
        ips  = []
        mode = "none"
      }
      tags = {
        is_k8s_network      = false
        is_nodeport_network = false
      }
    }
  }
}

resource "random_string" "domains_suffixes" {
  count   = local.k8s_controlplane_count + local.k8s_worker_count
  length  = 3
  special = false
  upper   = false
}

locals {
  one_gib = 1073741824
  domains = {
    for index in range(local.k8s_controlplane_count + local.k8s_worker_count) :
    index => {
      type     = index < local.k8s_controlplane_count ? "controlplane" : "worker"
      name     = "${var.libvirt_prefix}talos-${index < local.k8s_controlplane_count ? "controlplane" : "worker"}-${random_string.domains_suffixes[index].result}"
      vcpu     = index < local.k8s_controlplane_count ? 2 : 1
      memory   = index < local.k8s_controlplane_count ? 2048 : 2048
      capacity = local.one_gib * 10
    }
  }
}

resource "libvirt_network" "managed_networks" {
  for_each = {
    for network_name, network_attrs in local.networks : network_name => network_attrs
    if !network_attrs.is_managed_externally
  }
  name = each.key
  ips = [
    for ip in each.value.configs.ips :
    {
      family  = "ipv4"
      address = split("/", ip)[0]
      prefix  = split("/", ip)[1]
      dhcp = {
        ranges = [
          {
            start = cidrhost(ip, 2)  # first host after gateway
            end   = cidrhost(ip, -2) # last host before broadcast
          },
        ]
      }
    }
  ]
  forward = {
    mode = each.value.configs.mode
  }
}

module "libvirt_domains" {
  for_each = local.domains
  source   = "../terraform-libvirt-domain"
  name     = each.value.name
  vcpu     = each.value.vcpu
  memory   = each.value.memory
  capacity = each.value.capacity
  iso_path = "/var/lib/libvirt/images/metal-amd64.iso"
  networks = {
    for network_name, network_attrs in local.networks :
    network_name => {
      mode = network_attrs.configs.mode
    }
  }
}

locals {
  nodes = {
    for domain_index, domain_attrs in local.domains :
    trimprefix(domain_attrs.name, var.libvirt_prefix) => {
      type         = domain_attrs.type
      hostname     = trimprefix(domain_attrs.name, var.libvirt_prefix)
      os_disk_path = "/dev/vda"
      network_interfaces = [
        for network_interface in module.libvirt_domains[domain_index].network_interfaces : merge(
          {
            network_name = network_interface.network_name
            mac          = network_interface.mac
            addresses = [
              for address in network_interface.addresses : address
            ]
          },
          local.networks[network_interface.network_name].tags
        )
      ]
    }
  }
}

module "talos_machine_bootstrap" {
  source           = "../terraform-talos-machine-bootstrap"
  k8s_cluster_name = "homelab-staging"
  k8s_base_domain  = local.network_configs.homelab_network_domain
  k8s_network_subnet = [
    for network in local.networks : network.configs.ips[0]
    if network.tags.is_k8s_network
  ][0]

  k8s_nodeport_addrs = join(",", [
    for network in local.networks : network.configs.ips[0]
    if network.tags.is_nodeport_network
  ])

  nodes = local.nodes
  talos_config_patches = [
    for node_name, node_attrs in local.nodes :
    {
      (node_name) = yamlencode(
        {
          machine = {
            network = {
              nameservers = [
                local.network_configs.preferred_nameserver,
                local.network_configs.homelab_network_gateway_ipv4_addr,
              ]
              interfaces = concat(
                [
                  for network_interface in node_attrs.network_interfaces :
                  {
                    dhcp = true
                    deviceSelector = {
                      hardwareAddr = lower(network_interface.mac)
                    }
                    dhcpOptions = {
                      routeMetric = 2048
                    }
                  }
                  if network_interface.network_name == "${var.libvirt_prefix}${local.network_configs.mgmt_network_name}"
                ],
                [
                  for network_interface in node_attrs.network_interfaces :
                  {
                    dhcp = false
                    deviceSelector = {
                      hardwareAddr = lower(network_interface.mac)
                    }
                    addresses = [
                      local.network_configs.vpn_network_unallocated_ipv4_addrs[
                        index(keys(local.nodes), node_attrs.hostname)
                      ]
                    ]
                  }
                  if network_interface.network_name == "${var.libvirt_prefix}${local.network_configs.vpn_network_name}"
                ],
              )
            }
          }
        }
      )
    }
  ]
}

resource "local_file" "k8s_configs" {
  filename = "${path.root}/../.vagrant/k8s_configs.yml"
  content = yamlencode({
    k8s_cluster_domain = module.talos_machine_bootstrap.k8s_cluster_domain
    k8s_http_ingresses = [
      for node in local.nodes : node.hostname
    ]
  })
}
