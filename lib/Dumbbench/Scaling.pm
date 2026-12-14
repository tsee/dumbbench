package Dumbbench::Scaling;
use strict;
use warnings;
use Carp ();
use JSON::PP ();
use Dumbbench;
use Dumbbench::Stats;
use Dumbbench::Report;
use Dumbbench::Baseline;
use Dumbbench::Instance::PerlSub;

my @PASSTHROUGH_OPTS = qw(
  verbosity
  samples
  target_rel_precision
  target_abs_precision
  initial_runs
  max_iterations
  warmup_seconds
  warmup_runs
  estimator
  confidence
  resamples
  trim
  rope_threshold
  interleaved
  stopping
  isolation
  use_xs_loop
  check_cpu_governor
  float
  subtract_dry_run
);

my @MODEL_ORDER = ('O(1)', 'O(log n)', 'O(n)', 'O(n log n)', 'O(n^2)');

sub _model_transform {
  my ($name, $n) = @_;
  return 1.0            if $name eq 'O(1)';
  return log($n)        if $name eq 'O(log n)';
  return 0.0 + $n       if $name eq 'O(n)';
  return $n * log($n)   if $name eq 'O(n log n)';
  return $n * $n        if $name eq 'O(n^2)';
  Carp::croak("Unknown scaling model '$name'");
}

sub fit_scaling {
  my ($sizes, $estimates) = @_;
  Carp::croak("fit_scaling requires equal-length arrayrefs of >= 2 points")
    unless ref($sizes) eq 'ARRAY' && ref($estimates) eq 'ARRAY'
        && @$sizes >= 2 && @$sizes == @$estimates;

  my $npts = scalar(@$sizes);
  my ($min_t, $max_t) = ($estimates->[0], $estimates->[0]);
  for my $t (@$estimates) {
    $min_t = $t if $t < $min_t;
    $max_t = $t if $t > $max_t;
  }

  my $power_exp = 0.0;
  my @pos_idx = grep { $sizes->[$_] > 0 && $estimates->[$_] > 0 } (0 .. $npts - 1);
  if (@pos_idx >= 2) {
    my @lx = map { log($sizes->[$_]) } @pos_idx;
    my @ly = map { log($estimates->[$_]) } @pos_idx;
    my $all_eq = 1;
    for my $i (1 .. $#lx) {
      if ($lx[$i] != $lx[0]) { $all_eq = 0; last; }
    }
    if (!$all_eq) {
      my $lfit = Dumbbench::Stats::ols_fit(\@lx, \@ly);
      $power_exp = $lfit->{slope};
    }
  }

  my %models;
  my $rel_spread = ($max_t > 0) ? (($max_t - $min_t) / $max_t) : 0.0;
  $models{'O(1)'} = {
    slope            => 0.0,
    intercept        => $min_t + ($max_t - $min_t) * 0.5,
    r_squared        => ($rel_spread <= 0.05) ? 1.0 : 0.0,
    max_rel_residual => $rel_spread,
  };

  for my $m ('O(log n)', 'O(n)', 'O(n log n)', 'O(n^2)') {
    my @xs = map { _model_transform($m, $_) } @$sizes;
    my $all_eq = 1;
    for my $i (1 .. $#xs) {
      if ($xs[$i] != $xs[0]) { $all_eq = 0; last; }
    }
    if ($all_eq) {
      $models{$m} = {
        slope            => 0.0,
        intercept        => $estimates->[0],
        r_squared        => 0.0,
        max_rel_residual => 1.0,
      };
      next;
    }
    my $fit = Dumbbench::Stats::ols_fit(\@xs, $estimates);
    $models{$m} = {
      slope            => $fit->{slope},
      intercept        => $fit->{intercept},
      r_squared        => $fit->{r_squared},
      max_rel_residual => $fit->{max_rel_residual},
    };
  }

  my $best_model;
  if ($max_t <= 0 || $rel_spread <= 0.05) {
    $best_model = 'O(1)';
  }
  else {
    my $best_r2 = -1e30;
    my $best_res = 1e30;
    for my $m ('O(log n)', 'O(n)', 'O(n log n)', 'O(n^2)') {
      my $cand = $models{$m};
      next unless $cand->{slope} > 0;
      my $r2  = $cand->{r_squared};
      my $res = $cand->{max_rel_residual};
      if (!defined($best_model)) {
        $best_model = $m;
        $best_r2    = $r2;
        $best_res   = $res;
      }
      elsif ($r2 > $best_r2 + 0.002) {
        $best_model = $m;
        $best_r2    = $r2;
        $best_res   = $res;
      }
      elsif (abs($r2 - $best_r2) <= 0.002 && $res < $best_res) {
        $best_model = $m;
        $best_r2    = $r2;
        $best_res   = $res;
      }
    }
    $best_model ||= 'O(1)';
  }

  my $chosen = $models{$best_model};
  return {
    best_model       => $best_model,
    r_squared        => $chosen->{r_squared},
    slope            => $chosen->{slope},
    intercept        => $chosen->{intercept},
    max_rel_residual => $chosen->{max_rel_residual},
    power_exponent   => $power_exp,
    models           => \%models,
    sizes            => [@$sizes],
    estimates        => [@$estimates],
  };
}

sub new {
  my ($class, %args) = @_;

  my $sizes_in = delete $args{sizes};
  Carp::croak("Dumbbench::Scaling requires sizes => \\\@sizes with >= 2 positive numbers")
    unless ref($sizes_in) eq 'ARRAY' && @$sizes_in >= 2;

  my %seen_n;
  my @sizes;
  for my $n (@$sizes_in) {
    Carp::croak("All scaling sizes must be positive numbers")
      unless defined($n) && $n =~ /\A\d+(?:\.\d+)?\z/ && $n > 0;
    my $num = 0 + $n;
    next if $seen_n{$num}++;
    push @sizes, $num;
  }
  @sizes = sort { $a <=> $b } @sizes;
  Carp::croak("Dumbbench::Scaling requires at least 2 distinct positive sizes")
    unless @sizes >= 2;

  my $setup            = delete $args{setup};
  my $instance_factory = delete $args{instance_factory};
  Carp::croak("setup must be a CODE reference")
    if defined($setup) && ref($setup) ne 'CODE';
  Carp::croak("instance_factory must be a CODE reference")
    if defined($instance_factory) && ref($instance_factory) ne 'CODE';

  my @targets;
  if (exists $args{targets}) {
    my $t = delete $args{targets};
    if (ref($t) eq 'HASH') {
      for my $k (sort keys %$t) {
        Carp::croak("Target '$k' must be a CODE reference")
          unless ref($t->{$k}) eq 'CODE';
        push @targets, [$k, $t->{$k}];
      }
    }
    elsif (ref($t) eq 'ARRAY') {
      for my $pair (@$t) {
        Carp::croak("targets arrayref entries must be [name => \\&code]")
          unless ref($pair) eq 'ARRAY' && @$pair == 2 && defined($pair->[0]) && ref($pair->[1]) eq 'CODE';
        push @targets, [$pair->[0], $pair->[1]];
      }
    }
    else {
      Carp::croak("targets must be a hashref or arrayref of [name => \\&code] pairs");
    }
  }
  elsif (exists $args{code}) {
    my $code = delete $args{code};
    my $name = delete $args{name};
    $name = 'code' unless defined $name && length $name;
    Carp::croak("code must be a CODE reference")
      unless ref($code) eq 'CODE' || defined($instance_factory);
    push @targets, [$name, $code];
  }
  else {
    Carp::croak("Dumbbench::Scaling requires targets => ... or code => sub { ... }");
  }
  Carp::croak("Dumbbench::Scaling requires at least one target") unless @targets;

  my %bench_opts;
  for my $k (@PASSTHROUGH_OPTS) {
    $bench_opts{$k} = delete $args{$k} if exists $args{$k};
  }
  if (!exists $bench_opts{samples} && !exists $bench_opts{target_rel_precision}
      && !exists $bench_opts{target_abs_precision} && !exists $bench_opts{stopping}) {
    $bench_opts{samples} = 30;
  }

  return bless {
    sizes            => \@sizes,
    targets          => \@targets,
    setup            => $setup,
    instance_factory => $instance_factory,
    bench_opts       => \%bench_opts,
    results          => {},
    benches          => {},
    fits             => {},
    ran              => 0,
  }, $class;
}

sub sizes        { @{$_[0]->{sizes}} }
sub target_names { map { $_->[0] } @{$_[0]->{targets}} }
sub results      { $_[0]->{results} }

sub result {
  my ($self, $target, $size) = @_;
  return $self->{results}{$target}{$size};
}

sub scaling_fit {
  my ($self, $target) = @_;
  return $self->{fits}{$target};
}

sub run {
  my ($self) = @_;
  my @sizes   = $self->sizes;
  my @targets = @{$self->{targets}};

  $self->{results} = {};
  $self->{benches} = {};
  $self->{fits}    = {};

  for my $n (@sizes) {
    my $fixture = $self->{setup} ? $self->{setup}->($n) : undef;
    my $bench = Dumbbench->new(%{$self->{bench_opts}});

    my %inst_by_name;
    for my $pair (@targets) {
      my ($tname, $code) = @$pair;
      my $wrapped = $self->{setup}
        ? sub { $code->($n, $fixture) }
        : sub { $code->($n) };
      my $inst = $self->{instance_factory}
        ? $self->{instance_factory}->($tname, $n, $wrapped, $fixture)
        : Dumbbench::Instance::PerlSub->new(name => $tname, code => $wrapped);
      $bench->add_instances($inst);
      $inst_by_name{$tname} = $inst;
    }

    $bench->run;
    $self->{benches}{$n} = $bench;
    for my $tname (keys %inst_by_name) {
      $self->{results}{$tname}{$n} = $inst_by_name{$tname}->result;
    }
  }

  for my $tname ($self->target_names) {
    my @ests = map { $self->{results}{$tname}{$_}->ci->{estimate} } @sizes;
    $self->{fits}{$tname} = fit_scaling(\@sizes, \@ests);
  }
  $self->{ran} = 1;
  return $self;
}

sub compare_at {
  my ($self, $size, $t1, $t2, $opts) = @_;
  my $bench = $self->{benches}{$size};
  Carp::croak("No scaling benchmark run recorded for size '$size'") unless $bench;
  return $bench->compare($t1, $t2, $opts);
}

sub _last_bench {
  my ($self) = @_;
  my @sizes = $self->sizes;
  return @sizes ? $self->{benches}{$sizes[-1]} : undef;
}

sub summary_table {
  my ($self, $opts) = @_;
  $opts ||= {};
  my $ascii = Dumbbench::Report::detect_ascii($opts);
  my @sizes = $self->sizes;
  my @names = $self->target_names;
  return '' unless $self->{ran};

  my @headers = ('Target', 'Size', 'Estimate', '95% CI', 'p95');
  my @rows;
  for my $tname (@names) {
    for my $n (@sizes) {
      my $res = $self->result($tname, $n);
      next unless $res;
      my $ci = $res->ci;
      my $q  = $res->quantiles;
      my $est_s = Dumbbench::Report::format_duration($ci->{estimate}, { %$opts, ascii => $ascii });
      my $ci_s  = sprintf('[%s, %s]',
        Dumbbench::Report::format_duration($ci->{ci_low},  { %$opts, ascii => $ascii }),
        Dumbbench::Report::format_duration($ci->{ci_high}, { %$opts, ascii => $ascii }),
      );
      my $p95_s = defined($q->{p95})
        ? Dumbbench::Report::format_duration($q->{p95}, { %$opts, ascii => $ascii })
        : '-';
      push @rows, [$tname, "$n", $est_s, $ci_s, $p95_s];
    }
  }

  my @widths = map { length($_) } @headers;
  for my $r (@rows) {
    for my $i (0 .. $#headers) {
      my $l = length($r->[$i]);
      $widths[$i] = $l if $l > $widths[$i];
    }
  }

  my @fmt_cols = ((map { "%-${_}s" } @widths[0 .. $#widths - 1]), '%s');
  my $fmt = join('  ', @fmt_cols) . "\n";
  my $sep = join('  ', map { '-' x $_ } @widths) . "\n";
  my $out = '';
  $out .= sprintf($fmt, @headers);
  $out .= $sep;
  $out .= sprintf($fmt, @$_) for @rows;

  $out .= "\nScaling fits:\n";
  for my $tname (@names) {
    my $fit = $self->scaling_fit($tname);
    next unless $fit;
    $out .= sprintf("  %s: %s (R^2=%.4f, exponent=%.2f)\n",
      $tname, $fit->{best_model}, $fit->{r_squared}, $fit->{power_exponent});
  }

  my $last_bench = $self->_last_bench;
  if (!$opts->{no_env_warnings} && $last_bench && $last_bench->can('environment_warnings')) {
    my $ew = $last_bench->environment_warnings($opts);
    if (@$ew) {
      $out .= "\n" . join("\n", map { "Environment: Warning: $_" } @$ew) . "\n";
    }
  }

  return $out;
}

sub print_summary {
  my ($self, $opts, $fh) = @_;
  Dumbbench::Report::_print_utf8_safe($fh, $self->summary_table($opts));
}

sub markdown_table {
  my ($self, $opts) = @_;
  $opts ||= {};
  my $ascii = Dumbbench::Report::detect_ascii($opts);
  my @sizes = $self->sizes;
  my @names = $self->target_names;
  return '' unless $self->{ran};

  my $out = "| Target | Size | Estimate | 95% CI | p95 |\n";
  $out   .= "| :--- | ---: | ---: | ---: | ---: |\n";
  for my $tname (@names) {
    my $escaped = Dumbbench::Report::_md_escape($tname);
    for my $n (@sizes) {
      my $res = $self->result($tname, $n);
      next unless $res;
      my $ci = $res->ci;
      my $q  = $res->quantiles;
      my $est_s = Dumbbench::Report::format_duration($ci->{estimate}, { %$opts, ascii => $ascii });
      my $ci_s  = sprintf('[%s, %s]',
        Dumbbench::Report::format_duration($ci->{ci_low},  { %$opts, ascii => $ascii }),
        Dumbbench::Report::format_duration($ci->{ci_high}, { %$opts, ascii => $ascii }),
      );
      my $p95_s = defined($q->{p95})
        ? Dumbbench::Report::format_duration($q->{p95}, { %$opts, ascii => $ascii })
        : '-';
      $out .= "| $escaped | $n | $est_s | $ci_s | $p95_s |\n";
    }
  }

  $out .= "\n**Scaling fits:**\n\n";
  for my $tname (@names) {
    my $fit = $self->scaling_fit($tname);
    next unless $fit;
    $out .= sprintf("- **%s**: `%s` (R^2=%.4f, exponent=%.2f)\n",
      Dumbbench::Report::_md_escape($tname),
      $fit->{best_model},
      $fit->{r_squared},
      $fit->{power_exponent});
  }

  return $out;
}

sub print_markdown {
  my ($self, $opts, $fh) = @_;
  Dumbbench::Report::_print_utf8_safe($fh, $self->markdown_table($opts));
}

sub to_hashref {
  my ($self) = @_;
  my @sizes = $self->sizes;
  my %targets_out;
  for my $tname ($self->target_names) {
    my %by_size;
    for my $n (@sizes) {
      my $res = $self->result($tname, $n);
      $by_size{"$n"} = $res->to_hashref if $res;
    }
    $targets_out{$tname} = {
      fit     => $self->scaling_fit($tname),
      by_size => \%by_size,
    };
  }

  return {
    schema_version    => 1,
    type              => 'scaling',
    generated_at      => Dumbbench::Baseline::_utc_iso8601(),
    dumbbench_version => $Dumbbench::VERSION,
    environment       => Dumbbench::Baseline::capture_environment($self->_last_bench),
    sizes             => \@sizes,
    targets           => \%targets_out,
  };
}

sub to_json {
  my ($self) = @_;
  return JSON::PP->new->utf8->canonical->pretty->encode($self->to_hashref);
}

sub to_csv {
  my ($self) = @_;
  my @lines = ("target,size,estimator,estimate,ci_low,ci_high,p95,samples,best_model,power_exponent,r_squared");
  for my $tname ($self->target_names) {
    my $qname = $tname;
    $qname =~ s/"/""/g;
    my $fit = $self->scaling_fit($tname) || {};
    for my $n ($self->sizes) {
      my $res = $self->result($tname, $n);
      next unless $res;
      my $h  = $res->to_hashref;
      my $s  = $h->{summary};
      my $q  = $s->{quantiles} || {};
      push @lines, join(',',
        qq{"$qname"},
        $n,
        $s->{estimator},
        $s->{estimate},
        $s->{ci_low},
        $s->{ci_high},
        defined($q->{p95}) ? $q->{p95} : '',
        $res->sample_count,
        defined($fit->{best_model}) ? $fit->{best_model} : '',
        defined($fit->{power_exponent}) ? $fit->{power_exponent} : '',
        defined($fit->{r_squared}) ? $fit->{r_squared} : '',
      );
    }
  }
  return join("\n", @lines) . "\n";
}

1;

__END__

=encoding utf8

=head1 NAME

Dumbbench::Scaling - Parametric input-size scaling benchmarks and complexity fitting

=head1 SYNOPSIS

  use Dumbbench;

  my $scaling = Dumbbench->scaling(
    sizes   => [10, 100, 1000, 5000],
    setup   => sub { my ($n) = @_; return [reverse 1 .. $n] },
    targets => {
      sort => sub { my ($n, $arr) = @_; my @s = sort { $a <=> $b } @$arr },
      sum  => sub { my ($n, $arr) = @_; my $t = 0; $t += $_ for @$arr },
    },
    samples => 30,
  );
  $scaling->run;
  $scaling->print_summary;

=head1 DESCRIPTION

C<Dumbbench::Scaling> runs L<Dumbbench> across a series of input sizes C<N>,
optionally constructing an untimed per-size fixture via C<setup>, and fits
candidate asymptotic complexity models (C<O(1)>, C<O(log n)>, C<O(n)>,
C<O(n log n)>, and C<O(n^2)>) plus a log-log power-law exponent.

=head1 METHODS

=over 4

=item B<new(%opts)>

Accepts C<< sizes => \@sizes >> (>= 2 positive numbers), C<< targets => \%hash >>
(or ordered C<< [ [name => \&sub], ... ] >>) or C<< code => \&sub >>, optional
C<< setup => sub { my ($n) = @_; ... } >>, optional C<instance_factory>, and
standard L<Dumbbench> options (defaulting C<< samples => 30 >>).

=item B<run()>

Executes benchmarks for each size and fits scaling models for every target.

=item B<result($target, $size)> / B<scaling_fit($target)> / B<compare_at($size, $t1, $t2, \%opts)>

Accesses per-size L<Dumbbench::Result> objects, fitted complexity summaries, or
pairwise comparisons at a specific size.

=item B<summary_table(\%opts)> / B<print_summary(\%opts, [$fh])>

Formats or prints the terminal scaling table and complexity fits.

=item B<markdown_table(\%opts)> / B<print_markdown(\%opts, [$fh])>

Formats or prints a GitHub Flavored Markdown scaling report.

=item B<to_hashref()> / B<to_json()> / B<to_csv()>

Serializes scaling results, environment metadata, and fits.

=item B<fit_scaling(\@sizes, \@estimates)>

Standalone function fitting candidate complexity models via L<Dumbbench::Stats/ols_fit>.

=back

=head1 ALGORITHMS AND REFERENCES

Fits linear-in-transformed-feature OLS models C<T(n) = a * f(n) + b> for
C<f(n) in {1, log(n), n, n*log(n), n^2}> using L<Dumbbench::Stats/ols_fit>,
selecting the simplest positive-slope model maximizing C<R^2> (tie-breaking
within C<0.002> by lower maximum relative residual), alongside a log-log
power-law exponent estimate.

=head1 SEE ALSO

L<Dumbbench>, L<Dumbbench::Stats>, L<Dumbbench::Report>

=cut
