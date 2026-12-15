#!/usr/bin/env perl
use strict;
use warnings;

use Dumbbench qw(black_box);
use Dumbbench::Report;

my $haystack = 'abcdefghij' x 20 . 'needle' . 'klmnopqrst' x 20;

my $bench = Dumbbench->new(
    samples        => 40,
    warmup_seconds => 0.1,
);

$bench->add_instances(
    Dumbbench::Instance::PerlSub->new(
        name => 'index',
        code => sub { black_box(index($haystack, 'needle')) },
    ),
    Dumbbench::Instance::PerlSub->new(
        name => 'regex',
        code => sub { black_box($haystack =~ /needle/) },
    ),
);

$bench->run;

Dumbbench::Report::print_summary($bench, { show_cpu => 1 });
print "\n";
Dumbbench::Report::print_markdown($bench, { show_cpu => 1 });
print "\n";

my $cmp = $bench->compare('index', 'regex');
print "Direct compare(): $cmp->{summary_text}\n";
