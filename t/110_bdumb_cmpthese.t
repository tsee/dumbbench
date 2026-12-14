use strict;
use warnings;
use Test::More tests => 17;
use Capture::Tiny qw(capture);
use Benchmark::Dumb qw(:all :hireswallclock);
use Dumbbench::Result;

# 1. Negative count croaks
eval { timeit(-1, sub { 1 }) };
like($@, qr/negative-value variant/i, 'negative COUNT croaks');

# 2. iters() returns nsamples
my $dummy_base = timeit(6, sub { my $x = 1 });
is($dummy_base->iters, $dummy_base->_result->nsamples, 'iters() matches nsamples');

# 3. Deterministic cmpthese on pre-built Benchmark::Dumb objects
my $mk = sub {
  my ($name, $timing, $unc) = @_;
  return $dummy_base->_new(
    name   => $name,
    result => Dumbbench::Result->new(timing => $timing, uncertainty => $unc, nsamples => 100),
  );
};

my $results = {
  slow => $mk->('slow', 0.10, 0.001),   # 10/s
  mid  => $mk->('mid',  0.05, 0.0005),  # 20/s
  fast => $mk->('fast', 0.02, 0.0002),  # 50/s
};

my ($out_none, $err_none) = capture {
  my $rows = cmpthese($results, undef, 'none');
  is(scalar(@$rows), 4, 'cmpthese returns header + 3 rows');
  is_deeply($rows->[0], ['', 'Rate/s', 'Precision/s', 'slow', 'mid', 'fast'], 'header columns ordered slowest to fastest');
  is($rows->[1][0], 'slow', 'row 1 is slowest');
  is($rows->[2][0], 'mid',  'row 2 is middle');
  is($rows->[3][0], 'fast', 'row 3 is fastest');

  # Diagonals are '--'
  is($rows->[1][3], '--', 'slow vs slow is --');
  is($rows->[2][4], '--', 'mid vs mid is --');
  is($rows->[3][5], '--', 'fast vs fast is --');

  # Ratios: fast (50/s) vs slow (10/s) is +400%; slow vs fast is -80%
  like($rows->[3][3], qr/\A400(?:\.0)?/, 'fast vs slow shows ~400%');
  like($rows->[1][5], qr/\A-80(?:\.0)?/, 'slow vs fast shows ~-80%');
};
is($out_none, '', "cmpthese(..., 'none') prints nothing to stdout");

# 4. Printed cmpthese table
my ($out_tbl, $err_tbl) = capture {
  cmpthese($results);
};
like($out_tbl, qr/Rate\/s.*Precision\/s/, 'printed cmpthese includes Rate/s and Precision/s headers');
like($out_tbl, qr/slow.*mid.*fast/s, 'printed cmpthese lists all instances');

# 5. Live cmpthese with fractional precision count
{
  my ($out, $err) = capture {
    my $rows = cmpthese(6.5, { a => sub { my $x = 1 + 1 }, b => sub { my $x = 2 * 3 } }, 'none');
    is(scalar(@$rows), 3, 'live cmpthese returns header + 2 rows');
  };
  is($out, '', 'live cmpthese none prints nothing');
}
