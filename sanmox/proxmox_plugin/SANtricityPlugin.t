use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;

BEGIN {
    package PVE::Storage::Plugin;
    sub import {}
    $INC{'PVE/Storage/Plugin.pm'} = 1;

    package PVE::Storage::LVMPlugin;
    sub import {}
    sub on_add_hook { $main::super_calls++; return }
    sub on_update_hook_full { $main::update_calls++; return }
    sub lvm_create_volume_group {
        my ($path, $vg, $shared, $guard) = @_;
        push @main::create_calls, [$path, $vg, $shared, $guard];
        $guard->{check_storage}->($path);
    }
    $INC{'PVE/Storage/LVMPlugin.pm'} = 1;

    package PVE::Tools;
    sub import {}
    $INC{'PVE/Tools.pm'} = 1;

    package PVE::Cluster;
    sub import {}
    $INC{'PVE/Cluster.pm'} = 1;

    package PVE::INotify;
    sub nodename { 'test-node' }
    $INC{'PVE/INotify.pm'} = 1;

    package PVE::NVMeOF;
    sub is_namespace_head { $main::is_head }
    $INC{'PVE/NVMeOF.pm'} = 1;

    package PVE::Storage;
    sub config { $main::config }

    package PVE::Storage::SAN;
    sub lun_for_device { $main::luns{$_[0]} }
    sub assert_lun_unreferenced { die $main::reference_error if $main::reference_error }
    $INC{'PVE/Storage/SAN.pm'} = 1;
}

our ($super_calls, $update_calls, $is_head, $config, $reference_error, @create_calls, %luns);
$config = { ids => {} };
$is_head = 1;

my $loaded = do "$FindBin::Bin/SANtricityPlugin.pm";
die "cannot load plugin: $@ $!" if !$loaded;
my $class = 'PVE::Storage::Custom::SANtricityPlugin';

my $eui = 'eui.0123456789abcdef0123456789abcdef';
my $path = "/dev/disk/by-id/nvme-$eui";
$luns{$path} = { wwid => $eui, devpath => '/dev/nvme1n10' };

my $scfg = { vgname => 'vg_test', shared => 1 };
$class->on_add_hook('test', $scfg);
is($super_calls, 1, 'existing VG workflow delegates to LVM');
is(scalar @create_calls, 0, 'existing VG workflow does not initialize a device');

$scfg = {
    vgname => 'vg_test',
    shared => 1,
    santricity_initialize => 1,
    santricity_namespace_eui => $eui,
};
$class->on_add_hook('test', $scfg);
is($create_calls[-1]->[0], "/dev/disk/by-id/nvme-$eui", 'uses the namespace EUI path');
is($luns{ $create_calls[-1]->[0] }->{devpath}, '/dev/nvme1n10',
    'passes the selected namespace to the PVE helper');
ok($create_calls[-1]->[3]->{'san-only'}, 'requires a recognized SAN device');

sub fails {
    my ($config, $pattern, $message) = @_;
    my $before = scalar @create_calls;
    my $ok = eval { $class->on_add_hook('test', $config); 1 };
    ok(!$ok, $message);
    like($@, $pattern, 'reports the reason');
    is(scalar @create_calls, $before, 'does not initialize a device');
}

fails({ %$scfg, santricity_namespace_eui => 'eui.0000000000000000' },
    qr/valid namespace EUI/, 'rejects an all-zero identifier');
fails({ %$scfg, santricity_namespace_eui => undef },
    qr/valid namespace EUI/, 'requires an identifier for initialization');
fails({ %$scfg, santricity_namespace_eui => '../other' },
    qr/valid namespace EUI/, 'rejects an invalid identifier');
fails({ %$scfg, base => 'other:disk' },
    qr/base volume/, 'rejects a conflicting base volume');
fails({ %$scfg, nodes => { 'other-node' => 1 } },
    qr/node included/, 'rejects initialization on an excluded node');
fails({ %$scfg, santricity_namespace_eui => 'eui.1111111111111111' },
    qr/not a recognized SAN LUN/, 'rejects a missing namespace');

$is_head = 0;
fails($scfg, qr/native NVMe multipath/, 'rejects a single-controller device');
$is_head = 1;

$config->{ids}->{other} = { santricity_namespace_eui => uc($eui) };
fails($scfg, qr/already configured/, 'rejects a namespace configured by another storage');
delete $config->{ids}->{other};

$config->{ids}->{other} = { type => 'lvm', vgname => 'vg_test' };
fails($scfg, qr/volume group .* already configured/, 'rejects a duplicate volume group');
delete $config->{ids}->{other};

$reference_error = "namespace already in use\n";
fails($scfg, qr/already in use/, 'propagates PVE SAN usage checks');
$reference_error = undef;

{
    local $luns{$path}->{wwid} = 'eui.1111111111111111';
    fails($scfg, qr/does not match/, 'rejects a mismatched namespace identity');
}

{
    no warnings 'redefine';
    my $checks = 0;
    local *PVE::Storage::SAN::lun_for_device = sub {
        $checks++;
        return $checks == 1
            ? $luns{$path}
            : { wwid => 'eui.1111111111111111', devpath => '/dev/nvme1n10' };
    };
    my $ok = eval { $class->on_add_hook('test', $scfg); 1 };
    ok(!$ok, 'rejects an identity change during guarded initialization');
    like($@, qr/does not match/, 'reports the changed identity');
}

$class->on_update_hook_full('test', { vgname => 'old' }, { vgname => 'new' }, [], {});
is($update_calls, 1, 'existing VG workflow keeps its update behavior');
for my $update ({ vgname => 'other' }, { base => 'other:disk' }) {
    my $ok = eval { $class->on_update_hook_full('test', $scfg, $update, [], {}); 1 };
    ok(!$ok, 'rejects changes that break an initialized namespace binding');
}
$class->on_update_hook_full('test', $scfg, { vgname => 'vg_test' }, [], {});
is($update_calls, 2, 'accepts an unchanged volume group');

my $fixture_dir = "$FindBin::Bin/../../references/pve93";
if (-f "$fixture_dir/nvme-list-o-json.json" && -f "$fixture_dir/dev-disk-by-id.txt") {
    open my $json_file, '<', "$fixture_dir/nvme-list-o-json.json" or die $!;
    my $nvme = decode_json(do { local $/; <$json_file> });
    close $json_file;
    open my $links_file, '<', "$fixture_dir/dev-disk-by-id.txt" or die $!;
    my $links = do { local $/; <$links_file> };
    close $links_file;

    my %paths;
    while ($links =~ /\b(nvme-(eui\.[0-9a-f]+)) -> \.\.\/\.\.\/(nvme\d+n\d+)/g) {
        $paths{"/dev/$3"} = [$1, $2];
    }

    for my $device (@{ $nvme->{Devices} }) {
        my $match = $paths{ $device->{DevicePath} };
        ok($match, "$device->{DevicePath} has a namespace EUI link") or next;
        my ($link, $fixture_eui) = @$match;
        my $fixture_path = "/dev/disk/by-id/$link";
        $luns{$fixture_path} = { wwid => $fixture_eui, devpath => $device->{DevicePath} };
        $class->on_add_hook('test', { %$scfg, santricity_namespace_eui => $fixture_eui });
        is($create_calls[-1]->[0], $fixture_path, 'selects the fixture namespace by EUI');
    }
}

done_testing();
