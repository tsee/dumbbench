use strict;
use warnings;
use Test::More tests => 43;
use Capture::Tiny qw(capture);
use File::Spec;
use JSON::PP ();
use lib 't/lib';
use Dumbbench;
use Dumbbench::Scaling;
use SyntheticInstance;

# 1. Golden complexity model fits via fit_scaling()
{
  my @sizes = (10, 100, 1000, 10000);

  my $f_const = Dumbbench::Scaling::fit_scaling(\@sizes, [5.0, 5.05, 4.98, 5.02]);
  is($f_const->{best_model}, 'O(1)', 'constant series classified as O(1)');

  my @y_log = map { 2.0 * log($_) + 1.0 } @sizes;
  my $f_log = Dumbbench::Scaling::fit_scaling(\@sizes, \@y_log);
  is($f_log->{best_model}, 'O(log n)', 'logarithmic series classified as O(log n)');
  cmp_ok($f_log->{r_squared}, '>', 0.999, 'O(log n) R^2 > 0.999');

  my @y_lin = map { 0.01 * $_ + 0.01 } @sizes;
  my $f_lin = Dumbbench::Scaling::fit_scaling(\@sizes, \@y_lin);
  is($f_lin->{best_model}, 'O(n)', 'linear series classified as O(n)');
  cmp_ok($f_lin->{r_squared}, '>', 0.999, 'O(n) R^2 > 0.999');
  ok(abs($f_lin->{power_exponent} - 1.0) < 0.1, 'O(n) power_exponent ~ 1.0');

  my @y_nlogn = map { 0.001 * $_ * log($_) + 0.1 } @sizes;
  my $f_nlogn = Dumbbench::Scaling::fit_scaling(\@sizes, \@y_nlogn);
  is($f_nlogn->{best_model}, 'O(n log n)', 'n log n series classified as O(n log n)');
  cmp_ok($f_nlogn->{r_squared}, '>', 0.999, 'O(n log n) R^2 > 0.999');

  my @y_quad = map { 0.0001 * $_ * $_ + 0.001 } @sizes;
  my $f_quad = Dumbbench::Scaling::fit_scaling(\@sizes, \@y_quad);
  is($f_quad->{best_model}, 'O(n^2)', 'quadratic series classified as O(n^2)');
  cmp_ok($f_quad->{r_squared}, '>', 0.999, 'O(n^2) R^2 > 0.999');
  ok(abs($f_quad->{power_exponent} - 2.0) < 0.1, 'O(n^2) power_exponent ~ 2.0');
}

# 2. Deterministic multi-target Scaling run with setup + SyntheticInstance
{
  my @setup_calls;
  my $s = Dumbbench->scaling(
    sizes   => [100, 10, 1000, 100], # unsorted + duplicate -> [10, 100, 1000]
    setup   => sub {
      my ($n) = @_;
      push @setup_calls, $n;
      return { n => $n };
    },
    targets => [
      [ fast => sub { } ],
      [ slow => sub { } ],
    ],
    samples     => 10,
    warmup_runs => 0,
    resamples   => 200,
    instance_factory => sub {
      my ($tname, $n, $wrapped, $fixture) = @_;
      is($fixture->{n}, $n, "fixture passed for $tname at N=$n");
      my $val = ($tname eq 'fast') ? 1.0 : (0.01 * $n);
      return SyntheticInstance->new(name => $tname, run_timings => [$val]);
    },
  );
  $s->run;

  is_deeply(\@setup_calls, [10, 100, 1000], 'setup called once per sorted unique size');
  is_deeply([$s->sizes], [10, 100, 1000], 'sizes sorted and deduplicated');
  is_deeply([$s->target_names], [qw(fast slow)], 'target_names preserves ordered pairs');

  is($s->scaling_fit('fast')->{best_model}, 'O(1)', 'fast target fits O(1)');
  is($s->scaling_fit('slow')->{best_model}, 'O(n)', 'slow target fits O(n)');

  my $cmp = $s->compare_at(1000, 'fast', 'slow');
  is($cmp->{verdict}, 'slower', 'compare_at(1000) shows slow is slower than fast');

  my $tbl = $s->summary_table({ ascii => 1 });
  like($tbl, qr/Target\s+Size\s+Estimate\s+95% CI\s+p95/, 'scaling summary_table header present');
  like($tbl, qr/Scaling fits:/, 'scaling summary_table includes fits section');
  like($tbl, qr/fast:\s+O\(1\)/, 'scaling summary_table shows fast O(1)');

  my $md = $s->markdown_table({ ascii => 1 });
  like($md, qr/\A\| Target \| Size \| Estimate \| 95% CI \| p95 \|\n/, 'scaling markdown_table GFM header');
  like($md, qr/\*\*Scaling fits:\*\*/, 'scaling markdown_table includes fits');

  my $dec = JSON::PP->new->utf8->decode($s->to_json);
  is($dec->{type}, 'scaling', 'to_json sets type => scaling');
  is($dec->{schema_version}, 1, 'to_json sets schema_version => 1');
  ok(ref($dec->{targets}{slow}{fit}) eq 'HASH', 'to_json includes target fit');

  my $csv = $s->to_csv;
  like($csv, qr/\Atarget,size,estimator,estimate,/, 'to_csv starts with scaling header');
  like($csv, qr/"slow",1000,/, 'to_csv includes slow at 1000');
}

# 3. Live PerlSub scaling smoke test
{
  my $live = Dumbbench->scaling(
    sizes          => [10, 100, 1000],
    code           => sub { my ($n) = @_; my $s = 0; $s += $_ for 1 .. $n; return $s; },
    name           => 'sum_loop',
    samples        => 12,
    warmup_seconds => 0.01,
    resamples      => 200,
  );
  $live->run;
  ok(defined($live->result('sum_loop', 1000)), 'live scaling produced result for N=1000');
  cmp_ok(
    $live->result('sum_loop', 1000)->ci->{estimate},
    '>',
    $live->result('sum_loop', 10)->ci->{estimate},
    'live O(n) loop takes longer at N=1000 than N=10'
  );
}

# 4. CLI --sizes with --code, --name, --markdown, and --json
{
  my @inc = map { "-I$_" } ('blib/lib', 'blib/arch', grep { defined } @INC);
  my $cli = File::Spec->catfile('bin', 'dumbbench');

  my ($rc_md, $out_md, $err_md) = do {
    my $rc;
    my ($o, $e) = capture {
      $rc = system($^X, @inc, $cli, '--sizes=10,100', '--name=loop', '--code=my $s=0; $s+=$_ for 1..$N', '--samples=6', '--warmup=0', '--markdown', '--ascii');
    };
    ($rc, $o, $e);
  };
  is($rc_md, 0, 'CLI --sizes --markdown exits 0');
  like($out_md, qr/\| Target \| Size \| Estimate \|/, 'CLI --sizes --markdown prints scaling table');
  like($out_md, qr/\*\*Scaling fits:\*\*/, 'CLI --sizes --markdown prints scaling fits');

  my ($rc_js, $out_js, $err_js) = do {
    my $rc;
    my ($o, $e) = capture {
      $rc = system($^X, @inc, $cli, '--sizes=10,100', '--code=my $s=0; $s+=$_ for 1..$N', '--samples=6', '--warmup=0', '--json');
    };
    ($rc, $o, $e);
  };
  is($rc_js, 0, 'CLI --sizes --json exits 0');
  my $j = eval { JSON::PP->new->utf8->decode($out_js) };
  ok(ref($j) eq 'HASH' && ($j->{type} || '') eq 'scaling', 'CLI --sizes --json outputs scaling JSON');
}

# 5. Validation guards
eval { Dumbbench->scaling(sizes => [10], code => sub {}) };
like($@, qr/>= 2/, 'croaks when fewer than 2 sizes provided');
eval { Dumbbench->scaling(sizes => [10, 0], code => sub {}) };
like($@, qr/positive/, 'croaks on non-positive size');
eval { Dumbbench->scaling(sizes => [10, 20]) };
like($@, qr/targets|code/, 'croaks when neither targets nor code provided');
