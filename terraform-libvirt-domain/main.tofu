terraform {
  required_providers {
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = ">= 0.9.9"
    }
  }
}

resource "libvirt_volume" "domain" {
  name     = var.name
  capacity = var.capacity
  pool     = "default"

  target = {
    format = {
      type = "qcow2"
    }
  }
}

resource "libvirt_domain" "this" {
  name        = var.name
  type        = "kvm"
  vcpu        = var.vcpu
  memory      = var.memory
  memory_unit = "MiB"
  running     = var.running
  autostart   = var.autostart

  cpu = {
    mode = "host-passthrough"
  }

  features = {
    acpi = true
    apic = {}
    pae  = true
  }

  os = {
    type = "hvm"
    boot_devices = [
      {
        dev = "hd"
      },
      {
        dev = "cdrom"
      },
    ]
  }

  devices = {
    interfaces = concat(
      [
        for network_name, network_attrs in var.networks :
        {
          model = {
            type = "virtio"
          }
          source = {
            network = {
              network = network_name
            }
          }
        }
        if network_attrs.mode != "bridge"
      ],
      [
        for network in var.networks :
        {
          model = {
            type = "virtio"
          }
          source = {
            bridge = {
              bridge = network.bridge.name
            }
          }
        }
        if network.mode == "bridge"
      ],
    )
    disks = [
      {
        device = "disk"
        driver = {
          type = "qcow2"
        }
        source = {
          volume = {
            volume = libvirt_volume.domain.name
            pool   = "default"
          }
        }
        target = {
          dev = "vda"
        }
      },
      {
        device = "cdrom"
        source = {
          file = {
            file = var.iso_path
          }
        }
        target = {
          dev = "hda"
        }
      },
    ]
    graphics = [
      {
        spice = {
          auto_port = true
          listen    = "127.0.0.1"
        }
      }
    ]
    channels = [
      {
        source = {
          unix = {}
        }
        target = {
          virt_io = {
            name = "org.qemu.guest_agent.0"
          }
        }
      }
    ]
    rngs = [
      {
        model = "virtio"
        backend = {
          random = "/dev/urandom"
        }
      }
    ]
  }
}

data "libvirt_domain" "this" {
  uuid = libvirt_domain.this.uuid
}

data "libvirt_domain_interface_addresses" "this" {
  domain = libvirt_domain.this.uuid
  source = "agent"
}
