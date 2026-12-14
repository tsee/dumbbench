use strict;
use warnings;
use Config;
use Test::More tests => 17;
use JSON::PP ();
use Dumbbench;
use Dumbbench::Instance::PerlSub;
use Dumbbench::Instance::Cmd;

# 1. CPU-bound PerlSub records cpu_info, cpu_time, cpu_ratio, and JSON fields
{
  my $avail = Dumbbench::_xs_cpu_clock_available(0);
  SKIP: {
    skip 'Thread CPU clock unavailable on this platform', 8 unless $avail;

    my $b = Dumbbench->new(
      samples        => 15,
      warmup_seconds => 0.02,
      resamples      => 200,
    );
    my $sub = Dumbbench::Instance::PerlSub->new(
      name => 'cpu_work',
      code => sub { my $s = 0; $s += $_ for 1 .. 200; return $s; },
    );
    $b->add_instances($sub);
    $b->run;

    my $res = $sub->result;
    my $ci  = $res->cpu_info;
    ok(ref($ci) eq 'HASH', 'cpu_info populated on CPU-bound PerlSub');
    cmp_ok($res->cpu_time, '>=', 0, 'cpu_time >= 0');
    cmp_ok($res->cpu_ratio, '>=', 0, 'cpu_ratio >= 0');
    is($ci->{scope}, 'thread', 'PerlSub uses thread CPU scope');

    my $tbl = $b->summary_table({ ascii => 1, show_cpu => 1 });
    like($tbl, qr/Name\s+Estimate\s+95% CI\s+p95\s+Outliers\s+CPU%\s+Distribution/, 'summary_table show_cpu => 1 includes CPU% column');

    my $tbl_def = $b->summary_table({ ascii => 1 });
    unlike($tbl_def, qr/\bCPU%\b/, 'summary_table omits CPU% column by default');

    my $md = $b->markdown_table({ ascii => 1, show_cpu => 1 });
    like($md, qr/\| Outliers \| CPU% \|/, 'markdown_table show_cpu => 1 includes CPU% column');

    my $dec = JSON::PP->new->utf8->decode($b->to_json);
    ok(ref($dec->{benchmarks}{cpu_work}{cpu}) eq 'HASH' && defined($dec->{environment}{cpu_clock_source}),
       'JSON baseline captures cpu metrics and cpu_clock_source');
  }
}

# 2. Idle/sleep PerlSub triggers low-CPU warning when clock resolution is fine enough
{
  my $avail  = Dumbbench::_xs_cpu_clock_available(0);
  my $res_ns = $avail ? Dumbbench::_xs_cpu_clock_resolution_ns(0) : 0;
  SKIP: {
    skip 'Thread CPU clock unavailable or too coarse for 90ms sleep test', 2
      unless $avail && ($res_ns * 1e-9) <= 0.01;

    my $b = Dumbbench->new(
      samples        => 6,
      warmup_runs    => 0,
      resamples      => 200,
    );
    my $slp = Dumbbench::Instance::PerlSub->new(
      name => 'sleeper',
      code => sub { select(undef, undef, undef, 0.016); },
    );
    $b->add_instances($slp);
    $b->run;

    cmp_ok($slp->result->cpu_ratio, '<', 0.50, 'sleeping PerlSub has cpu_ratio < 0.50');
    ok(scalar(grep { /Low CPU utilization/ } @{$slp->result->warnings}) >= 1,
       'sleeping PerlSub emits Low CPU utilization warning');
  }

  # cpu_warnings => 0 suppresses the warning
  SKIP: {
    skip 'Thread CPU clock unavailable or too coarse for 90ms sleep test', 1
      unless $avail && ($res_ns * 1e-9) <= 0.01;

    my $bq = Dumbbench->new(
      samples        => 6,
      warmup_runs    => 0,
      resamples      => 200,
      cpu_warnings   => 0,
    );
    my $slp = Dumbbench::Instance::PerlSub->new(
      name => 'sleeper_quiet',
      code => sub { select(undef, undef, undef, 0.016); },
    );
    $bq->add_instances($slp);
    $bq->run;
    is(scalar(grep { /Low CPU utilization/ } @{$slp->result->warnings}), 0,
       'cpu_warnings => 0 suppresses Low CPU utilization warning');
  }
}

# 3. track_cpu => 0 omits cpu_info
{
  my $b = Dumbbench->new(samples => 8, warmup_runs => 0, track_cpu => 0, resamples => 200);
  my $sub = Dumbbench::Instance::PerlSub->new(name => 'nocpu', code => sub { my $x = 1 + 1; });
  $b->add_instances($sub);
  $b->run;
  ok(!defined($sub->result->cpu_info), 'track_cpu => 0 omits cpu_info');
  ok(!defined($sub->result->cpu_time), 'track_cpu => 0 returns undef cpu_time');
}

# 4. isolation => 'fork' propagates cpu_info from child to parent
{
  SKIP: {
    skip 'fork isolation requires Unix d_fork and CPU clock', 2
      if $^O eq 'MSWin32' || !$Config{d_fork} || !Dumbbench::_xs_cpu_clock_available(0);

    my $b = Dumbbench->new(samples => 5, warmup_runs => 0, isolation => 'fork', resamples => 200);
    my $sub = Dumbbench::Instance::PerlSub->new(
      name => 'fork_cpu',
      code => sub { my $s = 0; $s += $_ for 1 .. 500; return $s; },
    );
    $sub->calibrate_batch();
    $b->add_instances($sub);
    $b->run;
    ok(ref($sub->result->cpu_info) eq 'HASH', 'fork isolation captures cpu_info');
    cmp_ok($sub->result->cpu_time, '>=', 0, 'fork isolation records cpu_time >= 0');
  }
}

# 5. Cmd uses children scope on POSIX and never emits low-CPU warning
{
  SKIP: {
    skip 'Children CPU clock unavailable on this platform', 2
      unless Dumbbench::_xs_cpu_clock_available(2);

    my $b = Dumbbench->new(samples => 5, warmup_runs => 0, subtract_dry_run => 0, resamples => 200);
    my $cmd = Dumbbench::Instance::Cmd->new(
      name    => 'cmd_sleep',
      command => [$^X, '-e', 'select(undef, undef, undef, 0.015)'],
    );
    $b->add_instances($cmd);
    $b->run;
    is($cmd->result->cpu_info->{scope}, 'children', 'Cmd records children CPU scope');
    is(scalar(grep { /Low CPU utilization/ } @{$cmd->result->warnings}), 0,
       'Cmd does not emit Low CPU utilization warning');
  }
}
