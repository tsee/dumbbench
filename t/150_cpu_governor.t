use strict;
use warnings;
use Test::More tests => 36;
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';
use Dumbbench;
use Dumbbench::CPUFrequencyPinner;
use SyntheticInstance;

sub write_sysfs {
  my ($base, $rel, $val) = @_;
  my $full = File::Spec->catfile($base, split('/', $rel));
  my $dir = dirname($full);
  make_path($dir) unless -d $dir;
  open my $fh, '>', $full or die "write $full: $!";
  print {$fh} "$val\n";
  close $fh;
}

# 1. Missing/empty sysfs directory -> supported == 0, no warnings
{
  my $dir = tempdir(CLEANUP => 1);
  my $info = Dumbbench::CPUFrequencyPinner->inspect({ base_path => $dir });
  is($info->{supported}, 0, 'empty sysfs reports supported == 0');
  is($info->{ncpus}, 0, 'empty sysfs reports ncpus == 0');
  is_deeply($info->{warnings}, [], 'empty sysfs has no warnings');
}

# 2. intel_pstate powersave + turbo enabled + balance_performance
{
  my $dir = tempdir(CLEANUP => 1);
  for my $cpu (qw(cpu0 cpu1)) {
    write_sysfs($dir, "$cpu/cpufreq/scaling_governor", 'powersave');
    write_sysfs($dir, "$cpu/cpufreq/scaling_driver", 'intel_pstate');
    write_sysfs($dir, "$cpu/cpufreq/energy_performance_preference", 'balance_performance');
    write_sysfs($dir, "$cpu/cpufreq/scaling_min_freq", '800000');
    write_sysfs($dir, "$cpu/cpufreq/scaling_max_freq", '4500000');
  }
  write_sysfs($dir, 'intel_pstate/no_turbo', '0');
  write_sysfs($dir, 'intel_pstate/status', 'active');

  my $info = Dumbbench::CPUFrequencyPinner::inspect({ base_path => $dir });
  is($info->{supported}, 1, 'intel_pstate mock reports supported == 1');
  is($info->{ncpus}, 2, 'detected 2 CPUs');
  is($info->{driver}, 'intel_pstate', 'detected intel_pstate driver');
  is($info->{governor}, 'powersave', 'detected powersave governor');
  is($info->{epp}, 'balance_performance', 'detected EPP');
  is($info->{turbo_enabled}, 1, 'no_turbo=0 means turbo_enabled == 1');
  is($info->{boost_source}, 'intel_pstate/no_turbo', 'boost_source is intel_pstate/no_turbo');
  is($info->{pstate_status}, 'active', 'detected intel_pstate status');
  is($info->{frequencies_pinned}, 0, 'min < max means frequencies_pinned == 0');
  ok(scalar(@{$info->{warnings}}) == 2, 'powersave + turbo emits 2 warnings');
  like($info->{warnings}[0], qr/powersave/, 'first warning mentions powersave governor');
  like($info->{warnings}[1], qr/turbo\/boost is enabled/i, 'second warning mentions turbo/boost');
}

# 3. Optimal intel_pstate: performance + no_turbo=1 + performance EPP + pinned min==max
{
  my $dir = tempdir(CLEANUP => 1);
  for my $cpu (qw(cpu0 cpu1)) {
    write_sysfs($dir, "$cpu/cpufreq/scaling_governor", 'performance');
    write_sysfs($dir, "$cpu/cpufreq/scaling_driver", 'intel_pstate');
    write_sysfs($dir, "$cpu/cpufreq/energy_performance_preference", 'performance');
    write_sysfs($dir, "$cpu/cpufreq/scaling_min_freq", '3500000');
    write_sysfs($dir, "$cpu/cpufreq/scaling_max_freq", '3500000');
  }
  write_sysfs($dir, 'intel_pstate/no_turbo', '1');

  my $info = Dumbbench::CPUFrequencyPinner->inspect({ base_path => $dir });
  is($info->{governor}, 'performance', 'optimal config reports performance');
  is($info->{turbo_enabled}, 0, 'no_turbo=1 means turbo_enabled == 0');
  is($info->{frequencies_pinned}, 1, 'min == max means frequencies_pinned == 1');
  is_deeply($info->{warnings}, [], 'optimal intel_pstate config emits zero warnings');
}

# 4. acpi-cpufreq schedutil + cpufreq/boost=1
{
  my $dir = tempdir(CLEANUP => 1);
  write_sysfs($dir, 'cpu0/cpufreq/scaling_governor', 'schedutil');
  write_sysfs($dir, 'cpu0/cpufreq/scaling_driver', 'acpi-cpufreq');
  write_sysfs($dir, 'cpufreq/boost', '1');

  my $info = Dumbbench::CPUFrequencyPinner->inspect({ base_path => $dir });
  is($info->{driver}, 'acpi-cpufreq', 'detected acpi-cpufreq driver');
  is($info->{turbo_enabled}, 1, 'cpufreq/boost=1 means turbo_enabled == 1');
  is($info->{boost_source}, 'cpufreq/boost', 'boost_source is cpufreq/boost');
  is(scalar(@{$info->{warnings}}), 2, 'schedutil + boost=1 emits 2 warnings');
}

# 5. Mixed governors across cores
{
  my $dir = tempdir(CLEANUP => 1);
  write_sysfs($dir, 'cpu0/cpufreq/scaling_governor', 'performance');
  write_sysfs($dir, 'cpu1/cpufreq/scaling_governor', 'powersave');

  my $info = Dumbbench::CPUFrequencyPinner->inspect({ base_path => $dir });
  is($info->{governor}, 'mixed', 'mixed governors across cores detected');
  like($info->{warnings}[0], qr/mixed/, 'mixed governor warning emitted');
}

# 6. userspace governor with pinned min==max and boost=0 -> no warnings
{
  my $dir = tempdir(CLEANUP => 1);
  write_sysfs($dir, 'cpu0/cpufreq/scaling_governor', 'userspace');
  write_sysfs($dir, 'cpu0/cpufreq/scaling_min_freq', '2400000');
  write_sysfs($dir, 'cpu0/cpufreq/scaling_max_freq', '2400000');
  write_sysfs($dir, 'cpufreq/boost', '0');

  my $info = Dumbbench::CPUFrequencyPinner->inspect({ base_path => $dir });
  is($info->{governor}, 'userspace', 'userspace governor detected');
  is($info->{frequencies_pinned}, 1, 'userspace pinned frequencies detected');
  is_deeply($info->{warnings}, [], 'userspace with pinned frequency and boost=0 emits no warnings');
}

# 7. performance governor with power EPP -> warns on EPP
{
  my $dir = tempdir(CLEANUP => 1);
  write_sysfs($dir, 'cpu0/cpufreq/scaling_governor', 'performance');
  write_sysfs($dir, 'cpu0/cpufreq/energy_performance_preference', 'power');

  my $info = Dumbbench::CPUFrequencyPinner->inspect({ base_path => $dir });
  is(scalar(@{$info->{warnings}}), 1, 'performance + EPP=power emits 1 warning');
  like($info->{warnings}[0], qr/energy_performance_preference/, 'EPP warning mentions energy_performance_preference');
}

# 8. Dumbbench integration: cpu_governor_info, environment_warnings, summary_table, Baseline JSON
{
  my $dir = tempdir(CLEANUP => 1);
  write_sysfs($dir, 'cpu0/cpufreq/scaling_governor', 'powersave');
  write_sysfs($dir, 'cpu0/cpufreq/scaling_driver', 'amd-pstate');
  write_sysfs($dir, 'cpufreq/boost', '1');

  my $b = Dumbbench->new(samples => 12, warmup_runs => 0, resamples => 200);
  $b->add_instances(SyntheticInstance->new(name => 't1', run_timings => [0.0010, 0.0011, 0.0009]));
  $b->run;

  my $ew = $b->environment_warnings({ base_path => $dir });
  is(scalar(@$ew), 2, 'environment_warnings returns mock sysfs warnings');

  my $tbl = $b->summary_table({ ascii => 1, base_path => $dir });
  like($tbl, qr/Environment: Warning: CPU scaling governor is 'powersave'/, 'summary_table shows governor warning');

  my $tbl_quiet = $b->summary_table({ ascii => 1, base_path => $dir, check_cpu_governor => 0 });
  unlike($tbl_quiet, qr/Environment: Warning:/, 'check_cpu_governor => 0 suppresses environment warnings');

  # Seed cached cpu_governor_info cleanly and check JSON baseline environment fields
  $b->{_cpu_governor_info} = Dumbbench::CPUFrequencyPinner->inspect({ base_path => $dir });
  my $dec = JSON::PP->new->utf8->decode($b->to_json);
  is($dec->{environment}{cpu_governor}, 'powersave', 'JSON environment captures cpu_governor');
  is($dec->{environment}{cpu_scaling_driver}, 'amd-pstate', 'JSON environment captures cpu_scaling_driver');
  ok($dec->{environment}{cpu_turbo_enabled}, 'JSON environment captures cpu_turbo_enabled');
}
