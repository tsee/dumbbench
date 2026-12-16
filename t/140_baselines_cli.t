use strict;
use warnings;
use Test::More tests => 19;
use File::Spec;
use File::Temp qw(tempdir);
use Capture::Tiny qw(capture);
use JSON::PP ();
use Statistics::CaseResampling qw(with_seed);
use lib 't/lib';
use Dumbbench;
use Dumbbench::Baseline;
use SyntheticInstance;

# 1. to_json / save_baseline / load_baseline round-trip
{
  my $dir = tempdir(CLEANUP => 1);
  my $path = File::Spec->catfile($dir, 'base.json');

  my $b = Dumbbench->new(samples => 15, warmup_runs => 0, resamples => 300);
  $b->add_instances(
    SyntheticInstance->new(name => 'alpha', run_timings => [1.000, 1.002, 0.998]),
  );
  $b->run;

  my $json = $b->to_json;
  my $dec = JSON::PP->new->utf8->decode($json);
  is($dec->{schema_version}, 1, 'JSON schema_version == 1');
  ok(defined($dec->{generated_at}) && $dec->{generated_at} =~ /\d{4}-\d{2}-\d{2}T/, 'generated_at ISO8601');
  ok(ref($dec->{environment}) eq 'HASH' && defined($dec->{environment}{clock_source}), 'environment captured');
  ok(ref($dec->{benchmarks}{alpha}) eq 'HASH', 'benchmark alpha present in JSON');

  $b->save_baseline($path);
  ok(-e $path && -s $path > 0, 'save_baseline writes file');
  my $loaded = Dumbbench::Baseline::load_baseline($path);
  is($loaded->{schema_version}, 1, 'load_baseline round-trips schema_version');

  # CSV export
  my $csv = $b->to_csv;
  like($csv, qr/\Aname,estimator,estimate,ci_low,ci_high,/, 'to_csv starts with header');
  like($csv, qr/"alpha",/, 'to_csv contains alpha row');

  # diff_baseline: equivalent
  my $diff_eq = with_seed(40301, sub { $b->compare_to_baseline($path) });
  is($diff_eq->{has_regression}, 0, 'identical baseline has_regression == 0');
  is($diff_eq->{comparisons}{alpha}{verdict}, 'equivalent', 'identical baseline verdict == equivalent');

  # diff_baseline: regression (2x slower)
  my $b_slow = Dumbbench->new(samples => 15, warmup_runs => 0, resamples => 300);
  $b_slow->add_instances(
    SyntheticInstance->new(name => 'alpha', run_timings => [2.00, 2.02, 1.98]),
  );
  $b_slow->run;
  my $diff_reg = with_seed(40301, sub { $b_slow->compare_to_baseline($path) });
  is($diff_reg->{has_regression}, 1, '2x slower triggers has_regression == 1');
  is($diff_reg->{comparisons}{alpha}{verdict}, 'slower', '2x slower verdict == slower');
}

# 2. CLI --json, --csv, --summary --ascii, --save-baseline, --baseline --fail-on-regression
{
  my @inc = map { "-I$_" } ('blib/lib', 'blib/arch', grep { defined } @INC);
  my $cli = File::Spec->catfile('bin', 'dumbbench');
  my $dir = tempdir(CLEANUP => 1);
  my $bfile = File::Spec->catfile($dir, 'cli_base.json');

  my ($rc_json, $out_json, $err_json) = do {
    my $rc;
    my ($o, $e) = capture {
      $rc = system($^X, @inc, $cli, '--code=$x = 1 + 1', '--samples=8', '--warmup=0', '--json', "--save-baseline=$bfile");
    };
    ($rc, $o, $e);
  };
  is($rc_json, 0, 'CLI --json --save-baseline exits 0');
  my $cli_dec = eval { JSON::PP->new->utf8->decode($out_json) };
  ok(ref($cli_dec) eq 'HASH' && $cli_dec->{schema_version} == 1, 'CLI --json outputs valid schema_version=1 JSON');

  my $rc_csv;
  my ($out_csv, $err_csv) = capture {
    $rc_csv = system($^X, @inc, $cli, '--code=$x = 1 + 1', '--samples=8', '--warmup=0', '--csv');
  };
  is($rc_csv, 0, 'CLI --csv exits 0');
  like($out_csv, qr/name,estimator,estimate,/, 'CLI --csv outputs CSV header');

  my $rc_sum;
  my ($out_sum, $err_sum) = capture {
    $rc_sum = system($^X, @inc, $cli, '--code=$x = 1 + 1', '--samples=8', '--warmup=0', '--summary', '--ascii');
  };
  is($rc_sum, 0, 'CLI --summary --ascii exits 0');
  like($out_sum, qr/Name\s+Estimate\s+95% CI/, 'CLI --summary outputs table header');

  # Regression gate: compare fast baseline against intentionally slow run -> exit code 2
  my $fast_base = File::Spec->catfile($dir, 'fast_base.json');
  my $bf = Dumbbench->new(samples => 10, warmup_runs => 0, resamples => 200);
  $bf->add_instances(SyntheticInstance->new(name => 'code1', run_timings => [1e-6]));
  $bf->run;
  $bf->save_baseline($fast_base);

  my $rc_reg;
  capture {
    $rc_reg = system($^X, @inc, $cli, '--code=select(undef,undef,undef,0.002)', '--samples=6', '--warmup=0', "--baseline=$fast_base", '--fail-on-regression');
  };
  is($rc_reg >> 8, 2, 'CLI --baseline --fail-on-regression exits 2 on regression');
}
