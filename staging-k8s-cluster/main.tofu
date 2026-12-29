terraform {
  required_providers {
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = ">= 0.9.9"
    }
  }

  # renovate: datasource=github-releases packageName=opentofu/opentofu versioning=hashicorp
  required_version = "~> 1.13.2"
}

locals {
  network_configs        = yamldecode(file("../.vagrant/network_configs.yml"))
  k8s_controlplane_count = 3
  k8s_worker_count       = 3
  networks = {
    (local.network_configs.homelab_network_name) = {
      is_managed_externally = true
      configs = {
        ips  = [local.network_configs.homelab_network_subnet]
        mode = "bridge"
      }
      tags = {
        bridge_interface_name = local.network_configs.libvirt_server_ot8_homelab_network_bridge_interface_name
      }
    }
    staging-k8s-cluster = {
      is_managed_externally = false
      configs = {
        ips  = ["192.168.2.0/24"]
        mode = "none"
      }
      tags = {
        bridge_interface_name = ""
      }
    }
  }
}

provider "libvirt" {
  uri = "qemu+sshcmd://libvirt@${local.network_configs.libvirt_server_ot8_homelab_ipv4_addr}/system?no_verify=1"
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
      name     = "talos-${index < local.k8s_controlplane_count ? "controlplane" : "worker"}-${random_string.domains_suffixes[index].result}"
      vcpu     = 1
      memory   = 1024
      capacity = local.one_gib * 10
    }
  }
}

resource "libvirt_network" "managed_networks" {
  for_each = {
    for network_name, network_attrs in local.networks : network_name => network_attrs
    if !network_attrs.is_managed_externally
  }
  name      = each.key
  autostart = true
  ips = [
    for ips in each.value.configs.ips :
    {
      address = split("/", ips)[0]
      prefix  = split("/", ips)[1]
      dhcp = {
        ranges = [
          {
            start = cidrhost(ips, 1)
            end   = cidrhost(ips, -2)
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
  running  = false
  iso_path = "/var/lib/libvirt/images/metal-amd64.iso"
  networks = {
    for network_name, network_attrs in local.networks :
    network_name => {
      mode = network_attrs.configs.mode
      bridge = {
        name         = network_attrs.tags.bridge_interface_name
        network_name = network_name
      }
    }
  }
}
