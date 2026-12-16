#!/usr/bin/env perl
use strict;
use warnings;

use Benchmark::Dumb qw(cmpthese timethese);
use Data::Dumper;

my $results = timethese( 100.01, { a => '++$main::i', b => '$main::i = ($main::i || 1) * 2' } );
print Dumper( $results );

my $rc = cmpthese( $results );
print Dumper( $rc );
