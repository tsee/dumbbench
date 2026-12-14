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
  return 1 if $opts->{ascii};
  return 1 if $^O eq 'MSWin32';
  for my $k (qw(LC_ALL LC_CTYPE LANG)) {
    my $v = $ENV{$k};
    return 0 if defined($v) && $v =~ /UTF-?8/i;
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

  my @headers = ('Name', 'Estimate', '95% CI', 'p95', 'Outliers', 'Distribution');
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

    push @rows, [$name, $est_s, $ci_s, $p95_s, $out_s, $spk];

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

    push @rows, [$name, $est_s, $ci_s, $p95_s, $out_s];
    for my $w (@{$res->warnings}) {
      push @warnings, "$name: Warning: $w";
    }
  }

  my $out = "| Name | Estimate | 95% CI | p95 | Outliers |\n";
  $out   .= "| :--- | ---: | ---: | ---: | ---: |\n";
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
