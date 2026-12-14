use strict;
use warnings;
use Test::More tests => 23;
use Capture::Tiny qw(capture);
use lib 't/lib';
use Dumbbench;
use Dumbbench::Instance::PerlSub;
use Benchmark::Dumb qw(cmpthese);
use SyntheticInstance;

# 1. Dumbbench::Result v2 accessors & to_hashref & as_number_with_error
{
  my $b = Dumbbench->new(
    samples     => 25,
    warmup_runs => 5,
    resamples   => 500,
  );
  my $inst = SyntheticInstance->new(
    name        => 'v2',
    run_timings => [1.00, 1.01, 0.99, 1.02, 0.98],
  );
  $b->add_instances($inst);
  $b->run;

  is($inst->run_count, 30, 'warmup_runs => 5 + samples => 25 ran 30 total times');
  my $res = $inst->result_v2;
  isa_ok($res, 'Dumbbench::Result');
  isa_ok($res, 'Number::WithError');
  is($res->sample_count, 25, 'sample_count == 25');
  is(scalar(@{$res->raw_samples}), 25, 'raw_samples has 25 elements');
  ok(abs($res->median - 1.00) < 0.02, 'median ~ 1.00');
  ok(abs($res->mean - 1.00) < 0.02, 'mean ~ 1.00');
  ok(abs($res->trimmed_mean - 1.00) < 0.02, 'trimmed_mean ~ 1.00');

  my $ci = $res->ci;
  is($ci->{method}, 'exact', 'median estimator uses exact CI method');
  cmp_ok($ci->{ci_low}, '<=', $ci->{estimate}, 'ci_low <= estimate');
  cmp_ok($ci->{estimate}, '<=', $ci->{ci_high}, 'estimate <= ci_high');

  my $q = $res->quantiles;
  ok(exists $q->{p05} && exists $q->{p50} && exists $q->{p95} && exists $q->{p99}, 'quantiles hash populated');

  my $nwe = $res->as_number_with_error;
  isa_ok($nwe, 'Number::WithError');

  my $h = $res->to_hashref;
  ok(ref($h->{summary}) eq 'HASH' && ref($h->{diagnostics}) eq 'HASH' && ref($h->{raw_samples}) eq 'ARRAY', 'to_hashref structure valid');
}

# 2. Calibrated batching on PerlSub
{
  my $b = Dumbbench->new(
    samples        => 20,
    warmup_seconds => 0.01,
    resamples      => 300,
  );
  my $sub = Dumbbench::Instance::PerlSub->new(
    name => 'fast_sub',
    code => sub { my $x = 1 + 1; },
  );
  $b->add_instances($sub);
  $b->run;

  my $fit = $sub->batch_fit;
  ok(ref($fit) eq 'HASH', 'batch_fit populated on PerlSub');
  cmp_ok($fit->{batch_size}, '>=', 1, 'batch_size >= 1');
  cmp_ok($sub->result->raw_number, '>', 0, 'fast PerlSub result is strictly positive');
}

# 3. Non-linear batching detection warning
{
  package NonLinearTestInstance;
  use parent 'Dumbbench::Instance';
  sub calibrate_batch {
    my $self = shift;
    my $fit = {
      method                    => 'theil_sen',
      batch_size                => 100,
      slope                     => 1e-6,
      intercept                 => 1e-4,
      r_squared                 => 0.60,
      max_rel_per_iter_residual => 0.45,
      linear_ok                 => 0,
    };
    $self->batch_fit($fit);
    return $fit;
  }
  sub single_run { return 0.01; }
  sub single_dry_run { return 0.0001; }
  package main;

  my $b = Dumbbench->new(samples => 10, warmup_runs => 0, resamples => 200);
  my $nl = NonLinearTestInstance->new(name => 'nl');
  $b->add_instances($nl);
  $b->run;
  my @w = @{$nl->result->warnings};
  ok(scalar(grep { /Non-linear batch scaling/ } @w) >= 1, 'non-linear batch_fit emits warning');
}

# 4. Golden Vector 8: Benchmark::Dumb fast-sub non-negative rate (briandfoy/dumbbench#3)
{
  my $all_pos = 1;
  for (1..3) {
    my $rows = cmpthese(0, {
      fast => sub { return 1 },
      slow => sub { select(undef, undef, undef, 0.001); return 1 },
    }, 'none');
    for my $row (@$rows[1..$#$rows]) {
      my $rate = $row->[1];
      $all_pos = 0 if $rate <= 0;
    }
  }
  ok($all_pos, 'Golden Vector 8: Benchmark::Dumb fast-sub rate is strictly positive (#3)');
}

# 5. float => 1 constructor option (#2)
{
  my $b = Dumbbench->new(
    samples          => 10,
    warmup_runs      => 0,
    subtract_dry_run => 0,
    float            => 1,
    resamples        => 200,
  );
  my $inst = SyntheticInstance->new(name => 'flt', run_timings => [0.00123, 0.00124, 0.00122, 0.00123]);
  $b->add_instances($inst);
  $b->run;
  my ($out, $err) = capture { $b->report(1) };
  like($out, qr/0\.0012/, 'float => 1 constructor option formats decimal output');
  unlike($out, qr/\d+e[+-]\d+/i, 'float => 1 constructor option avoids scientific notation');
}

# 6. Outlier warning triggers when > 10% outliers
{
  my $b = Dumbbench->new(samples => 20, warmup_runs => 0, resamples => 200);
  my @vals = ((1.0) x 16, (50.0) x 4); # 20% outliers
  my $inst = SyntheticInstance->new(name => 'outw', run_timings => \@vals);
  $b->add_instances($inst);
  $b->run;
  ok(scalar(grep { /Elevated outlier rate/ } @{$inst->result->warnings}) >= 1, 'elevated outlier rate emits warning');
}

# 7. Warmup runs before calibrate_batch()
{
  my @events;
  package WarmupOrderTestInstance;
  use parent 'Dumbbench::Instance';
  sub calibrate_batch {
    my $self = shift;
    push @events, 'calibrate';
    my $fit = {
      method                    => 'direct',
      batch_size                => 1,
      slope                     => undef,
      intercept                 => 0,
      r_squared                 => 1.0,
      max_rel_per_iter_residual => 0.0,
      linear_ok                 => 1,
    };
    $self->batch_fit($fit);
    return $fit;
  }
  sub single_run { push @events, 'run'; return 0.01; }
  sub single_dry_run { return 0.0001; }
  package main;

  my $b = Dumbbench->new(samples => 3, warmup_runs => 2, resamples => 100);
  $b->add_instances(WarmupOrderTestInstance->new(name => 'wo'));
  $b->run;
  is_deeply(\@events, [qw(run run calibrate run run run)], 'warmup runs before calibrate_batch()');
}
