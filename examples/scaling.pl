#!/usr/bin/env perl
use strict;
use warnings;

use Dumbbench qw(black_box);

my $scaling = Dumbbench->scaling(
    sizes          => [100, 400, 1600, 6400],
    samples        => 30,
    warmup_seconds => 0.05,
    setup          => sub {
        my ($n) = @_;
        return [ reverse 1 .. $n ];
    },
    targets => [
        [
            linear_sum => sub {
                my ($n, $arr) = @_;
                my $s = 0;
                $s += $_ for @$arr;
                black_box($s);
            },
        ],
        [
            sort_nums => sub {
                my ($n, $arr) = @_;
                my @sorted = sort { $a <=> $b } @$arr;
                black_box(\@sorted);
            },
        ],
    ],
);

$scaling->run;
print $scaling->summary_table;
