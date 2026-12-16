use strict;
use warnings;
use Test::More tests => 34;
use Dumbbench;
use Dumbbench::Stats;

sub is_close {
  my ($got, $exp, $tol, $name) = @_;
  $tol = 1e-12 unless defined $tol;
  my $diff = abs($got - $exp);
  my $scale = abs($exp) > 1 ? abs($exp) : 1;
  ok($diff <= $tol * $scale, "$name (got=$got, exp=$exp)");
}

# 1. Golden Vector 2: Clean Linear Regression (OLS & Theil-Sen)
{
  my $x = [1, 2, 3, 4, 5];
  my $y = [12, 22, 32, 42, 52];
  for my $fn (\&Dumbbench::Stats::ols_fit, \&Dumbbench::Stats::theil_sen_fit) {
    my $r = $fn->($x, $y);
    is_close($r->{slope}, 10.0, 1e-12, 'clean linear slope == 10');
    is_close($r->{intercept}, 2.0, 1e-12, 'clean linear intercept == 2');
    is_close($r->{r_squared}, 1.0, 1e-12, 'clean linear r_squared == 1');
    is_close($r->{max_rel_residual}, 0.0, 1e-12, 'clean linear max_rel_residual == 0');
  }
}

# 2. Golden Vector 3: Outlier-Contaminated Regression (OLS vs Theil-Sen)
{
  my $x = [1, 2, 3, 4, 5];
  my $y = [12, 22, 32, 42, 502];

  my $ts = Dumbbench::Stats::theil_sen_fit($x, $y);
  is_close($ts->{slope}, 10.0, 1e-12, 'Golden Vector 3: Theil-Sen resists single outlier slope == 10');
  is_close($ts->{intercept}, 2.0, 1e-12, 'Golden Vector 3: Theil-Sen resists single outlier intercept == 2');
  cmp_ok($ts->{max_rel_per_iter_residual}, '>', 5.0, 'per-iter residual flags outlier');

  my $ols = Dumbbench::Stats::ols_fit($x, $y);
  is_close($ols->{slope}, 100.0, 1e-12, 'Golden Vector 3: OLS pulled to slope == 100');
  is_close($ols->{intercept}, -178.0, 1e-12, 'Golden Vector 3: OLS intercept == -178');
  is_close($ols->{r_squared}, 100.0 / 181.0, 1e-12, 'Golden Vector 3: OLS r_squared == 100/181');
}

# 3. Golden Vector 4: Mann-Whitney U with Ties
{
  my $mw = Dumbbench::Stats::mann_whitney_u([1, 2, 2, 3], [2, 3, 4, 5]);
  is_close($mw->{u_a}, 2.5, 1e-12, 'Golden Vector 4: U_A == 2.5');
  is_close($mw->{u_b}, 13.5, 1e-12, 'Golden Vector 4: U_B == 13.5');
  is_close($mw->{u_stat}, 2.5, 1e-12, 'Golden Vector 4: u_stat == 2.5');
  cmp_ok($mw->{p_value}, '>', 0.10, 'Golden Vector 4: tie-corrected continuity-adjusted p_value > 0.10');
  cmp_ok($mw->{p_value}, '<', 0.25, 'Golden Vector 4: tie-corrected continuity-adjusted p_value < 0.25');

  my $mw_eq = Dumbbench::Stats::mann_whitney_u([5, 5, 5], [5, 5, 5]);
  is_close($mw_eq->{p_value}, 1.0, 1e-12, 'identical constant samples yield p_value == 1.0');
}

# 4. Golden Vector 5: Lag-1 Autocorrelation
{
  my $drift = Dumbbench::Stats::lag1_autocorr([1..10]);
  cmp_ok($drift, '>', 0.6, 'Golden Vector 5: drift [1..10] autocorr > 0.6');

  my $alt = Dumbbench::Stats::lag1_autocorr([1, -1, 1, -1, 1, -1, 1, -1]);
  cmp_ok($alt, '<', -0.8, 'Golden Vector 5: alternating autocorr < -0.8');

  my $const = Dumbbench::Stats::lag1_autocorr([5, 5, 5, 5, 5]);
  ok(!defined($const), 'Golden Vector 5: constant series returns undef');

  my $short = Dumbbench::Stats::lag1_autocorr([1, 2]);
  ok(!defined($short), 'n < 3 returns undef');
}

# 5. Tukey Outlier Classification
{
  my @data = ((10.0) x 10, 9.8, 10.2, 9.9, 10.1, 12.0, 50.0, 1.0);
  my $out = Dumbbench::Stats::classify_outliers(\@data);
  cmp_ok($out->{high_severe}, '>=', 1, 'detects high severe outlier (50.0)');
  cmp_ok($out->{low_severe}, '>=', 1, 'detects low severe outlier (1.0)');
  cmp_ok($out->{total_outliers}, '>=', 2, 'counts total outliers');
  cmp_ok($out->{total_pct}, '>', 0, 'computes total_pct');

  my $const_out = Dumbbench::Stats::classify_outliers([5, 5, 5, 5, 5]);
  is($const_out->{total_outliers}, 0, 'constant series has 0 outliers');
}

# 6. Multimodality Check
{
  my @unimodal = ((10.0) x 10, (10.1) x 5, (9.9) x 5, 10.2, 9.8, 50.0);
  my $mm_uni = Dumbbench::Stats::multimodality_check(\@unimodal);
  is($mm_uni->{is_multimodal}, 0, 'unimodal + single spike is not flagged multimodal');

  my @bimodal = ((10.0) x 15, (20.0) x 15);
  my $mm_bi = Dumbbench::Stats::multimodality_check(\@bimodal);
  is($mm_bi->{is_multimodal}, 1, 'two separated clusters flagged multimodal');
  cmp_ok($mm_bi->{bimodality_coeff}, '>', 0.555, 'bimodality_coeff > 0.555');
}

# 7. Error guards
eval { Dumbbench::Stats::ols_fit([1, 2], [1]) };
like($@, qr/equal length/, 'ols_fit rejects mismatched lengths');
eval { Dumbbench::Stats::classify_outliers([]) };
like($@, qr/non-empty/, 'classify_outliers rejects empty array');
