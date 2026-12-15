#!/usr/bin/env perl
use strict;
use warnings;

use File::Temp qw(tempfile);
use Dumbbench qw(black_box);

my (undef, $baseline_file) = tempfile(
    'dumbbench-baseline-XXXXXX',
    TMPDIR => 1,
    UNLINK => 1,
    SUFFIX => '.json',
);

my $bench1 = Dumbbench->new(samples => 30, warmup_seconds => 0.05);
$bench1->add_instances(
    Dumbbench::Instance::PerlSub->new(
        name => 'work',
        code => sub { black_box(join(',', 1 .. 50)) },
    ),
);
$bench1->run;
$bench1->save_baseline($baseline_file);

my $bench2 = Dumbbench->new(samples => 30, warmup_seconds => 0.05);
$bench2->add_instances(
    Dumbbench::Instance::PerlSub->new(
        name => 'work',
        code => sub { black_box(join(',', 1 .. 50)) },
    ),
);
$bench2->run;

my $diff = $bench2->compare_to_baseline($baseline_file);
print "Baseline comparison:\n$diff->{summary_text}\n";
print "Regression detected: " . ($diff->{has_regression} ? 'yes' : 'no') . "\n";
