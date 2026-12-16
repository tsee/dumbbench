use strict;
use warnings;
use Test::More tests => 30;
use File::Spec;
use File::Temp qw(tempdir);
use Capture::Tiny qw(capture);

my @inc_flags = map { "-I$_" } ('blib/lib', 'blib/arch', grep { defined } @INC);
my $cli = File::Spec->catfile('bin', 'dumbbench');

sub run_cli {
  my (@args) = @_;
  my $rc;
  my ($stdout, $stderr) = capture {
    $rc = system($^X, @inc_flags, $cli, @args);
  };
  return ($rc, $stdout, $stderr);
}

# 1. --help exits non-zero and prints usage
{
  my ($rc, $out, $err) = run_cli('--help');
  isnt($rc, 0, '--help exits non-zero');
  like($out, qr/Usage:/, '--help prints Usage');
}

# 2. --code basic run
{
  my ($rc, $out, $err) = run_cli('--code=$x = 1 + 1', '--initial=6', '--precision=0.5', '--maxiter=20', '--no-dry-run');
  is($rc, 0, '--code exits 0');
  like($out, qr/Ran \d+ iterations/, '--code prints iteration summary');
  like($out, qr/Rounded run time per iteration/, '--code prints rounded run time');
}

# 3. --raw and --raw --float
{
  my ($rc, $out, $err) = run_cli('--code=$x = 1 + 1', '--initial=6', '--precision=0.5', '--maxiter=20', '--no-dry-run', '--raw', '--float');
  is($rc, 0, '--raw --float exits 0');
  like($out, qr/\A\s*\d+\.\d+\s+\+\/-\s+\d+\.\d+\s*\z/, '--raw --float outputs plain decimal +/- decimal');
}

# 4. --std
{
  my ($rc, $out, $err) = run_cli('--code=$x = 1 + 1', '--initial=6', '--precision=0.5', '--maxiter=20', '--no-dry-run', '--std');
  is($rc, 0, '--std exits 0');
  like($out, qr/Rounded run time/, '--std produces output');
}

# 5. --package
{
  my $dir = tempdir(CLEANUP => 1);
  my $pkg_file = File::Spec->catfile($dir, 'MyBenchPkg.pm');
  open my $fh, '>', $pkg_file or die "Cannot write $pkg_file: $!";
  print {$fh} <<'EOF';
package MyBenchPkg;
use strict;
use warnings;
sub get_subs_to_benchmark { return qw(sub_a sub_b); }
sub sub_a { my $x = 1 + 1; }
sub sub_b { my $x = 2 * 3; }
1;
EOF
  close $fh;

  my $rc;
  my ($out, $err) = capture {
    $rc = system($^X, "-I$dir", @inc_flags, $cli, '--package=MyBenchPkg', '--initial=6', '--precision=0.5', '--maxiter=20', '--no-dry-run');
  };
  is($rc, 0, '--package exits 0');
  like($out, qr/sub_a:.*sub_b:/s, '--package runs both exported subs');
}

# 6. External command
{
  my ($rc, $out, $err) = run_cli('--initial=6', '--precision=0.5', '--maxiter=10', '--no-dry-run', '--', $^X, '-e', '1');
  is($rc, 0, 'external command benchmark exits 0');
}

# 7. --table
{
  my $dir = tempdir(CLEANUP => 1);
  my $tbl = File::Spec->catfile($dir, 'out.tsv');
  my ($rc, $out, $err) = run_cli('--code=$x = 1 + 1', '--initial=6', '--precision=0.5', '--maxiter=12', '--no-dry-run', "--table=$tbl");
  is($rc, 0, '--table exits 0');
  my $ok_file = (-e $tbl && -s $tbl > 0) ? 1 : 0;
  ok($ok_file, '--table writes non-empty TSV file');
}

# 8. --summary under UTF-8 locale emits no Wide character warning
{
  local $ENV{LC_ALL} = 'en_US.UTF-8';
  my ($rc, $out, $err) = run_cli('--code=$x = 1 + 1', '--samples=8', '--warmup=0', '--summary');
  is($rc, 0, 'CLI --summary under UTF-8 locale exits 0');
  like($out, qr/Name\s+Estimate\s+95% CI/, 'CLI --summary under UTF-8 prints table');
  unlike($err, qr/Wide character/, 'CLI --summary under UTF-8 emits no Wide character warning');
}

# 9. --code without --no-dry-run skips default dry-run subtraction cleanly
{
  my ($rc, $out, $err) = run_cli('--code=$x = 1 + 1', '--samples=8', '--warmup=0');
  is($rc, 0, 'CLI --code without --no-dry-run exits 0');
  unlike($out . $err, qr/non-positive timing/i, 'CLI --code uses calibrated batching without dry-run subtraction warning');

  my ($rc_dr, $out_dr, $err_dr) = run_cli('--code=$x = 1 + 1', '--dry-run=', '--samples=8', '--warmup=0');
  is($rc_dr, 0, 'CLI --code with explicit --dry-run exits 0');
  like($out_dr, qr/Rounded run time per iteration/, 'CLI --code with explicit --dry-run produces timing output');
}

# 10. --name labels on --code and --summary
{
  my ($rc, $out, $err) = run_cli(
    '--name=alpha', '--code=$x = 1 + 1',
    '--name=beta',  '--code=$x = 2 * 3',
    '--samples=6', '--warmup=0', '--summary', '--ascii'
  );
  is($rc, 0, 'CLI --name with --code --summary exits 0');
  like($out, qr/\balpha\b/, 'CLI --name sets first label');
  like($out, qr/\bbeta\b/, 'CLI --name sets second label');
  like($out, qr/Comparisons vs alpha:/, 'CLI comparison uses custom baseline label');
}

# 11. Multiple --cmd benchmarks with --name
{
  my ($rc, $out, $err) = run_cli(
    '--name=first_cmd',  "--cmd=$^X -e 1",
    '--name=second_cmd', "--cmd=$^X -e 1",
    '--samples=5', '--warmup=0', '--no-dry-run', '--summary', '--ascii'
  );
  is($rc, 0, 'CLI multiple --cmd exits 0');
  like($out, qr/first_cmd.*second_cmd/s, 'CLI multiple --cmd uses assigned names');
}

# 12. --markdown output under UTF-8 locale
{
  local $ENV{LC_ALL} = 'en_US.UTF-8';
  my ($rc, $out, $err) = run_cli(
    '--name=fast', '--code=$x = 1 + 1',
    '--name=slow', '--code=my $y = 1 + 1',
    '--samples=6', '--warmup=0', '--markdown'
  );
  is($rc, 0, 'CLI --markdown exits 0');
  like($out, qr/\A\| Name \| Estimate \| 95% CI \| p95 \| Outliers \|/, 'CLI --markdown outputs GFM table');
  unlike($err, qr/Wide character/, 'CLI --markdown emits no Wide character warning');
}
