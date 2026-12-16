#!/usr/bin/env perl
use strict;
use warnings;

use Benchmark::Dumb qw(cmpthese);

cmpthese( 500.01, { a => '++$main::i', b => '$main::i = ($main::i || 1) * 2' } );

