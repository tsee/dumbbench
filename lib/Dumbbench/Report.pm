package Dumbbench::Report;
use strict;
use warnings;
use List::Util qw(min max);

my @UNICODE_BLOCKS = (
  ' ', "\x{2581}", "\x{2582}", "\x{2583}",
  "\x{2584}", "\x{2585}", "\x{2586}", "\x{2587}", "\x{2588}",
);

my @ASCII_BLOCKS = (' ', '.', ':', '-', '=', '+', '*', '#', '%', '@');

sub detect_ascii {
  my ($opts) = @_;
  $opts ||= {};
  return $opts->{ascii} ? 1 : 0 if defined $opts->{ascii};
  return 1 if $^O eq 'MSWin32';
  for my $k (qw(LC_ALL LC_CTYPE LANG)) {
    my $v = $ENV{$k};
    next unless defined($v) && length($v);
    return $v =~ /UTF-?8/i ? 0 : 1;
  }
  return 1;
}

sub sparkline {
  my ($samples, $opts) = @_;
  $opts ||= {};
  my $bins  = defined($opts->{bins}) ? $opts->{bins} : 16;
  $bins = 4 if $bins < 4;
  my $ascii = detect_ascii($opts);
  my $chars = $ascii ? \@ASCII_BLOCKS : \@UNICODE_BLOCKS;
  my $max_idx = scalar(@$chars) - 1;

  return '' unless ref($samples) eq 'ARRAY' && @$samples;

  my $lo = min(@$samples);
  my $hi = max(@$samples);
  if ($hi <= $lo) {
    my $mid = $chars->[int($max_idx / 2)];
    return $mid x $bins;
  }

  my @counts = (0) x $bins;
  my $span = $hi - $lo;
  for my $x (@$samples) {
    my $b = int((($x - $lo) / $span) * $bins);
    $b = $bins - 1 if $b >= $bins;
    $b = 0 if $b < 0;
    $counts[$b]++;
  }

  my $cmax = max(@counts) || 1;
  my $out = '';
  for my $c (@counts) {
    if ($c == 0) {
      $out .= $chars->[0];
    }
    else {
      my $idx = 1 + int((($c / $cmax) * ($max_idx - 1)) + 0.5);
      $idx = $max_idx if $idx > $max_idx;
      $out .= $chars->[$idx];
    }
  }
  return $out;
}

sub format_duration {
  my ($sec, $opts) = @_;
  $opts ||= {};
  return '0 s' unless defined $sec;
  if ($opts->{float}) {
    return sprintf('%.6f s', $sec);
  }
  my $abs = abs($sec);
  my $ascii = detect_ascii($opts);
  if ($abs == 0) {
    return '0.000 s';
  }
  elsif ($abs < 1e-6) {
    return sprintf('%.2f ns', $sec * 1e9);
  }
  elsif ($abs < 1e-3) {
    my $unit = $ascii ? 'us' : "\x{00b5}s";
    return sprintf('%.2f %s', $sec * 1e6, $unit);
  }
  elsif ($abs < 1.0) {
    return sprintf('%.2f ms', $sec * 1e3);
  }
  return sprintf('%.4f s', $sec);
}

sub summary_table {
  my ($bench, $opts) = @_;
  $opts ||= {};
  my $ascii = detect_ascii($opts);
  my @instances = $bench->instances;
  return '' unless @instances;

  my $show_cpu = $opts->{show_cpu} ? 1 : 0;
  my @headers = ('Name', 'Estimate', '95% CI', 'p95', 'Outliers', ($show_cpu ? ('CPU%') : ()), 'Distribution');
  my @rows;
  my @warnings;

  for my $inst (@instances) {
    my $res = $inst->result;
    next unless $res;
    my $name = defined($inst->name) ? $inst->name : '(unnamed)';
    my $ci   = $res->ci;
    my $q    = $res->quantiles;
    my $outl = $res->outliers;
    my $raw  = $res->raw_samples;
    my $n    = $res->sample_count || 0;

    my $est_s = format_duration($ci->{estimate}, { %$opts, ascii => $ascii });
    my $ci_s  = sprintf('[%s, %s]',
      format_duration($ci->{ci_low},  { %$opts, ascii => $ascii }),
      format_duration($ci->{ci_high}, { %$opts, ascii => $ascii }),
    );
    my $p95_s = defined($q->{p95})
      ? format_duration($q->{p95}, { %$opts, ascii => $ascii })
      : '-';
    my $out_s = ($outl && defined($outl->{total_outliers}))
      ? sprintf('%d/%d', $outl->{total_outliers}, $n)
      : '0/' . $n;
    my $spk = @$raw ? sparkline($raw, { ascii => $ascii, bins => 14 }) : '';

    my @row = ($name, $est_s, $ci_s, $p95_s, $out_s);
    if ($show_cpu) {
      my $ratio = $res->can('cpu_ratio') ? $res->cpu_ratio : undef;
      push @row, defined($ratio) ? sprintf('%.0f%%', $ratio * 100.0) : '-';
    }
    push @row, $spk;
    push @rows, \@row;

    for my $w (@{$res->warnings}) {
      push @warnings, "$name: Warning: $w";
    }
  }

  my @widths = map { length($_) } @headers;
  for my $r (@rows) {
    for my $i (0 .. $#headers) {
      my $l = length($r->[$i]);
      $widths[$i] = $l if $l > $widths[$i];
    }
  }

  my @fmt_cols = ((map { "%-${_}s" } @widths[0 .. $#widths - 1]), '%s');
  my $fmt = join('  ', @fmt_cols) . "\n";
  my $sep = join('  ', map { '-' x $_ } @widths) . "\n";
  my $out = '';
  $out .= sprintf($fmt, @headers);
  $out .= $sep;
  for my $r (@rows) {
    $out .= sprintf($fmt, @$r);
  }

  if (@instances >= 2 && $bench->can('compare')) {
    my $base = $instances[0];
    if ($base->result) {
      $out .= "\nComparisons vs " . (defined($base->name) ? $base->name : 'baseline') . ":\n";
      for my $i (1 .. $#instances) {
        next unless $instances[$i]->result;
        my $cmp = $bench->compare($base, $instances[$i], $opts);
        $out .= '  ' . $cmp->{summary_text} . "\n";
      }
    }
  }

  if (!$opts->{no_env_warnings} && $bench->can('environment_warnings')) {
    for my $w (@{$bench->environment_warnings($opts)}) {
      push @warnings, "Environment: Warning: $w";
    }
  }

  if (@warnings) {
    $out .= "\n" . join("\n", @warnings) . "\n";
  }

  return $out;
}

sub _print_utf8_safe {
  my ($fh, $text) = @_;
  $fh ||= \*STDOUT;
  if ($text =~ /[^\x00-\x7f]/) {
    my $has_utf8_layer = eval { grep { /utf8|encoding/i } PerlIO::get_layers($fh) };
    if (!$has_utf8_layer) {
      require Encode;
      print {$fh} Encode::encode('UTF-8', $text);
      return;
    }
  }
  print {$fh} $text;
}

sub print_summary {
  my ($bench, $opts, $fh) = @_;
  _print_utf8_safe($fh, summary_table($bench, $opts));
}

sub _md_escape {
  my ($s) = @_;
  $s = '' unless defined $s;
  $s =~ s/\|/\\|/g;
  return $s;
}

sub markdown_table {
  my ($bench, $opts) = @_;
  $opts ||= {};
  my $ascii = detect_ascii($opts);
  my @instances = $bench->instances;
  return '' unless @instances;

  my $show_cpu = $opts->{show_cpu} ? 1 : 0;
  my @rows;
  my @warnings;
  for my $inst (@instances) {
    my $res = $inst->result;
    next unless $res;
    my $name = _md_escape(defined($inst->name) ? $inst->name : '(unnamed)');
    my $ci   = $res->ci;
    my $q    = $res->quantiles;
    my $outl = $res->outliers;
    my $n    = $res->sample_count || 0;

    my $est_s = format_duration($ci->{estimate}, { %$opts, ascii => $ascii });
    my $ci_s  = sprintf('[%s, %s]',
      format_duration($ci->{ci_low},  { %$opts, ascii => $ascii }),
      format_duration($ci->{ci_high}, { %$opts, ascii => $ascii }),
    );
    my $p95_s = defined($q->{p95})
      ? format_duration($q->{p95}, { %$opts, ascii => $ascii })
      : '-';
    my $out_s = ($outl && defined($outl->{total_outliers}))
      ? sprintf('%d/%d', $outl->{total_outliers}, $n)
      : '0/' . $n;

    my @row = ($name, $est_s, $ci_s, $p95_s, $out_s);
    if ($show_cpu) {
      my $ratio = $res->can('cpu_ratio') ? $res->cpu_ratio : undef;
      push @row, defined($ratio) ? sprintf('%.0f%%', $ratio * 100.0) : '-';
    }
    push @rows, \@row;
    for my $w (@{$res->warnings}) {
      push @warnings, "$name: Warning: $w";
    }
  }

  my $out = $show_cpu
    ? "| Name | Estimate | 95% CI | p95 | Outliers | CPU% |\n| :--- | ---: | ---: | ---: | ---: | ---: |\n"
    : "| Name | Estimate | 95% CI | p95 | Outliers |\n| :--- | ---: | ---: | ---: | ---: |\n";
  for my $r (@rows) {
    $out .= '| ' . join(' | ', @$r) . " |\n";
  }

  if (@instances >= 2 && $bench->can('compare')) {
    my $base = $instances[0];
    if ($base->result) {
      my $bname = _md_escape(defined($base->name) ? $base->name : 'baseline');
      $out .= "\n**Comparisons vs $bname:**\n\n";
      for my $i (1 .. $#instances) {
        next unless $instances[$i]->result;
        my $cmp = $bench->compare($base, $instances[$i], $opts);
        $out .= '- ' . $cmp->{summary_text} . "\n";
      }
    }
  }

  if (!$opts->{no_env_warnings} && $bench->can('environment_warnings')) {
    for my $w (@{$bench->environment_warnings($opts)}) {
      push @warnings, "Environment: Warning: $w";
    }
  }

  if (@warnings) {
    $out .= "\n**Warnings:**\n\n";
    $out .= "- $_\n" for @warnings;
  }

  return $out;
}

sub print_markdown {
  my ($bench, $opts, $fh) = @_;
  _print_utf8_safe($fh, markdown_table($bench, $opts));
}

1;

__END__

=encoding utf8

=head1 NAME

Dumbbench::Report - Terminal summary tables, sparklines, and Markdown reports

=head1 SYNOPSIS

  use Dumbbench;
  use Dumbbench::Report;

  my $bench = Dumbbench->new(samples => 50);
  # ... add instances and $bench->run ...

  Dumbbench::Report::print_summary($bench);
  Dumbbench::Report::print_markdown($bench, { ascii => 1 });

=head1 DESCRIPTION

Provides zero-dependency terminal and Markdown reporting for L<Dumbbench>,
including UTF-8/ASCII sparkline distributions, adaptive duration formatting,
pairwise comparison summaries, and conditional diagnostic/environment warnings.

=head1 FUNCTIONS

=over 4

=item B<summary_table($bench, \%opts)>

Returns a formatted terminal table string with C<Estimate>, C<95% CI>, C<p95>,
C<Outliers>, optional C<CPU%> (when C<< show_cpu => 1 >>), C<Distribution>
sparkline, pairwise comparisons (for 2+ instances), and conditional warnings.

=item B<print_summary($bench, \%opts, [$fh])>

Prints C<summary_table()> to C<$fh> (default C<STDOUT>), UTF-8 encoding
non-ASCII output only if C<$fh> lacks a UTF-8/encoding PerlIO layer.

=item B<markdown_table($bench, \%opts)>

Returns a GitHub Flavored Markdown pipe table (including C<CPU%> when
C<< show_cpu => 1 >>) plus comparison and warning sections.

=item B<print_markdown($bench, \%opts, [$fh])>

Prints C<markdown_table()> using the same UTF-8-safe filehandle logic.

=item B<sparkline(\@samples, \%opts)>

Renders a compact Unicode (or ASCII when C<< ascii => 1 >>) histogram
sparkline across C<bins> (default C<16>).

=item B<format_duration($seconds, \%opts)>

Formats durations cleanly as C<ns>, C<µs>/C<us>, C<ms>, or C<s> (or fixed
decimals when C<< float => 1 >>).

=item B<detect_ascii(\%opts)>

A defined C<ascii> option forces ASCII (true) or Unicode (false).
Otherwise, use ASCII on C<MSWin32> or if the first non-empty value of
C<LC_ALL>, C<LC_CTYPE>, and C<LANG> does not indicate UTF-8.

=back

Options accepted by reporting functions include C<ascii>, C<float>,
C<show_cpu>, C<no_env_warnings>, and C<bins>.

=head1 ALGORITHMS AND REFERENCES

Uses equal-width histogram binning for sparklines and surfaces exact/bootstrap
confidence intervals, Tukey outlier counts, and ROPE comparison summaries
computed by L<Dumbbench> and L<Statistics::CaseResampling>.

=head1 SEE ALSO

L<Dumbbench>, L<Dumbbench::Result>, L<Dumbbench::Baseline>

=cut
