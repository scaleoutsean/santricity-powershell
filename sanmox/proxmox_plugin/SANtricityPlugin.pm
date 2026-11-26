package PVE::Storage::Custom::SANtricityPlugin;

use strict;
use warnings;

use File::Basename qw(basename);
use PVE::Storage::Plugin;
use PVE::Storage::LVMPlugin;
use PVE::Tools qw(run_command);
use PVE::Cluster qw(cfs_read_file cfs_write_file cfs_lock_file);

# Inherit from Proxmox's native LVM Plugin (The Big LUN architecture)
use base qw(PVE::Storage::LVMPlugin);

# Plugin Identifier (Type)
sub type {
    return 'santricity_lvm';
}

sub api {
    # Dynamically match the Proxmox Plugin API version (e.g., v10 for PVE 8, v13 for PVE 9)
    # This prevents the "does not provide an api() method" error.
    return eval { PVE::Storage::APIVER() } || 10;
}

sub plugindata {
    return {
        content => [ {images => 1, rootdir => 1}, { images => 1 }],
        format => [ { raw => 1 } , 'raw' ],
    };
}

# Add our custom SANtricity Array connection parameters
# Not all are currently required, but they may be used in status() to determine array reachability and map it to the storage status in Proxmox.
sub properties {
    return {
        array_serial => {
            description => "The 12-digit Chassis Serial Number of the SANtricity array.",
            type => 'string',
        },
        pool_id => {
            description => "The target Dynamic Disk Pool (DDP) ID on the E-Series array.",
            type => 'string',
        },
        host_group => {
            description => "The Host Group ID that represents the Proxmox cluster locally on the array.",
            type => 'string',
        },
        host_name => {
            description => "The individual Host ID (for single-node PVE or DAS setups).",
            type => 'string',
        },
        santricity_namespace_eui => {
            title => "Namespace EUI",
            description => "Stable NVMe namespace identifier, e.g. eui. followed by 16 or 32 hexadecimal digits.",
            type => 'string',
            pattern => '^eui\.(?:[0-9a-fA-F]{16}|[0-9a-fA-F]{32})$',
        },
        santricity_initialize => {
            title => "Initialize Namespace as LVM",
            description => "Initialize the selected unused namespace as an LVM volume group when adding this storage.",
            type => 'boolean',
            default => 0,
        },
    };
}

sub options {
    return {
        vgname => { optional => 0 },
        base => { optional => 1 },
        saferemove => { optional => 1 },
        'snapshot-as-volume-chain' => { optional => 1 },
        array_serial => { optional => 0 },
        pool_id => { optional => 1 },
        host_group => { optional => 1 },
        host_name => { optional => 1 },
        santricity_namespace_eui => { optional => 1, fixed => 1 },
        santricity_initialize => { optional => 1, fixed => 1 },
        shared => { optional => 0 },
        content => { optional => 1 },
        nodes => { optional => 1 },
        disable => { optional => 1 },
    };
}

sub on_add_hook {
    my ($class, $storeid, $scfg, %param) = @_;

    return $class->SUPER::on_add_hook($storeid, $scfg, %param)
        if !$scfg->{santricity_initialize};

    die "cannot initialize a namespace and use a base volume together\n" if $scfg->{base};
    my $eui = lc($scfg->{santricity_namespace_eui} // '');
    die "a valid namespace EUI is required for initialization\n"
        if $eui !~ /^eui\.(?:[0-9a-f]{16}|[0-9a-f]{32})$/ || $eui =~ /^eui\.0+$/;

    require PVE::INotify;
    my $node = PVE::INotify::nodename();
    die "initialize the storage on a node included in its node list\n"
        if $scfg->{nodes} && !$scfg->{nodes}->{$node};

    require PVE::Storage::SAN;
    require PVE::NVMeOF;
    die "this PVE version does not support guarded SAN volume group creation\n"
        if !PVE::Storage::LVMPlugin->can('lvm_create_volume_group');

    my $path = "/dev/disk/by-id/nvme-$eui";
    my $check_namespace = sub {
        my $lun = PVE::Storage::SAN::lun_for_device($path);
        die "namespace '$eui' is not a recognized SAN LUN\n" if !$lun;
        die "namespace '$eui' does not match the discovered LUN identity\n"
            if lc($lun->{wwid} // '') ne $eui;
        my $name = basename($lun->{devpath} // '');
        die "namespace '$eui' is not a native NVMe multipath namespace\n"
            if $name !~ /^nvme\d+n\d+$/ || !PVE::NVMeOF::is_namespace_head($name);
        return $lun;
    };

    my $cfg = PVE::Storage::config();
    for my $sid (keys %{ $cfg->{ids} }) {
        next if $sid eq $storeid;
        my $other = $cfg->{ids}->{$sid};
        die "volume group '$scfg->{vgname}' is already configured by storage '$sid'\n"
            if ($other->{vgname} // '') eq $scfg->{vgname};
        die "namespace '$eui' is already configured by storage '$sid'\n"
            if lc($other->{santricity_namespace_eui} // '') eq $eui;
    }

    my $lun = $check_namespace->();
    PVE::Storage::SAN::assert_lun_unreferenced($cfg, $lun, $storeid);
    $class->SUPER::on_add_hook($storeid, $scfg, %param);
    PVE::Storage::LVMPlugin::lvm_create_volume_group(
        $path,
        $scfg->{vgname},
        $scfg->{shared},
        {
            'san-only' => 1,
            exempt => $storeid,
            check_storage => $check_namespace,
        },
    );

    return;
}

sub on_update_hook_full {
    my ($class, $storeid, $scfg, $update, $delete, $sensitive) = @_;

    if ($scfg->{santricity_initialize}) {
        die "cannot change the volume group of an initialized namespace\n"
            if exists($update->{vgname}) && $update->{vgname} ne $scfg->{vgname};
        die "cannot add a base volume to an initialized namespace\n"
            if exists($update->{base}) && $update->{base};
    }

    return $class->SUPER::on_update_hook_full(
        $storeid, $scfg, $update, $delete, $sensitive,
    );
}

1;
