#include "db_stats.h"
#include <math.h>

#ifndef M_SQRT2
#  define M_SQRT2 1.41421356237309504880168872420969808
#endif

#if (defined(__STDC_VERSION__) && __STDC_VERSION__ >= 199901L) || (defined(_MSC_VER) && _MSC_VER >= 1800) || defined(__GNUC__) || defined(__clang__)
#  define DB_HAVE_C99_ERFC 1
#else
#  define DB_HAVE_C99_ERFC 0
#endif

#define DB_SWAP(a,b) do { double _t = (a); (a) = (b); (b) = _t; } while (0)

static void
db_heapsort(double* arr, U32 n)
{
  U32 start, end;
  if (n <= 1)
    return;
  for (start = n / 2; start > 0; ) {
    U32 root;
    start--;
    root = start;
    while (2 * root + 1 < n) {
      U32 child = 2 * root + 1;
      if (child + 1 < n && arr[child] < arr[child + 1])
        child++;
      if (arr[root] >= arr[child])
        break;
      DB_SWAP(arr[root], arr[child]);
      root = child;
    }
  }
  for (end = n - 1; end > 0; end--) {
    U32 root = 0;
    DB_SWAP(arr[0], arr[end]);
    while (2 * root + 1 < end) {
      U32 child = 2 * root + 1;
      if (child + 1 < end && arr[child] < arr[child + 1])
        child++;
      if (arr[root] >= arr[child])
        break;
      DB_SWAP(arr[root], arr[child]);
      root = child;
    }
  }
}

static double
db_quantile_sorted(const double* sorted, I32 n, double p)
{
  double h, frac;
  I32 lo, hi;
  if (n <= 0)
    return 0.0;
  if (p <= 0.0)
    return sorted[0];
  if (p >= 1.0)
    return sorted[n - 1];
  h = p * (double)(n - 1);
  lo = (I32)floor(h);
  hi = (I32)ceil(h);
  if (lo < 0) lo = 0;
  if (hi >= n) hi = n - 1;
  frac = h - (double)lo;
  if (lo == hi || frac == 0.0)
    return sorted[lo];
  return sorted[lo] + frac * (sorted[hi] - sorted[lo]);
}

static void
db_compute_fit_metrics(
  const double* x, const double* y, I32 n,
  double slope, double intercept, db_reg_t* out)
{
  double mean_y = 0.0, ss_tot = 0.0, ss_res = 0.0;
  double max_rel = 0.0, max_rel_pi = 0.0;
  double abs_slope = fabs(slope);
  double denom_slope = abs_slope > 1e-15 ? abs_slope : 1e-15;
  I32 i;

  for (i = 0; i < n; ++i)
    mean_y += y[i];
  mean_y /= (double)n;

  for (i = 0; i < n; ++i) {
    double yhat = slope * x[i] + intercept;
    double res = y[i] - yhat;
    double dy = y[i] - mean_y;
    double denom_y = fabs(y[i]) > 1e-15 ? fabs(y[i]) : 1e-15;
    double rel = fabs(res) / denom_y;
    ss_res += res * res;
    ss_tot += dy * dy;
    if (rel > max_rel)
      max_rel = rel;
    if (x[i] > 0.0) {
      double per_iter = y[i] / x[i];
      double rel_pi = fabs(per_iter - slope) / denom_slope;
      if (rel_pi > max_rel_pi)
        max_rel_pi = rel_pi;
    }
  }

  out->slope = slope;
  out->intercept = intercept;
  if (ss_tot > 0.0) {
    out->r_squared = 1.0 - (ss_res / ss_tot);
  }
  else {
    out->r_squared = (ss_res == 0.0) ? 1.0 : 0.0;
  }
  out->max_rel_residual = max_rel;
  out->max_rel_per_iter_residual = max_rel_pi;
}

int
db_ols_fit(const double* x, const double* y, I32 n, db_reg_t* out)
{
  double mean_x = 0.0, mean_y = 0.0, sxx = 0.0, sxy = 0.0;
  double slope, intercept;
  I32 i;

  if (n < 2)
    return 0;
  for (i = 0; i < n; ++i) {
    if (!DB_ISFINITE(x[i]) || !DB_ISFINITE(y[i]))
      return 0;
    mean_x += x[i];
    mean_y += y[i];
  }
  mean_x /= (double)n;
  mean_y /= (double)n;

  for (i = 0; i < n; ++i) {
    double dx = x[i] - mean_x;
    double dy = y[i] - mean_y;
    sxx += dx * dx;
    sxy += dx * dy;
  }
  if (sxx <= 0.0)
    return 0;

  slope = sxy / sxx;
  intercept = mean_y - slope * mean_x;
  db_compute_fit_metrics(x, y, n, slope, intercept, out);
  return 1;
}

int
db_theil_sen_fit(const double* x, const double* y, I32 n, db_reg_t* out)
{
  double *slopes = NULL, *intercepts = NULL;
  I32 i, j, k = 0, max_pairs;
  double slope, intercept;

  if (n < 2 || n > 4096)
    return 0;
  for (i = 0; i < n; ++i) {
    if (!DB_ISFINITE(x[i]) || !DB_ISFINITE(y[i]))
      return 0;
  }

  max_pairs = (n * (n - 1)) / 2;
  Newx(slopes, max_pairs, double);
  for (i = 0; i < n; ++i) {
    for (j = i + 1; j < n; ++j) {
      double dx = x[j] - x[i];
      if (dx != 0.0)
        slopes[k++] = (y[j] - y[i]) / dx;
    }
  }
  if (k == 0) {
    Safefree(slopes);
    return 0;
  }

  db_heapsort(slopes, (U32)k);
  slope = db_quantile_sorted(slopes, k, 0.5);
  Safefree(slopes);

  Newx(intercepts, n, double);
  for (i = 0; i < n; ++i)
    intercepts[i] = y[i] - slope * x[i];
  db_heapsort(intercepts, (U32)n);
  intercept = db_quantile_sorted(intercepts, n, 0.5);
  Safefree(intercepts);

  db_compute_fit_metrics(x, y, n, slope, intercept, out);
  return 1;
}

int
db_classify_outliers(const double* data, I32 n, db_outliers_t* out)
{
  double* sorted = NULL;
  double fence_lo_mild, fence_lo_sev, fence_hi_mild, fence_hi_sev;
  I32 i;

  if (n <= 0)
    return 0;
  for (i = 0; i < n; ++i) {
    if (!DB_ISFINITE(data[i]))
      return 0;
  }

  Newx(sorted, n, double);
  Copy(data, sorted, n, double);
  db_heapsort(sorted, (U32)n);

  out->q1 = db_quantile_sorted(sorted, n, 0.25);
  out->median = db_quantile_sorted(sorted, n, 0.50);
  out->q3 = db_quantile_sorted(sorted, n, 0.75);
  out->iqr = out->q3 - out->q1;
  out->low_severe = 0;
  out->low_mild = 0;
  out->high_mild = 0;
  out->high_severe = 0;

  fence_lo_mild = out->q1 - 1.5 * out->iqr;
  fence_lo_sev  = out->q1 - 3.0 * out->iqr;
  fence_hi_mild = out->q3 + 1.5 * out->iqr;
  fence_hi_sev  = out->q3 + 3.0 * out->iqr;

  for (i = 0; i < n; ++i) {
    double v = sorted[i];
    if (v < fence_lo_sev)
      out->low_severe++;
    else if (v < fence_lo_mild)
      out->low_mild++;
    else if (v > fence_hi_sev)
      out->high_severe++;
    else if (v > fence_hi_mild)
      out->high_mild++;
  }

  Safefree(sorted);
  return 1;
}

double
db_lag1_autocorr(const double* data, I32 n)
{
  double mean = 0.0, num = 0.0, den = 0.0, r;
  I32 i;

  if (n < 3)
    return log(-1.0);
  for (i = 0; i < n; ++i) {
    if (!DB_ISFINITE(data[i]))
      return log(-1.0);
    mean += data[i];
  }
  mean /= (double)n;

  for (i = 0; i < n; ++i) {
    double d = data[i] - mean;
    den += d * d;
    if (i > 0)
      num += d * (data[i - 1] - mean);
  }
  if (den <= 0.0)
    return log(-1.0);

  r = num / den;
  if (r > 1.0) r = 1.0;
  if (r < -1.0) r = -1.0;
  return r;
}

int
db_multimodality_check(const double* data, I32 n, db_multimodality_t* out)
{
  double* sorted = NULL;
  I32 i, k, m;
  double mean = 0.0, m2 = 0.0, m3 = 0.0, m4 = 0.0;
  double skew2, kurt, bc;

  out->bimodality_coeff = 0.0;
  out->is_multimodal = 0;

  if (n < 20)
    return 1;
  for (i = 0; i < n; ++i) {
    if (!DB_ISFINITE(data[i]))
      return 0;
  }

  Newx(sorted, n, double);
  Copy(data, sorted, n, double);
  db_heapsort(sorted, (U32)n);

  /* Trim 5% from each tail so isolated spikes do not trigger false multimodality */
  k = (I32)floor((double)n * 0.05);
  if (2 * k >= n - 4)
    k = 0;
  m = n - 2 * k;

  for (i = k; i < n - k; ++i)
    mean += sorted[i];
  mean /= (double)m;

  for (i = k; i < n - k; ++i) {
    double d = sorted[i] - mean;
    double d2 = d * d;
    m2 += d2;
    m3 += d2 * d;
    m4 += d2 * d2;
  }
  Safefree(sorted);

  m2 /= (double)m;
  if (m2 <= 0.0)
    return 1;
  m3 /= (double)m;
  m4 /= (double)m;

  skew2 = (m3 * m3) / (m2 * m2 * m2);
  kurt = m4 / (m2 * m2);
  {
    double dm = (double)m;
    double corr = (3.0 * (dm - 1.0) * (dm - 1.0)) / ((dm - 2.0) * (dm - 3.0));
    double g2 = kurt - 3.0;
    double denom = g2 + corr;
    if (denom <= 0.0)
      return 1;
    bc = (skew2 + 1.0) / denom;
  }

  out->bimodality_coeff = bc;
  out->is_multimodal = (bc > 0.555) ? 1 : 0;
  return 1;
}

typedef struct {
  double val;
  int grp;
} db_mw_item_t;

static void
db_mw_heapsort(db_mw_item_t* arr, U32 n)
{
  U32 start, end;
  db_mw_item_t tmp;
  if (n <= 1)
    return;
  for (start = n / 2; start > 0; ) {
    U32 root;
    start--;
    root = start;
    while (2 * root + 1 < n) {
      U32 child = 2 * root + 1;
      if (child + 1 < n && arr[child].val < arr[child + 1].val)
        child++;
      if (arr[root].val >= arr[child].val)
        break;
      tmp = arr[root]; arr[root] = arr[child]; arr[child] = tmp;
      root = child;
    }
  }
  for (end = n - 1; end > 0; end--) {
    U32 root = 0;
    tmp = arr[0]; arr[0] = arr[end]; arr[end] = tmp;
    while (2 * root + 1 < end) {
      U32 child = 2 * root + 1;
      if (child + 1 < end && arr[child].val < arr[child + 1].val)
        child++;
      if (arr[root].val >= arr[child].val)
        break;
      tmp = arr[root]; arr[root] = arr[child]; arr[child] = tmp;
      root = child;
    }
  }
}

static double
db_erfc_pos(double x)
{
#if DB_HAVE_C99_ERFC
  return erfc(x);
#else
  /* Abramowitz & Stegun 7.1.26 */
  double t = 1.0 / (1.0 + 0.3275911 * x);
  double poly = (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t;
  return poly * exp(-x * x);
#endif
}

int
db_mann_whitney_u(
  const double* a, I32 n_a,
  const double* b, I32 n_b,
  double* u_a_out, double* u_b_out,
  double* u_min_out, double* p_value_out)
{
  I32 i, N;
  db_mw_item_t* items = NULL;
  double rank_a = 0.0, tie_sum = 0.0;
  double dna, dnb, dN, u_a, u_b, u_min, mu, var, z, p;

  if (n_a <= 0 || n_b <= 0)
    return 0;
  N = n_a + n_b;

  Newx(items, N, db_mw_item_t);
  for (i = 0; i < n_a; ++i) {
    if (!DB_ISFINITE(a[i])) { Safefree(items); return 0; }
    items[i].val = a[i];
    items[i].grp = 0;
  }
  for (i = 0; i < n_b; ++i) {
    if (!DB_ISFINITE(b[i])) { Safefree(items); return 0; }
    items[n_a + i].val = b[i];
    items[n_a + i].grp = 1;
  }

  db_mw_heapsort(items, (U32)N);

  i = 0;
  while (i < N) {
    I32 j = i + 1;
    double avg_rank;
    while (j < N && items[j].val == items[i].val)
      j++;
    avg_rank = 0.5 * ((double)(i + 1) + (double)j);
    {
      I32 t = j - i;
      I32 k;
      if (t > 1) {
        double dt = (double)t;
        tie_sum += dt * dt * dt - dt;
      }
      for (k = i; k < j; ++k) {
        if (items[k].grp == 0)
          rank_a += avg_rank;
      }
    }
    i = j;
  }
  Safefree(items);

  dna = (double)n_a;
  dnb = (double)n_b;
  dN  = (double)N;

  u_a = rank_a - 0.5 * dna * (dna + 1.0);
  u_b = dna * dnb - u_a;
  u_min = (u_a < u_b) ? u_a : u_b;

  mu = 0.5 * dna * dnb;
  var = (dna * dnb / 12.0) * ((dN + 1.0) - tie_sum / (dN * (dN - 1.0)));

  if (var <= 0.0) {
    p = 1.0;
  }
  else {
    double diff = fabs(u_min - mu) - 0.5;
    if (diff < 0.0)
      diff = 0.0;
    z = diff / sqrt(var);
    p = db_erfc_pos(z / M_SQRT2);
    if (p < 0.0) p = 0.0;
    if (p > 1.0) p = 1.0;
  }

  *u_a_out = u_a;
  *u_b_out = u_b;
  *u_min_out = u_min;
  *p_value_out = p;
  return 1;
}
