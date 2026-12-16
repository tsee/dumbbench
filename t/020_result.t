use strict;
use warnings;
use Test::More tests => 16;
use Dumbbench::Result;

my $r = Dumbbench::Result->new(
  timing      => 1.5,
  uncertainty => 0.1,
  nsamples    => 25,
);

isa_ok($r, 'Dumbbench::Result');
isa_ok($r, 'Number::WithError');
is($r->nsamples, 25, 'nsamples preserved');
ok(abs($r->raw_number - 1.5) < 1e-12, 'raw_number matches timing');
ok(abs($r->raw_error->[0] - 0.1) < 1e-12, 'raw_error matches uncertainty');
like("$r", qr/1\.5/, 'stringification contains timing');

# Cloning via ->new preserves nsamples and value
my $clone = $r->new;
isa_ok($clone, 'Dumbbench::Result');
is($clone->nsamples, 25, 'cloned result preserves nsamples');
ok(abs($clone->raw_number - 1.5) < 1e-12, 'cloned result preserves raw_number');

# Arithmetic error propagation: (5 +/- 2) - (3 +/- 1) == 2 +/- sqrt(5)
my $a = Dumbbench::Result->new(timing => 5, uncertainty => 2, nsamples => 10);
my $b = Dumbbench::Result->new(timing => 3, uncertainty => 1, nsamples => 10);
my $diff = $a - $b;
ok(abs($diff->raw_number - 2.0) < 1e-12, 'subtraction propagates value');
ok(abs($diff->raw_error->[0] - sqrt(5)) < 1e-9, 'subtraction propagates Gaussian uncertainty');

my $sum = $a + $b;
ok(abs($sum->raw_number - 8.0) < 1e-12, 'addition propagates value');

my $ratio = $a / $b;
ok(abs($ratio->raw_number - (5.0 / 3.0)) < 1e-12, 'division propagates value');

# Missing required parameters (when 'timing' is present) must croak
for my $missing (
  { timing => 1.0, nsamples => 10 },
  { timing => 1.0, uncertainty => 0.1 },
) {
  eval { Dumbbench::Result->new(%$missing) };
  ok($@, 'missing required parameter croaks');
}
eval { Dumbbench::Result->new(timing => undef, uncertainty => 0.1, nsamples => 10) };
ok($@, 'undef timing croaks');
