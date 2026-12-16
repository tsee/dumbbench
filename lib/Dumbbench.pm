package Dumbbench;
use strict;
use warnings;
use Carp ();
use Config ();
use Time::HiRes ();

our $VERSION = '0.600';

require Exporter;
our @ISA = qw(Exporter);
our @EXPORT = ();
our @EXPORT_OK = qw(black_box);

require XSLoader;
XSLoader::load('Dumbbench', $VERSION);

require Dumbbench::Result;
require Dumbbench::Stats;
require Dumbbench::Instance;

use Params::Util '_INSTANCE';

use Class::XSAccessor {
  getters => [qw(
    target_rel_precision
    target_abs_precision
    initial_runs
    max_iterations
    variability_measure
    started
    outlier_rejection
    subtract_dry_run
    warmup_seconds
    warmup_runs
    samples
    estimator
    confidence
    resamples
    trim
    float
    use_xs_loop
    interleaved
    stopping
    isolation
    rope_threshold
    check_cpu_governor
    track_cpu
    cpu_warnings
  )],
  accessors => [qw(verbosity)],
};


sub new {
  my $proto = shift;
  my $class = ref($proto)||$proto;
  my %args = @_;
  my $self;
  if (not ref($proto)) {
    $self = bless {
      verbosity                  => 0,
      target_rel_precision       => 0.05,
      target_abs_precision       => 0,
      initial_runs               => 20,
      max_iterations             => 10000,
      variability_measure        => 'mad_dev',
      instances                  => [],
      started                    => 0,
      outlier_rejection          => 3,
      subtract_dry_run           => 1,
      warmup_seconds             => 0.2,
      warmup_runs                => undef,
      samples                    => undef,
      estimator                  => 'median',
      confidence                 => 0.95,
      resamples                  => 2000,
      trim                       => 0.05,
      float                      => 0,
      use_xs_loop                => 1,
      interleaved                => 1,
      stopping                   => undef,
      isolation                  => 'in_process',
      rope_threshold             => 0.015,
      check_cpu_governor         => 1,
      track_cpu                  => 1,
      cpu_warnings               => 1,
      _ran_interleaved           => 0,
      _explicit_subtract_dry_run => exists($args{subtract_dry_run}) ? 1 : 0,
      _legacy_stats_mode         => (exists($args{variability_measure}) || exists($args{outlier_rejection})) ? 1 : 0,
      %args,
    } => $class;
  }
  else {
    $self = bless {%$proto, %args} => $class;
    my @inst = $self->instances;
    $self->{instances} = [];
    foreach my $instance (@inst) {
      push @{$self->{instances}}, $instance->new;
    }
  }

  if ($self->isolation eq 'fork') {
    if ($^O eq 'MSWin32' || !$Config::Config{d_fork}) {
      Carp::croak("isolation => 'fork' is not supported on this platform");
    }
  }
  elsif ($self->isolation ne 'in_process') {
    Carp::croak("Invalid isolation mode '" . $self->isolation . "' (expected 'in_process' or 'fork')");
  }

  if (not defined($self->samples) and $self->target_abs_precision <= 0 and $self->target_rel_precision <= 0) {
    Carp::croak("Need either target_rel_precision or target_abs_precision > 0");
  }
  if (not defined($self->samples) and $self->initial_runs < 6) {
    Carp::carp("Number of initial runs is very small (<6). Precision will be off.");
  }

  return $self;
}

sub add_instances {
  my $self = shift;

  if ($self->started) {
    Carp::croak("Can't add instances after the benchmark has been started");
  }
  foreach my $instance (@_) {
    if (not _INSTANCE($instance, 'Dumbbench::Instance')) {
      Carp::croak("Argument to add_instances is not a Dumbbench::Instance");
    }
  }
  push @{$self->{instances}}, @_;
}

sub instances {
  my $self = shift;
  return @{$self->{instances}};
}

sub run {
  my $self = shift;
  Carp::croak("Can't re-run same benchmark instance") if $self->started;
  $self->dry_run_timings if $self->subtract_dry_run;
  $self->run_timings;
}

sub _cpu_scope_for_instance {
  my ($self, $instance) = @_;
  return undef unless $self->track_cpu;
  if ($instance->isa('Dumbbench::Instance::Cmd')) {
    return _xs_cpu_clock_available(2) ? 2 : undef;
  }
  if ($instance->isa('Dumbbench::Instance::PerlSub')
      || $instance->isa('Dumbbench::Instance::PerlEval')) {
    return _xs_cpu_clock_available(0) ? 0 : undef;
  }
  return undef;
}

sub _new_cpu_accum {
  my ($self, $instance, $dry) = @_;
  return undef if $dry;
  my $scope = $self->_cpu_scope_for_instance($instance);
  return undef unless defined $scope;
  return {
    scope               => $scope,
    clock_source        => _xs_cpu_clock_source($scope),
    clock_resolution_ns => _xs_cpu_clock_resolution_ns($scope),
    total_wall          => 0.0,
    total_cpu           => 0.0,
    total_user          => 0.0,
    total_sys           => 0.0,
    have_user_sys       => 1,
    count               => 0,
  };
}

sub _measure_one {
  my ($self, $instance, $dry, $accum) = @_;
  if (!$dry && $self->isolation eq 'fork') {
    pipe(my $rfh, my $wfh) or Carp::croak("pipe failed: $!");
    my $pid = fork();
    if (!defined $pid) {
      close $rfh;
      close $wfh;
      Carp::croak("fork failed: $!");
    }
    if ($pid == 0) {
      close $rfh;
      my $scope = $accum ? $accum->{scope} : undef;
      my @c0 = defined($scope) ? _xs_cpu_now($scope) : ();
      my $w0 = _xs_clock_now();
      my $t  = $instance->single_run();
      my $w1 = _xs_clock_now();
      my @c1 = (defined($scope) && @c0) ? _xs_cpu_now($scope) : ();
      my $dw = $w1 - $w0;
      my ($dc, $du, $ds) = ('', '', '');
      if (@c0 && @c1) {
        $dc = $c1[0] - $c0[0];
        $dc = 0.0 if $dc < 0.0;
        if (defined($c0[1]) && defined($c1[1]) && defined($c0[2]) && defined($c1[2])) {
          $du = $c1[1] - $c0[1]; $du = 0.0 if $du < 0.0;
          $ds = $c1[2] - $c0[2]; $ds = 0.0 if $ds < 0.0;
        }
      }
      print {$wfh} "$t\t$dw\t$dc\t$du\t$ds\n";
      close $wfh;
      CORE::exit(0);
    }
    close $wfh;
    my $line = <$rfh>;
    close $rfh;
    waitpid($pid, 0);
    Carp::croak("forked child did not return a timing") unless defined $line;
    chomp $line;
    my ($t, $dw, $dc, $du, $ds) = split(/\t/, $line, -1);
    if ($accum && defined($dw) && length($dw) && defined($dc) && length($dc)) {
      $accum->{total_wall} += $dw;
      $accum->{total_cpu}  += $dc;
      $accum->{count}++;
      if (defined($du) && length($du) && defined($ds) && length($ds)) {
        $accum->{total_user} += $du;
        $accum->{total_sys}  += $ds;
      }
      else {
        $accum->{have_user_sys} = 0;
      }
    }
    return 0.0 + $t;
  }

  if ($accum) {
    my $scope = $accum->{scope};
    my @c0 = _xs_cpu_now($scope);
    my $w0 = _xs_clock_now();
    my $t  = $dry ? $instance->single_dry_run() : $instance->single_run();
    my $w1 = _xs_clock_now();
    my @c1 = @c0 ? _xs_cpu_now($scope) : ();
    if (@c0 && @c1) {
      my $dw = $w1 - $w0;
      my $dc = $c1[0] - $c0[0];
      $dc = 0.0 if $dc < 0.0;
      $accum->{total_wall} += $dw;
      $accum->{total_cpu}  += $dc;
      $accum->{count}++;
      if (defined($c0[1]) && defined($c1[1]) && defined($c0[2]) && defined($c1[2])) {
        my $du = $c1[1] - $c0[1]; $du = 0.0 if $du < 0.0;
        my $ds = $c1[2] - $c0[2]; $ds = 0.0 if $ds < 0.0;
        $accum->{total_user} += $du;
        $accum->{total_sys}  += $ds;
      }
      else {
        $accum->{have_user_sys} = 0;
      }
    }
    return $t;
  }

  return $dry ? $instance->single_dry_run() : $instance->single_run();
}

sub _prepare_instance {
  my ($self, $instance) = @_;
  if ($instance->can('use_xs_loop')) {
    $instance->use_xs_loop($self->use_xs_loop);
  }
  $self->_run_warmup($instance, 0);
  if ($instance->can('calibrate_batch') && !$instance->batch_fit) {
    $instance->calibrate_batch();
  }
}

sub _finalize_instance_v2 {
  my ($self, $instance, $timings, $hit_max, $accum) = @_;
  my $n = scalar(@$timings);
  my $stats = Dumbbench::Stats->new(data => $timings);
  my $se = ($n > 1) ? ($stats->std_dev / sqrt($n)) : 0.0;
  my $result = $self->_build_result_v2($instance, $timings, 0, $stats->mean, $se, $n, $hit_max, $accum);
  $instance->{timings} = $timings;
  if (defined($instance->dry_result) && $self->_should_dry_run($instance)) {
    my $sub = $result - $instance->dry_result;
      if ($sub->raw_number > 0) {
        $sub->{_dbr_v2} = $result->{_dbr_v2};
        $sub->{_dbr_nsamples} = $result->{_dbr_nsamples};
        $result = $sub;
      }
    else {
      push @{$result->warnings}, 'Dry-run subtraction produced non-positive timing; keeping unsubtracted estimate';
    }
  }
  $instance->result($result);
}

sub _collect_interleaved {
  my ($self, $instances, $n_per_instance, $accums) = @_;
  my %buf = map { $_ => [] } (0 .. $#$instances);
  for my $blk (0 .. $n_per_instance - 1) {
    my @order = ($blk % 2 == 0) ? (0 .. $#$instances) : reverse(0 .. $#$instances);
    for my $idx (@order) {
      my $ac = $accums ? $accums->[$idx] : undef;
      push @{$buf{$idx}}, $self->_measure_one($instances->[$idx], 0, $ac);
    }
  }
  $self->{_ran_interleaved} = (@$instances >= 2) ? 1 : 0;
  return map { $buf{$_} } (0 .. $#$instances);
}

sub _estimate_two_stage_n {
  my ($self, $pilot) = @_;
  return $self->initial_runs if @$pilot < 2;
  require Statistics::CaseResampling;
  my $stats = Dumbbench::Stats->new(data => $pilot);
  my $med = $stats->median;
  my $sd  = $stats->mad_dev;
  $sd = $stats->std_dev if $sd <= 0;
  my $target = 0;
  if ($self->target_abs_precision > 0) {
    $target = $self->target_abs_precision;
  }
  if ($self->target_rel_precision > 0 && $med > 0) {
    my $rel_t = $self->target_rel_precision * $med;
    $target = ($target > 0 && $target < $rel_t) ? $target : $rel_t;
  }
  my $n_req = $self->initial_runs;
  if ($target > 0 && $sd > 0) {
    my $z = Statistics::CaseResampling::alpha_to_nsigma(1.0 - $self->confidence);
    my $est = int(($z * $sd / $target) ** 2 + 0.999999);
    $n_req = $est if $est > $n_req;
  }
  $n_req = $self->max_iterations if $n_req > $self->max_iterations;
  $n_req = 1 if $n_req < 1;
  return $n_req;
}

sub run_timings {
  my $self = shift;
  $self->{started} = 1;
  my @todo = grep { !$_->result } $self->instances;
  return unless @todo;

  my $mode = $self->stopping;
  if (!defined $mode) {
    if (defined $self->samples) {
      $mode = 'fixed';
    }
    elsif ($self->{_legacy_stats_mode}) {
      $mode = 'legacy';
    }
    else {
      $mode = 'two_stage';
    }
  }

  if ($mode eq 'fixed' || defined($self->samples)) {
    my $n = defined($self->samples) ? $self->samples : $self->initial_runs;
    $self->_prepare_instance($_) for @todo;
    my @accums = map { $self->_new_cpu_accum($_, 0) } @todo;
    if ($self->interleaved && @todo >= 2) {
      my @lists = $self->_collect_interleaved(\@todo, $n, \@accums);
      for my $i (0 .. $#todo) {
        $self->_finalize_instance_v2($todo[$i], $lists[$i], 0, $accums[$i]);
      }
    }
    else {
      for my $i (0 .. $#todo) {
        my @timings;
        push @timings, $self->_measure_one($todo[$i], 0, $accums[$i]) for (1 .. $n);
        $self->_finalize_instance_v2($todo[$i], \@timings, 0, $accums[$i]);
      }
    }
    return;
  }

  if ($mode eq 'two_stage') {
    my $n_pilot = $self->initial_runs;
    my $n_req = $n_pilot;
    for my $inst (@todo) {
      $self->_prepare_instance($inst);
      my @pilot;
      push @pilot, $self->_measure_one($inst, 0) for (1 .. $n_pilot);
      $inst->pilot_runs($n_pilot);
      my $req = $self->_estimate_two_stage_n(\@pilot);
      $n_req = $req if $req > $n_req;
    }
    my $hit_max = ($n_req >= $self->max_iterations) ? 1 : 0;
    my @accums = map { $self->_new_cpu_accum($_, 0) } @todo;
    if ($self->interleaved && @todo >= 2) {
      my @lists = $self->_collect_interleaved(\@todo, $n_req, \@accums);
      for my $i (0 .. $#todo) {
        $self->_finalize_instance_v2($todo[$i], $lists[$i], $hit_max, $accums[$i]);
      }
    }
    else {
      for my $i (0 .. $#todo) {
        my @timings;
        push @timings, $self->_measure_one($todo[$i], 0, $accums[$i]) for (1 .. $n_req);
        $self->_finalize_instance_v2($todo[$i], \@timings, $hit_max, $accums[$i]);
      }
    }
    return;
  }

  foreach my $instance (@todo) {
    $self->_run($instance);
  }
}

sub _should_dry_run {
  my ($self, $instance) = @_;
  return 0 unless $self->subtract_dry_run;
  return 1 if $self->{_explicit_subtract_dry_run};
  return 1 if $instance->isa('Dumbbench::Instance::Cmd');
  if ($instance->can('dry_run_code') && defined($instance->dry_run_code)) {
    return 1;
  }
  return 0 if $instance->isa('Dumbbench::Instance::PerlSub') || $instance->isa('Dumbbench::Instance::PerlEval');
  return 1;
}

sub dry_run_timings {
  my $self = shift;
  $self->{started} = 1;

  foreach my $instance ($self->instances) {
    next if $instance->dry_result;
    next unless $self->_should_dry_run($instance);
    $self->_run($instance, 'dry');
  }
}

sub _run_warmup {
  my ($self, $instance, $dry) = @_;
  my $w_runs = $self->warmup_runs;
  if (defined $w_runs) {
    for (1 .. $w_runs) {
      $dry ? $instance->single_dry_run() : $instance->single_run();
    }
    return;
  }

  my $w_sec = $self->warmup_seconds;
  return if !defined($w_sec) || $w_sec <= 0;

  # Do not consume scripted samples from custom/synthetic instances unless warmup_runs is explicit
  my $is_builtin = $instance->isa('Dumbbench::Instance::PerlSub')
                || $instance->isa('Dumbbench::Instance::PerlEval')
                || $instance->isa('Dumbbench::Instance::Cmd');
  if (!$is_builtin) {
    return;
  }

  if ($dry) {
    $instance->single_dry_run() for 1..3;
    return;
  }

  my $max_w = $instance->isa('Dumbbench::Instance::Cmd') ? 5 : 2000;
  my $t_end = Dumbbench::_xs_clock_now() + $w_sec;
  my $cnt = 0;
  while ($cnt < $max_w) {
    $instance->single_run();
    $cnt++;
    last if Dumbbench::_xs_clock_now() >= $t_end;
  }
}

sub _build_result_v2 {
  my ($self, $instance, $timings, $dry, $legacy_mean, $legacy_sigma, $n_good, $hit_max, $accum) = @_;
  require Statistics::CaseResampling;

  my $n = scalar(@$timings);
  my $med = Statistics::CaseResampling::median($timings);
  my $mn  = Statistics::CaseResampling::mean($timings);
  my $tm  = Statistics::CaseResampling::trimmed_mean($timings, $self->trim);

  my $ci = Statistics::CaseResampling::bootstrap_ci($timings, {
    estimator  => $self->estimator,
    method     => 'auto',
    confidence => $self->confidence,
    resamples  => $self->resamples,
    trim       => $self->trim,
  });
  $ci->{confidence} = $self->confidence;

  my $qs = Statistics::CaseResampling::quantiles($timings, [0.05, 0.25, 0.50, 0.75, 0.95, 0.99]);
  my $qhash = {
    p05 => $qs->[0],
    p25 => $qs->[1],
    p50 => $qs->[2],
    p75 => $qs->[3],
    p95 => $qs->[4],
    p99 => $qs->[5],
  };

  my $outliers = Dumbbench::Stats::classify_outliers($timings);
  my $autocorr = Dumbbench::Stats::lag1_autocorr($timings);
  my $mm       = Dumbbench::Stats::multimodality_check($timings);
  my $bfit     = $instance->can('batch_fit') ? $instance->batch_fit : undef;

  my @warnings;
  if ($bfit && defined($bfit->{linear_ok}) && !$bfit->{linear_ok}) {
    push @warnings, sprintf(
      'Non-linear batch scaling detected (R^2=%.4f, max_rel_per_iter_residual=%.3f)',
      $bfit->{r_squared}, $bfit->{max_rel_per_iter_residual}
    );
  }
  if ($outliers && $outliers->{total_pct} > 10.0) {
    push @warnings, sprintf(
      'Elevated outlier rate: %.1f%% (%d of %d samples)',
      $outliers->{total_pct}, $outliers->{total_outliers}, $n
    );
  }
  if (defined($autocorr) && abs($autocorr) > 0.35) {
    push @warnings, sprintf(
      'Lag-1 autocorrelation %.3f suggests drift or thermal throttling',
      $autocorr
    );
  }
  if ($mm && $mm->{is_multimodal}) {
    push @warnings, sprintf(
      'Multimodal timing distribution detected (BC=%.3f)',
      $mm->{bimodality_coeff}
    );
  }
  if ($ci->{method} eq 'bca_fallback_percentile') {
    push @warnings, 'BCa jackknife variance collapsed; fell back to percentile bootstrap';
  }
  if ($hit_max) {
    push @warnings, 'Reached maximum number of iterations before target precision';
  }

  my $cpu_info;
  if (!$dry && $accum && $accum->{count} > 0 && $accum->{total_wall} > 0) {
    my $est = $ci->{estimate};
    my $ratio = $accum->{total_cpu} / $accum->{total_wall};
    my $cpu_est = $est * $ratio;
    my ($u_est, $s_est);
    if ($accum->{have_user_sys} && $accum->{total_cpu} > 0) {
      $u_est = $cpu_est * ($accum->{total_user} / $accum->{total_cpu});
      $s_est = $cpu_est * ($accum->{total_sys}  / $accum->{total_cpu});
    }
    elsif ($accum->{have_user_sys}) {
      $u_est = 0.0;
      $s_est = 0.0;
    }
    my @scope_names = qw(thread process children);
    $cpu_info = {
      cpu_time                => $cpu_est,
      user_time               => $u_est,
      sys_time                => $s_est,
      cpu_ratio               => $ratio,
      scope                   => $scope_names[$accum->{scope}] || 'thread',
      clock_source            => $accum->{clock_source},
      clock_resolution_ns     => $accum->{clock_resolution_ns},
      total_wall_time         => $accum->{total_wall},
      total_cpu_time          => $accum->{total_cpu},
    };
    my $res_sec = ($accum->{clock_resolution_ns} || 0) * 1e-9;
    if ($self->cpu_warnings
        && !$instance->isa('Dumbbench::Instance::Cmd')
        && $accum->{total_wall} >= 0.05
        && $accum->{total_wall} >= 5.0 * $res_sec
        && $ratio < 0.50) {
      push @warnings, sprintf(
        'Low CPU utilization (%.0f%% of wall time); benchmark may be I/O-bound, sleeping, or experiencing CPU contention',
        $ratio * 100.0
      );
    }
  }

  my $v2 = {
    estimator     => $self->estimator,
    raw_samples   => [@$timings],
    sample_count  => $n,
    median        => $med,
    mean          => $mn,
    trimmed_mean  => $tm,
    ci            => $ci,
    quantiles     => $qhash,
    outliers      => $outliers,
    autocorr      => $autocorr,
    multimodality => $mm,
    batch_fit     => $bfit,
    cpu           => $cpu_info,
    warnings      => \@warnings,
  };

  my ($rep_timing, $rep_unc, $rep_n);
  if ($self->{_legacy_stats_mode} || $dry) {
    $rep_timing = $legacy_mean;
    $rep_unc    = $legacy_sigma;
    $rep_n      = $n_good;
  }
  else {
    my $est = $ci->{estimate};
    my $hi_err = $ci->{ci_high} - $est;
    my $lo_err = $est - $ci->{ci_low};
    $rep_timing = $est;
    $rep_unc    = ($hi_err > $lo_err) ? $hi_err : $lo_err;
    $rep_n      = $n;
  }

  return Dumbbench::Result->new(
    timing      => $rep_timing,
    uncertainty => $rep_unc,
    nsamples    => $rep_n,
    v2          => $v2,
  );
}

sub _run {
  my $self = shift;
  my $instance = shift;
  my $dry = shift;

  my $name = $instance->_name_prefix;

  # for overriding in case of dry-run mode
  my $V = $self->verbosity || 0;
  my $initial_timings = $self->initial_runs;
  my $abs_precision = $self->target_abs_precision;
  my $rel_precision = $self->target_rel_precision;
  my $max_iterations = $self->max_iterations;

  if ($dry) {
    $V--; $V = 0 if $V < 0;
    $initial_timings *= 5;
    $abs_precision    = 0;
    $rel_precision   /= 2;
    $max_iterations  *= 10;
  }

  if (!$dry && $instance->can('use_xs_loop')) {
    $instance->use_xs_loop($self->use_xs_loop);
  }

  print "${name}Running initial timing for warming up the cache...\n" if $V;
  $self->_run_warmup($instance, $dry);

  if (!$dry && $instance->can('calibrate_batch') && !$instance->batch_fit) {
    $instance->calibrate_batch();
  }

  my $n_loop_cnt = $dry ? 0 : 0;
  my @timings;
  print "${name}Running $initial_timings initial timings...\n" if $V;
  foreach (1..$initial_timings) {
    print "${name}Running timing $_...\n" if $V > 1;
    push @timings, $self->_measure_one($instance, $dry);
  }

  print "${name}Iterating until target precision reached...\n" if $V;

  my $stats = Dumbbench::Stats->new(data => \@timings);
  my $sigma;
  my $mean;

#My mental model for the distribution was Gauss+outliers.
#If my expectation is correct, the following algorithm should produce a reasonable EV +/- uncertainty:
#1) Calc. median of the whole distribution.
#2) Calculate the median-absolute deviation from the whole distribution (MAD, see wikipedia). It needs rescaling to become a measure of variability that is robust against outliers.
#(The MAD will be our initial guess for a "sigma")
#3) Reject the samples that are outside $median +/- $n*$MAD.
#I was expecting several high outliers but few lows. An ordinary truncated mean or the like would be unsuitable for removing the outliers in such a case since you'd get a significant upward bias of your EV.
#By using the median as the initial guess, we keep the initial bias to a minimum. The MAD will be similarly unaffected by outliers AND the asymmetry.
#Thus cutting the tails won't blow up the bias too strongly (hopefully).
#4) Calculate mean & MAD/sqrt($n) of the remaining distribution. These are our EV and uncertainty on the mean.

  my $n_good = 0;
  my $variability_measure = $self->variability_measure;
  while (1) {
    my ($good, $outliers) = $stats->filter_outliers(
      variability_measure => $variability_measure,
      nsigma_outliers     => $self->outlier_rejection,
    );

    $n_good = @$good;

    if (not $n_good and @timings >= $max_iterations) {
      $mean = 0; $sigma = 0;
      last;
    }

    if ($n_good) {
      my $new_stats = Dumbbench::Stats->new(data => $good);
      $sigma = $new_stats->$variability_measure() / sqrt($n_good);
      $mean = $new_stats->mean();

      # stop condition
      my $need_iter = 0;
      if ($rel_precision > 0) {
        my $rel = $sigma/$mean;
        print "${name}Reached relative precision $rel (neeed $rel_precision).\n" if $V > 1;
        $need_iter++ if $rel > $rel_precision;
      }
      if ($abs_precision > 0) {
        print "${name}Reached absolute precision $sigma (neeed $abs_precision).\n" if $V > 1;
        $need_iter++ if $sigma > $abs_precision;
      }
      if ($n_good < $initial_timings) {
        $need_iter++;
      }
      last if not $need_iter or @timings >= $max_iterations;
    }

    # progressively run more new timings in one go. Otherwise,
    # we start to stall on the O(n*log(n)) complexity of the median.
    my $n = List::Util::min( $max_iterations - @timings, List::Util::max(1, @timings*0.05) );
    push @timings, ($dry ? $instance->single_dry_run() : $instance->single_run()) for 1..$n;
  } # end while more data required

  my $hit_max = (@timings >= $max_iterations) ? 1 : 0;
  if ($hit_max and not $dry) {
    print "${name}Reached maximum number of iterations. Stopping. Precision not reached.\n";
  }

  # rescale sigma
  # This is necessary since by cutting everything outside of n-sigma,
  # we artificially reduce the variability of the main distribution.
  if ($self->outlier_rejection) {
    # TODO implement
  }

  my $result = $self->_build_result_v2($instance, \@timings, $dry, $mean, $sigma, $n_good, $hit_max);

  if ($dry) {
    $instance->{dry_timings} = \@timings;
    $instance->dry_result($result);
  }
  else {
    $instance->{timings} = \@timings;
    if (defined $instance->dry_result and $self->_should_dry_run($instance)) {
      my $sub = $result - $instance->dry_result;
      if ($sub->raw_number > 0 || $self->{_legacy_stats_mode}) {
        $sub->{_dbr_v2} = $result->{_dbr_v2};
        $sub->{_dbr_nsamples} = $result->{_dbr_nsamples};
        $result = $sub;
      }
      else {
        push @{$result->warnings}, 'Dry-run subtraction produced non-positive timing; keeping unsubtracted estimate';
      }
    }
    $instance->result($result);
  }
}

sub summary_table {
  my ($self, $opts) = @_;
  require Dumbbench::Report;
  return Dumbbench::Report::summary_table($self, $opts);
}

sub markdown_table {
  my ($self, $opts) = @_;
  require Dumbbench::Report;
  return Dumbbench::Report::markdown_table($self, $opts);
}

sub scaling {
  my ($class_or_self, %args) = @_;
  require Dumbbench::Scaling;
  return Dumbbench::Scaling->new(%args);
}

sub cpu_governor_info {
  my ($self, $opts) = @_;
  $opts ||= {};
  require Dumbbench::CPUFrequencyPinner;
  if (exists $opts->{base_path}) {
    return Dumbbench::CPUFrequencyPinner->inspect($opts);
  }
  if (!$self->{_cpu_governor_info}) {
    $self->{_cpu_governor_info} = Dumbbench::CPUFrequencyPinner->inspect($opts);
  }
  return $self->{_cpu_governor_info};
}

sub environment_warnings {
  my ($self, $opts) = @_;
  $opts ||= {};
  my $check = exists($opts->{check_cpu_governor})
    ? $opts->{check_cpu_governor}
    : $self->check_cpu_governor;
  return [] unless $check;
  my $info = $self->cpu_governor_info($opts);
  return ($info && ref($info->{warnings}) eq 'ARRAY')
    ? [@{$info->{warnings}}]
    : [];
}

sub to_json {
  my ($self) = @_;
  require Dumbbench::Baseline;
  return Dumbbench::Baseline::to_json($self);
}

sub to_csv {
  my ($self) = @_;
  require Dumbbench::Baseline;
  return Dumbbench::Baseline::to_csv($self);
}

sub save_baseline {
  my ($self, $path) = @_;
  require Dumbbench::Baseline;
  return Dumbbench::Baseline::save_baseline($self, $path);
}

sub compare_to_baseline {
  my ($self, $baseline_or_path, $opts) = @_;
  require Dumbbench::Baseline;
  return Dumbbench::Baseline::diff_baseline($self, $baseline_or_path, $opts);
}

sub report {
  my ( $self, $raw, $options ) = @_;
  $options ||= {};
  Carp::carp( "The second option to report was not a hash ref" )
    unless ref $options eq ref {};

  if (not $raw and $options->{table}) {
    require Dumbbench::Report;
    Dumbbench::Report::print_summary($self, $options);
    return;
  }

  foreach my $instance ($self->instances) {
    my $result = $instance->result;
    my $use_float = exists($options->{float}) ? $options->{float} : $self->float;
    my $result_str = $use_float ? unscientific_notation($result) : "$result";

    if (not $raw) {
      my $mean = $result->raw_number;
      my $sigma = $result->raw_error->[0];
      my $name = $instance->_name_prefix;
      my $n_out = scalar(@{$instance->timings}) - $result->nsamples;
      if ($n_out == 0 && $result->can('outliers') && $result->outliers && defined($result->outliers->{total_outliers})) {
        $n_out = $result->outliers->{total_outliers};
      }
      printf(
        "%sRan %u iterations (%u outliers).\n",
        $name,
        scalar(@{$instance->timings}),
        $n_out
      );
      printf(
        "%sRounded run time per iteration (seconds): %s (%.1f%%)\n",
        $name,
        $result_str,
        $sigma/$mean*100
      );
      if ($self->verbosity) {
        printf("%sRaw:                            $mean +/- $sigma\n", $name);
      }
    }
    else {
      print $result_str, "\n";
    }
  }
}

sub box_plot {
  my $self = shift;
  require Dumbbench::BoxPlot;

  return Dumbbench::BoxPlot->new($self);
}

sub unscientific_notation {
  sprintf( "%f %s %f", split( / /, $_[0] ) );
}

sub compare_samples {
  my ($a_aref, $b_aref, $opts) = @_;
  $opts ||= {};
  require Statistics::CaseResampling;

  my $paired    = $opts->{paired} ? 1 : 0;
  my $estimator = defined($opts->{estimator})  ? $opts->{estimator}  : 'median';
  my $conf      = defined($opts->{confidence}) ? $opts->{confidence} : 0.95;
  my $resamples = defined($opts->{resamples})  ? $opts->{resamples}  : 2000;
  my $trim      = defined($opts->{trim})       ? $opts->{trim}       : 0.05;
  my $rope      = defined($opts->{rope_threshold}) ? $opts->{rope_threshold} : 0.015;

  my $cmp = Statistics::CaseResampling::compare_samples_bootstrap($a_aref, $b_aref, {
    paired     => $paired,
    estimator  => $estimator,
    confidence => $conf,
    resamples  => $resamples,
    trim       => $trim,
  });
  my $mw = Dumbbench::Stats::mann_whitney_u($a_aref, $b_aref);

  my $ratio = $cmp->{ratio};
  my $lo = $ratio->{ci_low};
  my $hi = $ratio->{ci_high};
  my $verdict;
  if ($hi < 1.0 - $rope) {
    $verdict = 'faster';
  }
  elsif ($lo > 1.0 + $rope) {
    $verdict = 'slower';
  }
  elsif ($lo >= 1.0 - $rope && $hi <= 1.0 + $rope) {
    $verdict = 'equivalent';
  }
  else {
    $verdict = 'inconclusive';
  }

  my $pct_change = ($ratio->{estimate} - 1.0) * 100.0;
  my $b_name = defined($opts->{baseline})  ? $opts->{baseline}  : 'baseline';
  my $c_name = defined($opts->{candidate}) ? $opts->{candidate} : 'candidate';
  my $summary_text = sprintf(
    '%s vs %s: %+.2f%% (ratio %.4f [%.4f, %.4f], MWU p=%.4g) -> %s (ROPE +/-%.1f%%)',
    $c_name, $b_name, $pct_change,
    $ratio->{estimate}, $lo, $hi, $mw->{p_value},
    $verdict, $rope * 100.0
  );

  return {
    baseline       => $b_name,
    candidate      => $c_name,
    paired         => $paired,
    rope_threshold => $rope,
    verdict        => $verdict,
    pct_change     => $pct_change,
    ratio          => $ratio,
    diff           => $cmp->{diff},
    mann_whitney   => $mw,
    summary_text   => $summary_text,
  };
}

sub _resolve_compare_arg {
  my ($self, $arg, $fallback_name) = @_;
  if (ref($arg) eq 'ARRAY') {
    return ($arg, $fallback_name);
  }
  if (_INSTANCE($arg, 'Dumbbench::Instance')) {
    my $res = $arg->result;
    Carp::croak("Instance has no result yet; call run() first") unless $res;
    my $samples = (@{$res->raw_samples}) ? $res->raw_samples : ($arg->timings || []);
    return ($samples, defined($arg->name) ? $arg->name : $fallback_name);
  }
  if (_INSTANCE($arg, 'Dumbbench::Result')) {
    return ($arg->raw_samples, $fallback_name);
  }
  if (!ref($arg) && defined($arg)) {
    for my $inst ($self->instances) {
      if (defined($inst->name) && $inst->name eq $arg) {
        return $self->_resolve_compare_arg($inst, $arg);
      }
    }
    Carp::croak("No benchmark instance named '$arg'");
  }
  Carp::croak("Invalid argument to compare()");
}

sub compare {
  my ($self, $inst_a, $inst_b, $opts) = @_;
  $opts ||= {};
  my ($a_samples, $a_name) = $self->_resolve_compare_arg($inst_a, 'A');
  my ($b_samples, $b_name) = $self->_resolve_compare_arg($inst_b, 'B');

  my $paired = exists($opts->{paired})
    ? ($opts->{paired} ? 1 : 0)
    : (($self->{_ran_interleaved} && scalar(@$a_samples) == scalar(@$b_samples)) ? 1 : 0);

  return compare_samples($a_samples, $b_samples, {
    baseline       => $a_name,
    candidate      => $b_name,
    paired         => $paired,
    estimator      => exists($opts->{estimator})      ? $opts->{estimator}      : $self->estimator,
    confidence     => exists($opts->{confidence})     ? $opts->{confidence}     : $self->confidence,
    resamples      => exists($opts->{resamples})      ? $opts->{resamples}      : $self->resamples,
    trim           => exists($opts->{trim})           ? $opts->{trim}           : $self->trim,
    rope_threshold => exists($opts->{rope_threshold}) ? $opts->{rope_threshold} : $self->rope_threshold,
  });
}

1;

__END__

=head1 NAME

Dumbbench - More reliable benchmarking with the least amount of thinking

=head1 SYNOPSIS

Command line interface: (See C<dumbbench --help> or C<perldoc dumbbench>)

  dumbbench --summary --name=index --code='index($s, "hij")' \
                      --name=regex --code='$s =~ /hij/'

Or benchmarking an external command:

  dumbbench -p 0.005 -- ./testprogram --testprogramoption

Legacy CLI output:

  cmd: Ran 23 iterations (3 outliers).
  cmd: Rounded run time per iteration (seconds): 9.519e-01 +/- 3.7e-03 (0.4%)

As a module (Quick Start):

  use Dumbbench qw(black_box);

  my $bench = Dumbbench->new(
    samples        => 50,
    warmup_seconds => 0.2,
  );
  $bench->add_instances(
    Dumbbench::Instance::PerlSub->new(name => 'fast', code => sub { black_box(1 + 1) }),
    Dumbbench::Instance::PerlSub->new(name => 'slow', code => sub { black_box(join ',', 1..100) }),
  );
  $bench->run;
  print $bench->summary_table;

Or using precision-driven two-stage stopping:

  my $bench = Dumbbench->new(
    target_rel_precision => 0.005, # seek ~0.5%
    initial_runs         => 20,    # pilot size
  );
  $bench->add_instances(
    Dumbbench::Instance::Cmd->new(name => 'fork', command => [qw(perl -e 'something')]),
    Dumbbench::Instance::PerlEval->new(name => 'eval', code => 'for(1..1e7){something}'),
    Dumbbench::Instance::PerlSub->new(name => 'sub', code => sub {for(1..1e7){something}}),
  );
  # (Note: Comparing external commands with in-process evals/subs probably isn't meaningful)
  $bench->run;
  $bench->report;

=head1 DESCRIPTION

This module attempts to implement reasonably robust benchmarking with
little extra effort and expertise required from the user. That is to say,
benchmarking using this module is likely an improvement over

  time some-command --to --benchmark

or

  use Benchmark qw/timethis/;
  timethis(1000, 'system("some-command", ...)');

C<Dumbbench> uses native C/XS monotonic wallclock timers
(C<clock_gettime(CLOCK_MONOTONIC)>, C<mach_absolute_time>, or
C<QueryPerformanceCounter>) and an XS C<call_sv> timing loop with explicit
warmup, calibrated batching, interleaved block execution, and non-parametric
bootstrap/exact confidence intervals.

=head1 EXPORTS

Nothing is exported by default.

=head2 black_box

  use Dumbbench qw(black_box);
  my $x = black_box($val);

An opaque XS identity sink that prevents constant folding or dead-code
elimination while preserving scalar, list, and void context.

=head1 METHODS

In addition to the methods listed here, there are read-only
accessors for all named arguments of the constructor
(which are also object attributes).

=head2 new

Constructor that takes named arguments (showing defaults):

B<Basic / Precision Options:>

  verbosity            => 0,         # 0, 1, or 2
  samples              => undef,     # fixed sample budget (overrides two-stage precision stopping)
  target_rel_precision => 0.05,      # 5% target relative precision
  target_abs_precision => 0,         # target absolute precision in seconds (0 = disabled)
  initial_runs         => 20,        # pilot / minimum runs in precision mode
  max_iterations       => 10000,     # hard maximum iterations
  float                => 0,         # format report() numbers as decimals instead of sci-notation

B<Measurement & Statistical Options (0.600+):>

  warmup_seconds       => 0.2,       # warmup window in seconds before calibration/measurement
  warmup_runs          => undef,     # explicit warmup iteration count (overrides warmup_seconds)
  estimator            => 'median',  # 'median', 'mean', or 'trimmed_mean'
  confidence           => 0.95,      # confidence interval level (0 < c < 1)
  resamples            => 2000,      # bootstrap resamples for CI / compare()
  trim                 => 0.05,      # trim fraction for 'trimmed_mean'
  rope_threshold       => 0.015,     # +/-1.5% ROPE practical-significance band for compare()
  interleaved          => 1,         # alternate blocks (A, B, B, A...) when >= 2 instances
  stopping             => undef,     # 'fixed', 'two_stage', or 'legacy'
  isolation            => 'in_process', # 'in_process' or 'fork' (Unix d_fork only)
  use_xs_loop          => 1,         # use XS call_sv loop in PerlSub
  check_cpu_governor   => 1,         # inspect Linux CPU governor/turbo for warnings
  track_cpu            => 1,         # track aggregate CPU time alongside wall time
  cpu_warnings         => 1,         # warn when CPU utilization is low (<50% of wall time)
  subtract_dry_run     => 1,         # enabled for Cmd; auto-skipped for PerlSub/PerlEval unless explicit

B<Legacy Mode Options:>

  variability_measure  => 'mad_dev', # 'mad_dev', 'mad', or 'std_dev'
  outlier_rejection    => 3,         # MAD/sigma threshold (0 disables rejection)

Passing C<variability_measure> or C<outlier_rejection> explicitly activates
legacy v1 truncated-MAD estimation for backward compatibility.

=head2 add_instances

Takes one or more instances of subclasses of L<Dumbbench::Instance>
as argument. Each of those is one I<benchmark>. By default
(C<< interleaved => 1 >>), when two or more instances are run under C<fixed> or
C<two_stage> mode, their batches are executed in alternating/mirrored blocks
(C<A, B, B, A, ...>) to cancel environmental drift and enable paired A/B
comparisons.

Right now, there are the following C<Dumbbench::Instance> implementations:

=over

=item *

L<Dumbbench::Instance::Cmd> for running/benchmarking external commands.

=item *

L<Dumbbench::Instance::PerlEval> for running/benchmarking Perl code in this same
process using C<eval>.

=item *

L<Dumbbench::Instance::PerlSub> for running/benchmarking Perl code in this same
process using a subroutine reference.

=back

You probably want to pass a C<name> parameter to the C<new> method of each
L<Dumbbench::Instance> subclass. That will make clearer in C<report> and
C<summary_table> output which line corresponds to which instance passed.

=head2 run

Runs the dry-run (when applicable) and benchmark measurement pipeline.

=head2 report

  $bench->report($raw, \%opts);

Prints a report about the benchmark results. When C<$raw> is false and
C<< $opts->{table} >> is true, delegates to L<Dumbbench::Report/print_summary>.
Otherwise prints the traditional per-instance summary (or raw C<mean +/- err>
lines when C<$raw> is true). C<< $opts->{float} >> overrides decimal formatting.

=head2 summary_table

  my $text = $bench->summary_table(\%opts);

Returns a formatted terminal summary table with estimates, 95% CIs, C<p95>,
outlier counts, sparkline histograms, pairwise comparisons (when >= 2
instances), and conditional diagnostic/environment warnings. See
L<Dumbbench::Report>.

=head2 markdown_table

  my $md = $bench->markdown_table(\%opts);

Returns a GitHub Flavored Markdown table with pairwise comparisons and
warnings. See L<Dumbbench::Report>.

=head2 scaling

  my $s = Dumbbench->scaling(sizes => [10, 100, 1000], code => sub { ... });

Constructs a L<Dumbbench::Scaling> runner for parametric input-size scaling
benchmarks and asymptotic complexity model fitting.

=head2 compare

  my $cmp = $bench->compare($inst_a, $inst_b, \%opts);

Compares two benchmark instances (by object or name) using paired bootstrap
(when executed interleaved with matching sample counts) or unpaired bootstrap,
tie-corrected Mann-Whitney U, and a ROPE practical-significance verdict
(C<faster>, C<slower>, C<equivalent>, or C<inconclusive>).

=head2 compare_samples

  my $cmp = Dumbbench::compare_samples(\@a, \@b, \%opts);

Direct sample-array comparison helper backing C<compare()>.

=head2 to_json / to_csv / save_baseline / compare_to_baseline

  my $json = $bench->to_json();
  my $csv  = $bench->to_csv();
  $bench->save_baseline($path);
  my $diff = $bench->compare_to_baseline($baseline_or_path, \%opts);

JSON (C<schema_version => 1>) and CSV export plus baseline regression
comparison via L<Dumbbench::Baseline>.

=head2 instances

Returns a list of all instance objects in this benchmark set.
The instance objects each have C<result()> (and C<result_v2()> alias) and
C<dry_result()> methods for accessing L<Dumbbench::Result> objects.

=head2 environment_warnings

  my $warnings = $bench->environment_warnings(\%opts);

Returns an arrayref of plain-English CPU governor/turbo warnings (empty when
C<< check_cpu_governor => 0 >> or on optimal/unsupported systems).

=head2 cpu_governor_info

  my $info = $bench->cpu_governor_info();

Returns a read-only inspection hashref from
L<Dumbbench::CPUFrequencyPinner/inspect> describing the Linux C<cpufreq> /
C<intel_pstate> / C<amd_pstate> governor, driver, energy-performance preference,
turbo/boost state, and any environment warnings. Set
C<< check_cpu_governor => 0 >> in C<new()> to suppress environment warnings in
reports.

=head2 box_plot

Returns a L<Dumbbench::BoxPlot> instance. Note that L<Dumbbench::BoxPlot> and
the optional L<SOOT>/ROOT dependency are soft-deprecated in favor of
C<summary_table()> and C<markdown_table()>, though existing C<SOOT> methods
continue working if C<SOOT> is installed.

  # $bench is your Dumbbench instance
  eval { $bench->box_plot->show };

=head1 HOW IT WORKS AND WHY IT DOESN'T

=head2 Why it doesn't work and why we try regardless

Recall that the goal is to obtain a reliable estimate of the run-time of
a certain operation or command. Now, please realize that this is impossible
since the run-time of an operation may depend on many things that can change rapidly:
Modern CPUs change their frequency dynamically depending on load. CPU caches may be
invalidated at odd moments and page faults provide less fine-grained distration.
Naturally, OS kernels will do weird things just to spite you. It's almost hopeless.

Since people (you, I, everybody!) insist on benchmarking anyway, this is a best-effort
at estimating the run-time. Naturally, it includes estimating the uncertainty of the
run time. This is extremely important for comparing multiple benchmarks and that
is usually the ultimate goal. In order to get an estimate of the expectation value
and its uncertainty, we need a model of the underlying distribution:

=head2 A model for timing results

Let's take a step back and think about how the run-time of multiple
invocations of the same code will be distributed. Having a qualitative
idea what the distribution of many (B<MANY>) measurements looks like is
extremely important for estimating the expectation value and uncertainty
from a sample of few measurements.

In a perfect, deterministic, single-tasking computer, we will get N times the
exact same timing. In the real world, there are at least a million ways that
this assumption is broken on a small scale. For each run, the load of the
computer will be slightly different. The content of main memory and CPU
caches may differ. All of these small effects will make a given run a tiny
bit slower or faster than any other. Thankfully, this is a case where statistics (more precisely
the Central Limit Theorem) provides us with the I<qualitative> result: The
measurements will be normally distributed (i.e. following a Gaussian
distribution) around some expectation value (which happens to be the mean in this case).
Good. Unfortunately, benchmarks are more evil than that. In addition to the small-scale
effects that smear the result, there are things that (at the given run time of the benchmark)
may be large enough to cause a large jump in run time. Assuming these are
comparatively rare and typically cause extraordinarily long run-times (as opposed to
extraordinarily low run-times), we arrive at an overall model of
having a central, smooth-ish normal distribution with a few outliers towards
long run-times.

So in this model, if we perform C<N> measurements, almost all C<N> times
will be close to the expectation value and a fraction will be significantly higher.
This is troublesome because the outliers create a bias in the uncertainty
estimation and the asymmetry of the overall distribution will bias a simple
calculation of the mean.

What we would like to report to the user is the mean and uncertainty
of the main distribution while ignoring the outliers.

=head2 Modern (0.600+) measurement and estimation pipeline

By default, C<Dumbbench> combines:

=over 2

=item 1) Warmup & calibrated batching

Runs an explicit warmup window (C<warmup_seconds> or C<warmup_runs>), calibrates
a fixed batch size C<N> above the native monotonic timer resolution for
C<PerlSub> and C<PerlEval>, and verifies linear scaling across batch sizes via
Theil-Sen regression (eliminating the need for default dry-run subtraction on
in-process Perl benchmarks).

=item 2) Unbiased sampling & interleaved blocks

Executes either a fixed sample budget (C<samples>) or a two-stage
pilot-then-measure design (discarding the pilot to avoid optional-stopping
peeking bias). When benchmarking 2+ instances, runs are interleaved in
mirrored blocks (C<A, B, B, A, ...>).

=item 3) Non-parametric CIs & diagnostics

Reports exact binomial confidence intervals for medians (or BCa/percentile
bootstrap intervals for means/trimmed means), classifies mild/severe outliers
using Tukey fences without silently deleting them, and emits plain-English
warnings only when real issues (non-linear batching, elevated outliers,
autocorrelation drift, multimodality, low CPU utilization, or non-performance
CPU governor/turbo) are detected.

=back

=head2 Legacy v1 estimation (when variability_measure / outlier_rejection is set)

Given the previously discussed model, we estimate the expectation value
with the following algorithm:

=over 2

=item 1)

Calculate the median of the whole distribution.
The median is a fairly robust estimator of the expectation value
with respect to outliers (assuming they're comparatively rare).

=item 2)

Calculate the median-absolute-deviation from the whole distribution
(MAD, see wikipedia). The MAD needs rescaling to become a measure
of variability. The MAD will be our initial guess for an uncertainty.
Like the median, it is quite robust against outliers.

=item 3)

We use the median and MAD to remove the tails of our distribution.
All timings that deviate from the median by more than C<$X> times the MAD
are rejected. This measure should cut outliers without introducing
much bias both in symmetric and asymmetric source distributions.

An alternative would be to use an ordinary truncated mean (that is
the mean of all timings while disregarding the C<$N> largest and C<$N>
smallest results). But the truncated mean can produce a biased result
in asymmetric source distributions. The resulting expectation value
would be artificially increased.

In summary: Using the median as the initial guess for the expectation value and the
MAD as the guess for the variability keeps the bias down in the general case.

=item 4)

Finally, the use the mean of the truncated distribution as the expectation
value and the MAD of the truncated distribution as a measure of variability.
To get the uncertainty on the expectation value, we take C<MAD / sqrt($N)> where
C<$N> is the number of remaining measurements.

=back

=head2 Conclusion

I hope I could convince you that interpreting less sophisticated benchmarks
is a dangerous if not futile exercise. The reason this module exists is
that not everybody is willing to go through such contortions to arrive
at a reliable conclusion, but everybody loves benchmarking. So let's at least
get the basics right.  Do not compare raw timings of meaningless benchmarks but
robust estimates of the run time of meaningless benchmarks instead.

=head1 ALGORITHMS AND REFERENCES

=over 4

=item *

B<Monotonic Timing and XS Call Loop:> Uses native C monotonic clocks
(C<CLOCK_MONOTONIC>, C<QueryPerformanceCounter>, or C<mach_absolute_time>)
and a C<call_sv(G_DISCARD | G_NOARGS)> XS loop with explicit warmup and
C<black_box()> dead-code-elimination sink.

=item *

B<Calibrated Batching and Linearity Verification:> Batch size C<N> is
calibrated above timer resolution and verified across multiple batch sizes
via robust Theil-Sen and OLS regression (checking both C<R^2> and
per-iteration residuals). See Kalibera, T. & Jones, R. (2013), "Rigorous
Benchmarking in Reasonable Time", I<ISMM '13>, 63-74; Theil, H. (1950),
I<Indagationes Mathematicae>, 12, 85-91; Sen, P. K. (1968), I<JASA>,
63(324), 1379-1389.

=item *

B<Confidence Intervals, Paired Comparisons, and ROPE:> Uses exact binomial
intervals for medians, BCa/percentile bootstrap for means/trimmed means and
paired/unpaired A/B comparisons, tie-corrected Mann-Whitney U tests, and a
Region of Practical Equivalence (ROPE) noise threshold. See Efron, B. (1987),
I<JASA>, 82(397), 171-185; Efron, B. & Tibshirani, R. J. (1993), I<An
Introduction to the Bootstrap>; Mann, H. B. & Whitney, D. R. (1947), I<Annals
of Mathematical Statistics>, 18(1), 50-60.

=item *

B<Diagnostics:> Tukey fences (C<1.5*IQR> / C<3.0*IQR>) classify mild and
severe outliers; lag-1 autocorrelation detects thermal throttling or drift;
Sarle's bimodality coefficient flags multimodal regimes. See Tukey, J. W.
(1977), I<Exploratory Data Analysis>.

=item *

B<Aggregate CPU Time Accounting:> Tracks user and system CPU time alongside
wall time using C<clock_gettime(CLOCK_THREAD_CPUTIME_ID)> /
C<CLOCK_PROCESS_CPUTIME_ID>, POSIX C<getrusage(RUSAGE_SELF / RUSAGE_CHILDREN)>
(for external commands), or Windows C<GetThreadTimes> / C<GetProcessTimes>,
accumulated across measurement batches to avoid sub-microsecond quantization
noise.

=back

=head1 SEE ALSO

=over

=item *

L<Dumbbench::Instance>

=item *

L<Dumbbench::Instance::Cmd>

=item *

L<Dumbbench::Instance::PerlEval>

=item *

L<Dumbbench::Instance::PerlSub>

=item *

L<Dumbbench::Report>

=item *

L<Dumbbench::Baseline>

=item *

L<Dumbbench::Scaling>

=item *

L<Dumbbench::CPUFrequencyPinner>

=item *

L<Dumbbench::Stats>

=item *

L<Dumbbench::Result>

=item *

L<Benchmark>

=item *

L<Number::WithError> does the Gaussian error propagation.

=item *

L<http://en.wikipedia.org/wiki/Median_absolute_deviation>

=back

=head1 AUTHOR

Steffen Mueller, E<lt>smueller@cpan.orgE<gt>

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2010, 2011, 2012, 2013 by Steffen Mueller

This library is free software; you can redistribute it and/or modify
it under the same terms as Perl itself, either Perl version 5.8.1 or,
at your option, any later version of Perl 5 you may have available.

=cut
