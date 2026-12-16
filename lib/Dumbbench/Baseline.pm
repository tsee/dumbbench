package Dumbbench::Baseline;
use strict;
use warnings;
use Carp ();
use Config ();
use JSON::PP ();

sub _utc_iso8601 {
  my @g = gmtime(time());
  return sprintf('%04d-%02d-%02dT%02d:%02d:%02dZ',
    $g[5] + 1900, $g[4] + 1, $g[3], $g[2], $g[1], $g[0]);
}

sub _read_cpu_model {
  if ($^O eq 'linux' && -r '/proc/cpuinfo') {
    if (open my $fh, '<', '/proc/cpuinfo') {
      while (my $line = <$fh>) {
        if ($line =~ /^model name\s*:\s*(.+?)\s*$/) {
          close $fh;
          return $1;
        }
      }
      close $fh;
    }
  }
  return undef;
}

sub capture_environment {
  my ($bench) = @_;
  my $gov_info;
  if ($bench && $bench->can('cpu_governor_info')) {
    $gov_info = $bench->cpu_governor_info;
  }
  else {
    require Dumbbench::CPUFrequencyPinner;
    $gov_info = Dumbbench::CPUFrequencyPinner->inspect;
  }
  my $turbo = ($gov_info && defined($gov_info->{turbo_enabled}))
    ? ($gov_info->{turbo_enabled} ? JSON::PP::true : JSON::PP::false)
    : undef;
  return {
    perl_version        => sprintf('v%vd', $^V),
    osname              => $^O,
    archname            => $Config::Config{archname},
    cpu_model           => _read_cpu_model(),
    cpu_governor        => $gov_info ? $gov_info->{governor} : undef,
    cpu_scaling_driver  => $gov_info ? $gov_info->{driver} : undef,
    cpu_turbo_enabled   => $turbo,
    perl_hash_seed      => $ENV{PERL_HASH_SEED},
    clock_source        => Dumbbench::_xs_clock_source(),
    clock_resolution_ns => Dumbbench::_xs_clock_resolution_ns(),
    cpu_clock_source    => Dumbbench::_xs_cpu_clock_available(0) ? Dumbbench::_xs_cpu_clock_source(0) : undef,
    cpu_clock_resolution_ns => Dumbbench::_xs_cpu_clock_available(0) ? Dumbbench::_xs_cpu_clock_resolution_ns(0) : undef,
    isolation_mode      => ($bench && $bench->can('isolation')) ? $bench->isolation : 'in_process',
  };
}

sub to_baseline_hashref {
  my ($bench) = @_;
  my %bmarks;
  my $idx = 1;
  for my $inst ($bench->instances) {
    my $res = $inst->result;
    next unless $res;
    my $name = defined($inst->name) ? $inst->name : ('instance_' . $idx);
    $bmarks{$name} = $res->to_hashref;
    $idx++;
  }

  return {
    schema_version    => 1,
    generated_at      => _utc_iso8601(),
    dumbbench_version => $Dumbbench::VERSION,
    environment       => capture_environment($bench),
    config            => {
      warmup_seconds => $bench->warmup_seconds,
      samples        => $bench->samples,
      confidence     => $bench->confidence,
      resamples      => $bench->resamples,
      rope_threshold => $bench->rope_threshold,
      interleaved    => $bench->interleaved ? JSON::PP::true : JSON::PP::false,
    },
    benchmarks        => \%bmarks,
  };
}

sub to_json {
  my ($bench) = @_;
  my $data = to_baseline_hashref($bench);
  return JSON::PP->new->utf8->canonical->pretty->encode($data);
}

sub save_baseline {
  my ($bench, $path) = @_;
  Carp::croak("save_baseline requires a file path") unless defined($path) && length($path);
  open my $fh, '>:raw', $path or Carp::croak("Cannot write baseline '$path': $!");
  print {$fh} to_json($bench);
  close $fh;
  return 1;
}

sub load_baseline {
  my ($path) = @_;
  Carp::croak("load_baseline requires a file path") unless defined($path) && length($path);
  open my $fh, '<:raw', $path or Carp::croak("Cannot read baseline '$path': $!");
  local $/;
  my $raw = <$fh>;
  close $fh;
  my $data = JSON::PP->new->utf8->decode($raw);
  if (ref($data) ne 'HASH' || !defined($data->{schema_version}) || $data->{schema_version} != 1) {
    Carp::croak("Unsupported baseline schema_version in '$path'");
  }
  return $data;
}

sub to_csv {
  my ($bench) = @_;
  my @lines = ("name,estimator,estimate,ci_low,ci_high,ci_method,p05,p50,p95,p99,samples,outliers,lag1_autocorr");
  my $idx = 1;
  for my $inst ($bench->instances) {
    my $res = $inst->result;
    next unless $res;
    my $name = defined($inst->name) ? $inst->name : ('instance_' . $idx);
    $name =~ s/"/""/g;
    my $h = $res->to_hashref;
    my $s = $h->{summary};
    my $q = $s->{quantiles} || {};
    my $d = $h->{diagnostics} || {};
    my $o = $d->{outliers} || {};
    my $ac = defined($d->{lag1_autocorr}) ? $d->{lag1_autocorr} : '';
    push @lines, join(',',
      qq{"$name"},
      $s->{estimator},
      $s->{estimate},
      $s->{ci_low},
      $s->{ci_high},
      $s->{ci_method},
      defined($q->{p05}) ? $q->{p05} : '',
      defined($q->{p50}) ? $q->{p50} : '',
      defined($q->{p95}) ? $q->{p95} : '',
      defined($q->{p99}) ? $q->{p99} : '',
      $res->sample_count,
      defined($o->{total_outliers}) ? $o->{total_outliers} : 0,
      $ac,
    );
    $idx++;
  }
  return join("\n", @lines) . "\n";
}

sub diff_baseline {
  my ($bench, $baseline_or_path, $opts) = @_;
  $opts ||= {};
  my $base = ref($baseline_or_path) eq 'HASH'
    ? $baseline_or_path
    : load_baseline($baseline_or_path);
  my $base_bmarks = $base->{benchmarks} || {};

  my %comparisons;
  my $has_regression = 0;
  my @summary_lines;

  my $idx = 1;
  for my $inst ($bench->instances) {
    my $res = $inst->result;
    next unless $res;
    my $name = defined($inst->name) ? $inst->name : ('instance_' . $idx);
    $idx++;
    next unless exists $base_bmarks->{$name};

    my $b_samples = $base_bmarks->{$name}{raw_samples} || [];
    my $c_samples = $res->raw_samples;
    next unless @$b_samples && @$c_samples;

    my $cmp = Dumbbench::compare_samples($b_samples, $c_samples, {
      baseline       => "$name (baseline)",
      candidate      => "$name (current)",
      paired         => 0,
      estimator      => exists($opts->{estimator})      ? $opts->{estimator}      : $bench->estimator,
      confidence     => exists($opts->{confidence})     ? $opts->{confidence}     : $bench->confidence,
      resamples      => exists($opts->{resamples})      ? $opts->{resamples}      : $bench->resamples,
      trim           => exists($opts->{trim})           ? $opts->{trim}           : $bench->trim,
      rope_threshold => exists($opts->{rope_threshold}) ? $opts->{rope_threshold} : $bench->rope_threshold,
    });
    $comparisons{$name} = $cmp;
    $has_regression = 1 if $cmp->{verdict} eq 'slower';
    push @summary_lines, $cmp->{summary_text};
  }

  return {
    comparisons    => \%comparisons,
    has_regression => $has_regression,
    summary_text   => join("\n", @summary_lines),
  };
}

1;

__END__

=encoding utf8

=head1 NAME

Dumbbench::Baseline - JSON/CSV export and baseline regression comparisons

=head1 SYNOPSIS

  $bench->save_baseline('baseline.json');
  my $diff = $bench->compare_to_baseline('baseline.json');
  die "Regression detected!\n" if $diff->{has_regression};

  print $bench->to_json;
  print $bench->to_csv;

=head1 DESCRIPTION

Serializes L<Dumbbench> runs to C<schema_version = 1> JSON (using core
L<JSON::PP>) and CSV, captures host/clock/CPU-governor environment metadata,
and compares new runs against saved baselines using bootstrap CIs,
Mann-Whitney U, and ROPE thresholds.

=head1 FUNCTIONS

=over 4

=item B<to_baseline_hashref($bench)>

Builds the C<schema_version = 1> data structure containing C<generated_at>,
C<dumbbench_version>, C<environment>, C<config>, and C<benchmarks>.

=item B<to_json($bench)> / B<to_csv($bench)>

Returns canonical pretty-printed JSON or CSV string output.

=item B<save_baseline($bench, $path)> / B<load_baseline($path)>

Writes or reads and validates a C<schema_version = 1> JSON baseline file.

=item B<diff_baseline($bench, $baseline_or_path, \%opts)>

Compares matching benchmark names between C<$bench> and a saved baseline,
returning C<< { comparisons => \%cmp, has_regression => 0|1, summary_text => ... } >>.

=item B<capture_environment($bench)>

Captures C<perl_version>, C<osname>, C<archname>, C<cpu_model>,
C<cpu_governor>, C<cpu_scaling_driver>, C<cpu_turbo_enabled>,
C<perl_hash_seed>, C<clock_source>, C<clock_resolution_ns>, and
C<isolation_mode>.

=back

=head1 ALGORITHMS AND REFERENCES

Baseline comparisons delegate to L<Dumbbench/compare_samples> (unpaired
bootstrap CIs, tie-corrected Mann-Whitney U, and ROPE practical-significance
classification). See L<Dumbbench/ALGORITHMS AND REFERENCES>.

=head1 SEE ALSO

L<Dumbbench>, L<Dumbbench::Report>, L<Dumbbench::CPUFrequencyPinner>

=cut
