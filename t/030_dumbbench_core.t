use strict;
use warnings;
use Test::More tests => 37;
use Capture::Tiny qw(capture);
use lib 't/lib';
use Dumbbench;
use SyntheticInstance;

# 1. Constructor validation
eval { Dumbbench->new(target_rel_precision => 0, target_abs_precision => 0) };
like($@, qr/Need either target_rel_precision or target_abs_precision/, 'croaks when both precisions are <= 0');

{
  my ($out, $err) = capture {
    Dumbbench->new(initial_runs => 3);
  };
  like($err, qr/Precision will be off/, 'warns when initial_runs < 6');
}

# 2. add_instances validation & started guard
{
  my $b = Dumbbench->new;
  eval { $b->add_instances('not_an_instance') };
  like($@, qr/not a Dumbbench::Instance/, 'add_instances rejects non-instance');

  my $inst = SyntheticInstance->new(name => 's1', run_timings => [0.1]);
  $b->add_instances($inst);
  is(scalar($b->instances), 1, 'add_instances adds valid instance');
}

# 3. Clean deterministic convergence + re-run guard + clone
{
  my $b = Dumbbench->new(
    initial_runs         => 20,
    target_rel_precision => 0.05,
    subtract_dry_run     => 0,
    outlier_rejection    => 0,
    max_iterations       => 200,
  );
  my $inst = SyntheticInstance->new(
    name        => 'clean',
    run_timings => [0.100, 0.101, 0.099, 0.100],
  );
  $b->add_instances($inst);
  $b->run;

  my $res = $inst->result;
  isa_ok($res, 'Dumbbench::Result');
  cmp_ok($res->raw_number, '>=', 0.099, 'converged mean >= 0.099');
  cmp_ok($res->raw_number, '<=', 0.101, 'converged mean <= 0.101');
  cmp_ok($res->nsamples, '>=', 20, 'nsamples >= initial_runs');
  is($inst->dry_run_count, 0, 'no dry runs when subtract_dry_run => 0');

  eval { $b->add_instances(SyntheticInstance->new(name => 'late')) };
  like($@, qr/after the benchmark has been started/, 'cannot add_instances after run');

  eval { $b->run };
  like($@, qr/Can't re-run/, 'cannot re-run same Dumbbench instance');

  # Clone via $b->new resets or clones instances cleanly
  my $b2 = $b->new(subtract_dry_run => 0);
  is(scalar($b2->instances), 1, 'cloned Dumbbench has 1 instance');
  isnt(($b2->instances)[0], $inst, 'cloned Dumbbench deep-clones instance');
}

# 4. target_abs_precision stopping
{
  my $b = Dumbbench->new(
    initial_runs         => 10,
    target_rel_precision => 0,
    target_abs_precision => 0.01,
    subtract_dry_run     => 0,
    outlier_rejection    => 0,
    max_iterations       => 100,
  );
  my $inst = SyntheticInstance->new(
    name        => 'abs',
    run_timings => [1.000, 1.002, 0.998, 1.000],
  );
  $b->add_instances($inst);
  $b->run;
  cmp_ok($inst->result->raw_error->[0], '<=', 0.01, 'stops within target_abs_precision');
}

# 5. max_iterations hard stop
{
  my $b = Dumbbench->new(
    initial_runs         => 10,
    target_rel_precision => 0.0001,
    subtract_dry_run     => 0,
    outlier_rejection    => 0,
    max_iterations       => 25,
  );
  my $inst = SyntheticInstance->new(
    name        => 'noisy',
    run_timings => [0.5, 1.0, 1.5, 2.0],
  );
  $b->add_instances($inst);
  my ($out, $err) = capture { $b->run };
  like($out, qr/Reached maximum number of iterations/, 'reports hitting max_iterations');
  is(scalar(@{$inst->timings}), 25, 'stops at max_iterations');
}

# 6. Outlier rejection: 0 vs 3 vs negative
{
  # 25 tight values + 3 extreme spikes
  my @stream = ((0.99, 1.00, 1.01, 1.00) x 6, 1.00, 50.0, 80.0, 100.0);

  my $b_keep = Dumbbench->new(
    initial_runs         => 28,
    target_rel_precision => 0.99,
    subtract_dry_run     => 0,
    outlier_rejection    => 0,
    max_iterations       => 40,
  );
  my $i_keep = SyntheticInstance->new(name => 'keep', run_timings => \@stream);
  $b_keep->add_instances($i_keep);
  $b_keep->run;
  is($i_keep->result->nsamples, scalar(@{$i_keep->timings}), 'outlier_rejection => 0 keeps all samples');
  cmp_ok($i_keep->result->raw_number, '>', 5.0, 'without outlier rejection, spikes pull mean up');

  my $b_rej = Dumbbench->new(
    initial_runs         => 28,
    target_rel_precision => 0.99,
    subtract_dry_run     => 0,
    outlier_rejection    => 3,
    max_iterations       => 40,
  );
  my $i_rej = SyntheticInstance->new(name => 'rej', run_timings => \@stream);
  $b_rej->add_instances($i_rej);
  $b_rej->run;
  cmp_ok($i_rej->result->nsamples, '<', scalar(@{$i_rej->timings}), 'outlier_rejection => 3 rejects spikes');
  cmp_ok($i_rej->result->raw_number, '>', 0.95, 'with outlier rejection, mean > 0.95');
  cmp_ok($i_rej->result->raw_number, '<', 1.05, 'with outlier rejection, mean < 1.05');

  my $b_neg = Dumbbench->new(
    initial_runs      => 10,
    outlier_rejection => -1,
    subtract_dry_run  => 0,
  );
  $b_neg->add_instances(SyntheticInstance->new(name => 'neg', run_timings => [1.0]));
  eval { $b_neg->run };
  like($@, qr/negative value/i, 'negative outlier_rejection croaks');
}

# 7. variability_measure: mad vs mad_dev vs std_dev
{
  my @vals = (1.00, 1.02, 0.98, 1.01, 0.99, 1.03, 0.97, 1.00);
  my %err;
  for my $vm (qw(mad mad_dev std_dev)) {
    my $b = Dumbbench->new(
      initial_runs         => 16,
      target_rel_precision => 0.5,
      subtract_dry_run     => 0,
      outlier_rejection    => 0,
      variability_measure  => $vm,
      max_iterations       => 32,
    );
    my $inst = SyntheticInstance->new(name => $vm, run_timings => \@vals);
    $b->add_instances($inst);
    $b->run;
    $err{$vm} = $inst->result->raw_error->[0];
    cmp_ok($err{$vm}, '>', 0, "variability_measure => $vm produces positive uncertainty");
  }
  my $ratio = $err{mad_dev} / $err{mad};
  ok(abs($ratio - 1.4826) < 1e-6, "mad_dev uncertainty is 1.4826x mad (got $ratio)");
}

# 8. Dry-run subtraction
{
  my $b = Dumbbench->new(
    initial_runs         => 20,
    target_rel_precision => 0.05,
    subtract_dry_run     => 1,
    outlier_rejection    => 0,
    max_iterations       => 100,
  );
  my $inst = SyntheticInstance->new(
    name        => 'dry',
    run_timings => [1.500, 1.501, 1.499, 1.500],
    dry_timings => [0.500, 0.501, 0.499, 0.500],
  );
  $b->add_instances($inst);
  $b->run;
  cmp_ok($inst->dry_run_count, '>', 0, 'dry runs executed');
  cmp_ok($inst->result->raw_number, '>', 0.99, 'dry-run subtracted mean > 0.99');
  cmp_ok($inst->result->raw_number, '<', 1.01, 'dry-run subtracted mean < 1.01');
}

# 9. report() modes and unscientific_notation()
{
  my $b = Dumbbench->new(
    initial_runs         => 10,
    target_rel_precision => 0.5,
    subtract_dry_run     => 0,
    outlier_rejection    => 0,
    verbosity            => 1,
  );
  my $inst = SyntheticInstance->new(
    name        => 'rep',
    run_timings => [0.00123, 0.00124, 0.00122, 0.00123],
  );
  $b->add_instances($inst);
  capture { $b->run };

  my ($out_norm, $err_norm) = capture { $b->report() };
  like($out_norm, qr/rep: Ran \d+ iterations/, 'normal report prints iteration count');
  like($out_norm, qr/rep: Rounded run time/, 'normal report prints rounded run time');
  like($out_norm, qr/rep: Raw:/, 'verbosity >= 1 prints Raw line');

  my ($out_raw, $err_raw) = capture { $b->report(1) };
  like($out_raw, qr/\S+/, 'raw report prints result');
  unlike($out_raw, qr/Ran \d+ iterations/, 'raw report omits prose');

  my ($out_float, $err_float) = capture { $b->report(1, { float => 1 }) };
  like($out_float, qr/0\.0012/, 'float report prints decimal notation');
  unlike($out_float, qr/\d+e[+-]\d+/i, 'float report has no scientific notation');

  my ($out_bad, $err_bad) = capture { eval { $b->report(0, 'not_a_hashref') } };
  like($err_bad, qr/not a hash ref/, 'warns when second arg to report is not a hashref');
}
