package Dumbbench::CPUFrequencyPinner;
use strict;
use warnings;

use Devel::CheckOS qw(os_is);
use constant OS_SUPPORTED => os_is('Linux');

sub new {
  my $class = shift;

  my $self = bless(
    {
      ncpus => undef,
      base_path => '/sys/devices/system/cpu',
      @_
    } => $class
  );

  $self->_min_max_frequencies;

  return $self;
}

sub supported {
  return OS_SUPPORTED;
}

sub _read_sysfs_line {
  my ($path) = @_;
  return undef unless defined $path && -r $path;
  open my $fh, '<', $path or return undef;
  my $line = <$fh>;
  close $fh;
  return undef unless defined $line;
  $line =~ s/^\s+|\s+$//g;
  return length($line) ? $line : undef;
}

sub _cpu_dirs {
  my ($base_path) = @_;
  return () unless defined $base_path && -d $base_path;
  opendir my $dh, $base_path or return ();
  my @cpus = sort {
    my ($na) = ($a =~ /^cpu(\d+)$/);
    my ($nb) = ($b =~ /^cpu(\d+)$/);
    $na <=> $nb;
  } grep { /^cpu\d+$/ && -d "$base_path/$_" } readdir($dh);
  closedir $dh;
  return @cpus;
}

sub inspect {
  my @args = @_;
  shift @args if @args && (
    (!ref($args[0]) && defined($args[0]) && $args[0]->isa(__PACKAGE__))
    || (ref($args[0]) && eval { $args[0]->isa(__PACKAGE__) })
  );
  my $opts = (@args == 1 && ref($args[0]) eq 'HASH') ? $args[0] : { @args };

  my $has_custom_base = exists $opts->{base_path};
  my $base_path = $has_custom_base ? $opts->{base_path} : '/sys/devices/system/cpu';

  my %empty = (
    supported          => 0,
    ncpus              => 0,
    driver             => undef,
    governor           => undef,
    governors          => [],
    epp                => undef,
    turbo_enabled      => undef,
    boost_source       => undef,
    pstate_status      => undef,
    min_freq_khz       => undef,
    max_freq_khz       => undef,
    frequencies_pinned => 0,
    warnings           => [],
  );

  if (!$has_custom_base && !OS_SUPPORTED) {
    return \%empty;
  }

  my @cpus = _cpu_dirs($base_path);
  return \%empty unless @cpus;

  my (@governors, @drivers, @epps, @mins, @maxs);
  my $has_cpufreq = 0;

  for my $cpu (@cpus) {
    my $cpufreq = "$base_path/$cpu/cpufreq";
    next unless -d $cpufreq;
    $has_cpufreq = 1;

    my $gov = _read_sysfs_line("$cpufreq/scaling_governor");
    push @governors, $gov if defined $gov;

    my $drv = _read_sysfs_line("$cpufreq/scaling_driver");
    push @drivers, $drv if defined $drv;

    my $epp = _read_sysfs_line("$cpufreq/energy_performance_preference");
    push @epps, $epp if defined $epp;

    my $fmin = _read_sysfs_line("$cpufreq/scaling_min_freq");
    push @mins, 0 + $fmin if defined $fmin && $fmin =~ /^\d+$/;

    my $fmax = _read_sysfs_line("$cpufreq/scaling_max_freq");
    push @maxs, 0 + $fmax if defined $fmax && $fmax =~ /^\d+$/;
  }

  my ($turbo_enabled, $boost_source);
  my $no_turbo = _read_sysfs_line("$base_path/intel_pstate/no_turbo");
  if (defined $no_turbo && $no_turbo =~ /^[01]$/) {
    $turbo_enabled = ($no_turbo eq '0') ? 1 : 0;
    $boost_source  = 'intel_pstate/no_turbo';
  }
  else {
    my $boost = _read_sysfs_line("$base_path/cpufreq/boost");
    if (defined $boost && $boost =~ /^[01]$/) {
      $turbo_enabled = ($boost eq '1') ? 1 : 0;
      $boost_source  = 'cpufreq/boost';
    }
  }

  my $pstate_status = _read_sysfs_line("$base_path/intel_pstate/status");
  if (!defined $pstate_status) {
    $pstate_status = _read_sysfs_line("$base_path/amd_pstate/status");
  }

  if (!$has_cpufreq && !defined($turbo_enabled) && !defined($pstate_status)) {
    return \%empty;
  }

  my %uniq_gov = map { $_ => 1 } @governors;
  my $governor;
  if (@governors) {
    $governor = (scalar(keys %uniq_gov) == 1) ? $governors[0] : 'mixed';
  }

  my %uniq_drv = map { $_ => 1 } @drivers;
  my $driver = @drivers ? ((scalar(keys %uniq_drv) == 1) ? $drivers[0] : 'mixed') : undef;

  my %uniq_epp = map { $_ => 1 } @epps;
  my $epp = @epps ? ((scalar(keys %uniq_epp) == 1) ? $epps[0] : 'mixed') : undef;

  my ($min_khz, $max_khz);
  if (@mins) {
    $min_khz = $mins[0];
    for my $v (@mins) { $min_khz = $v if $v < $min_khz; }
  }
  if (@maxs) {
    $max_khz = $maxs[0];
    for my $v (@maxs) { $max_khz = $v if $v > $max_khz; }
  }

  my $pinned = 0;
  if (@mins && @maxs && @mins == @maxs) {
    $pinned = 1;
    for my $i (0 .. $#mins) {
      if ($mins[$i] != $maxs[$i]) {
        $pinned = 0;
        last;
      }
    }
  }

  my @warnings;
  if (defined $governor) {
    if ($governor eq 'mixed') {
      push @warnings, 'CPU scaling governors differ across cores (mixed); frequency scaling may add benchmark noise';
    }
    elsif ($governor ne 'performance' && !($governor eq 'userspace' && $pinned)) {
      push @warnings, "CPU scaling governor is '$governor' (not 'performance'); dynamic frequency scaling may add benchmark noise";
    }
  }
  if (defined($turbo_enabled) && $turbo_enabled) {
    push @warnings, "CPU turbo/boost is enabled ($boost_source); thermal/boost variance may affect repeatability";
  }
  if (defined($governor) && $governor eq 'performance' && defined($epp) && $epp ne 'performance' && $epp ne 'default') {
    push @warnings, "CPU energy_performance_preference is '$epp' (not 'performance'); hardware P-state hints may throttle clocks";
  }

  return {
    supported          => 1,
    ncpus              => scalar(@cpus),
    driver             => $driver,
    governor           => $governor,
    governors          => \@governors,
    epp                => $epp,
    turbo_enabled      => $turbo_enabled,
    boost_source       => $boost_source,
    pstate_status      => $pstate_status,
    min_freq_khz       => $min_khz,
    max_freq_khz       => $max_khz,
    frequencies_pinned => $pinned,
    warnings           => \@warnings,
  };
}

sub ncpus {
  my $self = shift;
  die "OS not supported!" if not OS_SUPPORTED;
  return $self->{ncpus} if $self->{ncpus};

  my $list = `ls -1 $self->{base_path}`;
  chomp $list;
  my $count = scalar( grep /\bcpu[0-9]+$/, split /\n/, $list );
  $self->{ncpus} = $count;

  return $count;
}

sub _min_max_frequencies {
  my $self = shift;
  return if not OS_SUPPORTED;

  my $ncpus = $self->ncpus;

  my (@min_freq, @max_freq);
  $self->{min_frequencies} = \@min_freq;
  $self->{max_frequencies} = \@max_freq;
  foreach my $i (0..$ncpus-1) {
    my ($file, $fh, $freq);

    $file = "$self->{base_path}/cpu$i/cpufreq/scaling_min_freq";
    open $fh, "<", $file
      or die "Failed to open '$file' for reading: $!";
    $freq = <$fh>;
    chomp $freq;
    close $fh;
    push @min_freq, 0+$freq;

    $file = "$self->{base_path}/cpu$i/cpufreq/scaling_max_freq";
    open $fh, "<", $file
      or die "Failed to open '$file' for reading: $!";
    $freq = <$fh>;
    chomp $freq;
    close $fh;
    push @max_freq, 0+$freq;
  }

  $self->{orig_min_frequencies} = [@min_freq];
  $self->{orig_max_frequencies} = [@max_freq];
}

sub min_frequencies { $_[0]->{min_frequencies} }
sub max_frequencies { $_[0]->{max_frequencies} }

sub set_min_frequencies {
  my ($self, $freq) = @_;
  die "OS not supported!" if not OS_SUPPORTED;

  my $min_freq = $self->min_frequencies;

  foreach my $i (0..$#{$min_freq}) {
    if ($freq != $min_freq->[$i]) {
      system("sudo sh -c \"echo $freq > $self->{base_path}/cpu$i/cpufreq/scaling_min_freq\"");
      $min_freq->[$i] = $freq;
    }
  }
}

sub set_max_frequencies {
  my ($self, $freq) = @_;
  die "OS not supported!" if not OS_SUPPORTED;

  my $max_freq = $self->max_frequencies;

  foreach my $i (0..$#{$max_freq}) {
    if ($freq != $max_freq->[$i]) {
      system("sudo sh -c \"echo $freq > $self->{base_path}/cpu$i/cpufreq/scaling_max_freq\"");
      $max_freq->[$i] = $freq;
    }
  }
}

sub reset_frequencies {
  my ($self) = @_;
  die "OS not supported!" if not OS_SUPPORTED;

  my $min_freq = $self->min_frequencies;
  my $max_freq = $self->max_frequencies;

  my $orig_min_freq = $self->{orig_min_frequencies};
  my $orig_max_freq = $self->{orig_max_frequencies};

  foreach my $i (0..$#{$max_freq}) {
    if ($orig_max_freq->[$i] != $max_freq->[$i]) {
      my $freq = $orig_max_freq->[$i];
      system("sudo sh -c \"echo $freq > $self->{base_path}/cpu$i/cpufreq/scaling_max_freq\"");
      $max_freq->[$i] = $freq;
    }
  }

  foreach my $i (0..$#{$min_freq}) {
    if ($orig_min_freq->[$i] != $min_freq->[$i]) {
      my $freq = $orig_min_freq->[$i];
      system("sudo sh -c \"echo $freq > $self->{base_path}/cpu$i/cpufreq/scaling_min_freq\"");
      $min_freq->[$i] = $freq;
    }
  }
}

sub DESTROY {
  my ($self) = @_;
  return if not OS_SUPPORTED;
  $self->reset_frequencies;
}

1;

__END__

=head1 NAME

Dumbbench::CPUFrequencyPinner - Inspect and optionally pin Linux CPU frequencies

=head1 SYNOPSIS

  my $info = Dumbbench::CPUFrequencyPinner->inspect();
  if ($info->{supported}) {
    print "Governor: $info->{governor}\n";
    warn "$_\n" for @{$info->{warnings}};
  }

=head1 DESCRIPTION

Provides non-destructive, read-only inspection of Linux C<cpufreq> /
C<intel_pstate> / C<amd_pstate> governor, energy-performance preference, and
turbo/boost settings via C<inspect(\%opts)>, as well as the legacy
C<sudo>-based frequency pinner interface (C<new>, C<set_min_frequencies>,
C<set_max_frequencies>, C<reset_frequencies>).

=head1 METHODS

=over 4

=item B<inspect(\%opts)>

Read-only, non-destructive sysfs inspection (no C<sudo> required). Accepts an
optional C<base_path> (default C</sys/devices/system/cpu>) and returns a
hashref with keys: C<supported>, C<ncpus>, C<driver>, C<governor>,
C<governors>, C<epp>, C<turbo_enabled>, C<boost_source>, C<pstate_status>,
C<min_freq_khz>, C<max_freq_khz>, C<frequencies_pinned>, and C<warnings>.

=item B<supported()> / B<new()> / B<ncpus()>

Legacy pinner availability, constructor, and CPU count.

=item B<min_frequencies()> / B<max_frequencies()> / B<set_min_frequencies($khz)> / B<set_max_frequencies($khz)> / B<reset_frequencies()>

Legacy C<sudo>-based frequency pinning helpers (automatically reset on
C<DESTROY>).

=back

=head1 SEE ALSO

L<Dumbbench>, L<Dumbbench::Baseline>

=cut
