use strict;
use warnings;
use Test::More tests => 33;
use Capture::Tiny qw(capture);
use Statistics::CaseResampling qw(with_seed);
use lib 't/lib';
use Dumbbench;
use Dumbbench::Report;
use SyntheticInstance;

# Explicit overrides take precedence over the platform and locale defaults.
{
  local @ENV{qw(LC_ALL LC_CTYPE LANG)} = ('C', 'en_US.UTF-8', 'en_US.UTF-8');
  is(Dumbbench::Report::detect_ascii(), 1, 'LC_ALL beats LC_CTYPE and LANG');
  is(Dumbbench::Report::detect_ascii({ ascii => undef }), 1, 'undefined option uses locale');
  $ENV{LC_CTYPE} = $ENV{LANG} = "C";
  like(Dumbbench::Report::format_duration(5e-6, { ascii => 0 }), qr/\x{b5}s/, 'explicit Unicode in C locale');
  $ENV{LC_ALL} = '';
  $ENV{LANG} = "en_US.UTF-8";
  is(Dumbbench::Report::detect_ascii(), 1, 'LC_CTYPE beats LANG');
  $ENV{LC_CTYPE} = '';
  is(Dumbbench::Report::detect_ascii(), $^O eq 'MSWin32' ? 1 : 0, 'empty values fall through to LANG');
  is(Dumbbench::Report::detect_ascii({ ascii => 1 }), 1, 'explicit ASCII in UTF-8 locale');
}

# 1. sparkline()
{
  is(Dumbbench::Report::sparkline([], { ascii => 1 }), '', 'empty array yields empty sparkline');
  my $const = Dumbbench::Report::sparkline([5, 5, 5, 5], { ascii => 1, bins => 8 });
  is(length($const), 8, 'constant array sparkline has requested length');

  my $asc = Dumbbench::Report::sparkline([1, 2, 3, 4, 5, 6, 7, 8], { ascii => 1, bins => 8 });
  is(length($asc), 8, 'ASCII sparkline has 8 chars');
  like($asc, qr/\A[ .:=\-+*#%@]+\z/, 'ASCII sparkline uses only ASCII characters');

  my $uni = Dumbbench::Report::sparkline([1, 2, 3, 4, 5, 6, 7, 8], { ascii => 0, bins => 8 });
  is(length($uni), 8, 'Unicode sparkline has 8 chars');
}

# 2. format_duration()
{
  like(Dumbbench::Report::format_duration(5e-7, { ascii => 1 }), qr/ns/, 'sub-microsecond formats as ns');
  like(Dumbbench::Report::format_duration(5e-5, { ascii => 1 }), qr/us/, 'microsecond formats as us in ascii');
  like(Dumbbench::Report::format_duration(5e-2, { ascii => 1 }), qr/ms/, 'millisecond formats as ms');
  like(Dumbbench::Report::format_duration(2.5,  { ascii => 1 }), qr/s\z/, 'second formats as s');
  like(Dumbbench::Report::format_duration(0.001234, { float => 1 }), qr/0\.001234 s/, 'float => 1 uses fixed decimal');
}

# 3. summary_table() with 2 instances, ROPE comparison, and conditional warnings
{
  my $b = Dumbbench->new(samples => 20, warmup_runs => 0, subtract_dry_run => 0, resamples => 300, rope_threshold => 0.02);
  $b->add_instances(
    SyntheticInstance->new(name => 'fast', run_timings => [0.0010, 0.0011, 0.0009]),
    SyntheticInstance->new(name => 'slow', run_timings => [0.0020, 0.0021, 0.0019]),
  );
  $b->run;

  my $tbl = with_seed(40201, sub { $b->summary_table({ ascii => 1 }) });
  like($tbl, qr/Name\s+Estimate\s+95% CI\s+p95\s+Outliers\s+Distribution/, 'summary_table header present');
  unlike((split /\n/, $tbl)[0], qr/\s+\z/, 'summary_table header has no trailing whitespace');
  like($tbl, qr/fast/, 'summary_table includes fast');
  like($tbl, qr/slow/, 'summary_table includes slow');
  like($tbl, qr/Comparisons vs fast:/, 'summary_table includes comparison section');
  like($tbl, qr/slower/, 'summary_table shows ROPE verdict');

  my ($out, $err) = with_seed(40201, sub { capture { $b->report(0, { table => 1, ascii => 1 }) } });
  is($out, $tbl, 'report(0, { table => 1 }) delegates to summary_table');

  # Legacy report still works cleanly
  my ($leg_out, $leg_err) = capture { $b->report() };
  like($leg_out, qr/fast: Ran 20 iterations/, 'legacy report() remains backward-compatible');

  # UTF-8 summary_table output must not emit Wide character in print warnings
  {
    local $ENV{LC_ALL} = 'en_US.UTF-8';
    my ($u_out, $u_err) = with_seed(40201, sub { capture { $b->report(0, { table => 1, ascii => 0 }) } });
    unlike($u_err, qr/Wide character/, 'UTF-8 report(table => 1) emits no Wide character warning');
    like($u_out, qr/Name\s+Estimate\s+95% CI/, 'UTF-8 report(table => 1) prints table');
  }

  # Legacy report() reflects Tukey outlier count in v2 mode
  {
    my $bo = Dumbbench->new(samples => 20, warmup_runs => 0, resamples => 200);
    $bo->add_instances(SyntheticInstance->new(name => 'spiky', run_timings => [(1.0) x 16, (50.0) x 4]));
    $bo->run;
    my ($o_out, $o_err) = capture { $bo->report() };
    like($o_out, qr/spiky: Ran 20 iterations \(4 outliers\)\./, 'legacy report() displays Tukey outlier count in v2 mode');
  }

  # markdown_table() and UTF-8 print_markdown()
  {
    my $md = with_seed(40201, sub { $b->markdown_table({ ascii => 1 }) });
    like($md, qr/\A\| Name \| Estimate \| 95% CI \| p95 \| Outliers \|\n\| :--- \| ---: \| ---: \| ---: \| ---: \|\n/, 'markdown_table has GFM pipe header and alignment row');
    like($md, qr/^\| fast \|/m, 'markdown_table includes fast row');
    like($md, qr/\*\*Comparisons vs fast:\*\*\n\n- slow vs fast:/, 'markdown_table includes comparison bullet');

    local $ENV{LC_ALL} = 'en_US.UTF-8';
    my $bu = Dumbbench->new(samples => 12, warmup_runs => 0, subtract_dry_run => 0, resamples => 200);
    $bu->add_instances(SyntheticInstance->new(name => 'micro', run_timings => [1.0e-5, 1.1e-5, 0.9e-5]));
    $bu->run;
    my ($m_out, $m_err) = with_seed(40201, sub { capture { Dumbbench::Report::print_markdown($bu, { ascii => 0 }) } });
    unlike($m_err, qr/Wide character/, 'UTF-8 print_markdown emits no Wide character warning');
    like($m_out, qr/\| Name \| Estimate \|/, 'UTF-8 print_markdown prints table');
    require Encode;
    my $decoded = eval { Encode::decode('UTF-8', $m_out, Encode::FB_CROAK()) };
    like($decoded, qr/(?:\x{00b5}s|\bus\b)/, 'UTF-8 print_markdown encodes microsecond unit cleanly');
  }
}
