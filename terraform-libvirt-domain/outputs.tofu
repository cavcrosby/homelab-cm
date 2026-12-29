output "network_interfaces" {
  value = [
    for interface in data.libvirt_domain.this.devices.interfaces :
    {
      mac = interface.mac.address
      network_name = interface.source.bridge == null ? interface.source.network.network : [
        for network_name, network_attrs in var.networks : network_attrs.bridge.network_name
        if network_attrs.bridge.name == interface.source.bridge.bridge
      ][0]
      addresses = can(
        index(
          data.libvirt_domain_interface_addresses.this.interfaces.*.hwaddr,
          interface.mac.address
        )
        ) ? [
        for addr in data.libvirt_domain_interface_addresses.this.interfaces[
          index(
            data.libvirt_domain_interface_addresses.this.interfaces.*.hwaddr,
            interface.mac.address
          )
        ].addrs : addr.addr
      ] : []
    }
  ]
}
