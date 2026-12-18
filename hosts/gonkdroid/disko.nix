# Two disks, addressed by their stable /dev/disk/by-id names (the Proxmox
# scsi0 and scsi1 slots of VM 121), never /dev/sdX. scsi0 is the root on
# pve2's local-lvm (3x1TB 7.2k RAID 0); scsi1 is /var/lib/docker on vd1-thin
# (2x146GB 10k RAID 0), so docker's I/O has its own spindles. OVMF boots
# scsi0, hence the ESP.
{
  disko.devices.disk = {
    main = {
      type = "disk";
      device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            size = "512M";
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
          root = {
            size = "100%";
            content = {
              type = "filesystem";
              format = "ext4";
              mountpoint = "/";
              mountOptions = [ "noatime" ];
            };
          };
        };
      };
    };
    docker = {
      type = "disk";
      device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1";
      content = {
        type = "gpt";
        partitions.docker = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/var/lib/docker";
            mountOptions = [ "noatime" ];
          };
        };
      };
    };
  };
}
