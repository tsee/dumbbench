use strict;
use warnings;
use Config;
use Test::More tests => 11;
use lib 't/lib';
use Dumbbench;
use Dumbbench::Instance::PerlSub;
use SyntheticInstance;

# 1. Interleaved vs sequential execution order
{
  my @order;
  my $b_inter = Dumbbench->new(
    samples     => 4,
    warmup_runs => 0,
    interleaved => 1,
    resamples   => 200,
  );
  $b_inter->add_instances(
    SyntheticInstance->new(name => 'A', run_timings => sub { push @order, 'A'; 1.0 }),
    SyntheticInstance->new(name => 'B', run_timings => sub { push @order, 'B'; 2.0 }),
  );
  $b_inter->run;
  is($b_inter->{_ran_interleaved}, 1, 'interleaved => 1 sets _ran_interleaved');
  is_deeply(\@order, [qw(A B B A A B B A)], 'interleaved => 1 alternates block order A,B,B,A...');

  @order = ();
  my $b_seq = Dumbbench->new(
    samples     => 4,
    warmup_runs => 0,
    interleaved => 0,
    resamples   => 200,
  );
  $b_seq->add_instances(
    SyntheticInstance->new(name => 'A', run_timings => sub { push @order, 'A'; 1.0 }),
    SyntheticInstance->new(name => 'B', run_timings => sub { push @order, 'B'; 2.0 }),
  );
  $b_seq->run;
  is($b_seq->{_ran_interleaved}, 0, 'interleaved => 0 sets _ran_interleaved = 0');
  is_deeply(\@order, [qw(A A A A B B B B)], 'interleaved => 0 runs sequentially');
}

# 2. Two-stage stopping discards pilot completely
{
  my $b = Dumbbench->new(
    initial_runs         => 10,
    target_rel_precision => 0.05,
    max_iterations       => 50,
    stopping             => 'two_stage',
    resamples            => 300,
  );
  my $inst = SyntheticInstance->new(
    name        => 'twostage',
    run_timings => sub {
      my $idx = shift;
      return ($idx < 10) ? 100.0 : (1.00 + (($idx % 2 == 0) ? 0.01 : -0.01));
    },
  );
  $b->add_instances($inst);
  $b->run;

  is($inst->pilot_runs, 10, 'pilot_runs recorded as 10');
  ok(abs($inst->result->median - 1.00) < 0.02, 'two-stage discards contaminated pilot (100.0)');
  cmp_ok($inst->result->sample_count, '>=', 10, 'stage 2 collected >= initial_runs');
  cmp_ok($inst->result->sample_count, '<=', 50, 'stage 2 capped at max_iterations');
}

# 3. Optional fork isolation mode
{
  SKIP: {
    skip 'fork isolation requires Unix d_fork', 2
      if $^O eq 'MSWin32' || !$Config{d_fork};

    my $parent_counter = 0;
    my $b = Dumbbench->new(
      samples        => 6,
      warmup_runs    => 0,
      isolation      => 'fork',
      resamples      => 200,
    );
    my $sub = Dumbbench::Instance::PerlSub->new(
      name => 'forked',
      code => sub { $parent_counter++; my $x = 1 + 1; },
    );
    $sub->calibrate_batch();
    $parent_counter = 0;
    $b->add_instances($sub);
    $b->run;

    is($parent_counter, 0, 'fork isolation executes measurement samples in child processes');
    cmp_ok($sub->result->raw_number, '>', 0, 'fork isolation returns positive timing');
  }
}

# 4. Invalid isolation mode croaks
eval { Dumbbench->new(isolation => 'bogus') };
like($@, qr/Invalid isolation mode/, 'invalid isolation mode croaks');
