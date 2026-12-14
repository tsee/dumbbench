use strict;
use warnings;
use Test::More tests => 17;
use Dumbbench qw(black_box);

# 1. Native monotonic clock
{
  my $t1 = Dumbbench::_xs_clock_now();
  my $t2 = Dumbbench::_xs_clock_now();
  ok(defined($t1) && $t1 >= 0, '_xs_clock_now returns non-negative time');
  cmp_ok($t2, '>=', $t1, '_xs_clock_now is monotonic non-decreasing');

  my $res = Dumbbench::_xs_clock_resolution_ns();
  cmp_ok($res, '>', 0, '_xs_clock_resolution_ns > 0');

  my $src = Dumbbench::_xs_clock_source();
  ok(defined($src) && length($src) > 0, "_xs_clock_source returns '$src'");
}

# 2. _xs_time_sub
{
  my $cnt = 0;
  $_ = 'keep_defsv';
  my $dt = Dumbbench::_xs_time_sub(sub { $cnt++; my $x = 1 + 1; }, 100);
  is($cnt, 100, '_xs_time_sub executes coderef exactly N times');
  is($_, 'keep_defsv', '_xs_time_sub preserves $_');
  cmp_ok($dt, '>=', 0, '_xs_time_sub returns non-negative duration');

  eval { Dumbbench::_xs_time_sub('not_a_coderef', 10) };
  like($@, qr/code reference/, '_xs_time_sub rejects non-coderef');

  eval { Dumbbench::_xs_time_sub(sub { 1 }, 0) };
  like($@, qr/must be >= 1/, '_xs_time_sub rejects n <= 0');
}

# 3. black_box context preservation
{
  # Void context
  black_box(1, 2, 3);
  pass('black_box in void context succeeds');

  # Scalar context
  my $s0 = black_box();
  ok(!defined($s0), 'black_box() in scalar context returns undef');

  my $s1 = black_box(42);
  is($s1, 42, 'black_box(42) in scalar context returns 42');

  my $s2 = black_box(10, 20, 30);
  is($s2, 30, 'black_box(10, 20, 30) in scalar context returns last element');

  # List context
  my @l0 = black_box();
  is_deeply(\@l0, [], 'black_box() in list context returns empty list');

  my @l1 = black_box('a');
  is_deeply(\@l1, ['a'], "black_box('a') in list context returns ('a')");

  my @l3 = black_box(1, 'two', 3.5);
  is_deeply(\@l3, [1, 'two', 3.5], 'black_box(1, two, 3.5) in list context preserves all items');

  # Reference passthrough
  my $ref = { k => 'v' };
  is(black_box($ref), $ref, 'black_box preserves reference identity');
}
