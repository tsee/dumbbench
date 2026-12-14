use strict;
use warnings;
use Test::More;
use Statistics::CaseResampling qw(with_seed);
use lib 't/lib';
use Dumbbench;
use SyntheticInstance;

with_seed(40101, sub {
  # 1. Faster verdict (B is 2x faster than A)
  {
    my $b = Dumbbench->new(samples => 20, warmup_runs => 0, resamples => 500, rope_threshold => 0.02);
    $b->add_instances(
      SyntheticInstance->new(name => 'A', run_timings => [2.00, 2.02, 1.98, 2.01, 1.99]),
      SyntheticInstance->new(name => 'B', run_timings => [1.00, 1.01, 0.99, 1.00, 1.00]),
    );
    $b->run;
    my $cmp = $b->compare('A', 'B');
    is($cmp->{verdict}, 'faster', '2x faster B gives verdict=faster');
    is($cmp->{paired}, 1, 'interleaved run auto-enables paired=1');
    ok(abs($cmp->{pct_change} - (-50.0)) < 1.0, 'pct_change ~ -50%');
    ok(exists $cmp->{mann_whitney}{u_stat} && exists $cmp->{mann_whitney}{p_value}, 'mann_whitney populated');
    like($cmp->{summary_text}, qr/faster/, 'summary_text mentions faster');
  }

  # 2. Slower verdict (B is 2x slower than A)
  {
    my $b = Dumbbench->new(samples => 20, warmup_runs => 0, resamples => 500, rope_threshold => 0.02);
    my $ia = SyntheticInstance->new(name => 'A', run_timings => [1.00, 1.01, 0.99]);
    my $ib = SyntheticInstance->new(name => 'B', run_timings => [2.00, 2.02, 1.98]);
    $b->add_instances($ia, $ib);
    $b->run;
    my $cmp = $b->compare($ia, $ib);
    is($cmp->{verdict}, 'slower', '2x slower B gives verdict=slower');
    ok(abs($cmp->{pct_change} - 100.0) < 1.0, 'pct_change ~ +100%');
  }

  # 3. Equivalent verdict (within ROPE +/- 2%)
  {
    my $b = Dumbbench->new(samples => 30, warmup_runs => 0, resamples => 500, rope_threshold => 0.02);
    $b->add_instances(
      SyntheticInstance->new(name => 'A', run_timings => [1.000, 1.001, 0.999]),
      SyntheticInstance->new(name => 'B', run_timings => [1.005, 1.006, 1.004]),
    );
    $b->run;
    my $cmp = $b->compare('A', 'B');
    is($cmp->{verdict}, 'equivalent', '0.5% diff inside 2% ROPE gives verdict=equivalent');
  }

  # 4. Inconclusive verdict (noisy samples straddling ROPE)
  {
    my $b = Dumbbench->new(samples => 20, warmup_runs => 0, resamples => 500, rope_threshold => 0.02);
    $b->add_instances(
      SyntheticInstance->new(name => 'A', run_timings => [0.90, 1.10, 0.95, 1.05, 1.00]),
      SyntheticInstance->new(name => 'B', run_timings => [0.92, 1.15, 0.96, 1.08, 1.02]),
    );
    $b->run;
    my $cmp = $b->compare('A', 'B');
    is($cmp->{verdict}, 'inconclusive', 'noisy straddling CI gives verdict=inconclusive');
  }

  # 5. Interleaved paired vs sequential unpaired under linear drift
  {
    my $b_inter = Dumbbench->new(samples => 24, warmup_runs => 0, interleaved => 1, estimator => 'mean', resamples => 500);
    $b_inter->add_instances(
      SyntheticInstance->new(name => 'A', run_timings => sub { my $i = shift; 10.0 + 0.5 * $i }),
      SyntheticInstance->new(name => 'B', run_timings => sub { my $i = shift; 11.0 + 0.5 * $i }),
    );
    $b_inter->run;
    my $c_inter = $b_inter->compare('A', 'B');
    is($c_inter->{paired}, 1, 'interleaved sets paired=1');

    my $b_seq = Dumbbench->new(samples => 24, warmup_runs => 0, interleaved => 0, estimator => 'mean', resamples => 500);
    $b_seq->add_instances(
      SyntheticInstance->new(name => 'A', run_timings => sub { my $i = shift; 10.0 + 0.5 * $i }),
      SyntheticInstance->new(name => 'B', run_timings => sub { my $i = shift; 11.0 + 0.5 * $i }),
    );
    $b_seq->run;
    my $c_seq = $b_seq->compare('A', 'B');
    is($c_seq->{paired}, 0, 'sequential sets paired=0');

    my $w_inter = $c_inter->{diff}{ci_high} - $c_inter->{diff}{ci_low};
    my $w_seq   = $c_seq->{diff}{ci_high}   - $c_seq->{diff}{ci_low};
    cmp_ok($w_inter, '<', 0.2 * $w_seq, "paired interleaved CI width ($w_inter) << sequential unpaired ($w_seq)");
  }

  # 6. Error guards on compare()
  {
    my $b = Dumbbench->new(samples => 6, warmup_runs => 0, resamples => 100);
    $b->add_instances(SyntheticInstance->new(name => 'A', run_timings => [1.0]));
    $b->run;
    eval { $b->compare('A', 'MISSING') };
    like($@, qr/No benchmark instance named/, 'compare croaks on unknown instance name');
  }

  # 7. compare_samples() direct call
  {
    my $c = Dumbbench::compare_samples([10, 10, 10, 10, 10], [5, 5, 5, 5, 5], { resamples => 200 });
    is($c->{verdict}, 'faster', 'compare_samples works directly');
    is($c->{paired}, 0, 'compare_samples defaults to paired=0');
  }
});

done_testing();
