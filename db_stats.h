#ifndef DB_STATS_H
#define DB_STATS_H

#include "EXTERN.h"
#include "perl.h"

#define DB_ISNAN(x) ((x) != (x))
#define DB_ISFINITE(x) (!DB_ISNAN(x) && !DB_ISNAN((x) - (x)))

typedef struct {
  double slope;
  double intercept;
  double r_squared;
  double max_rel_residual;
  double max_rel_per_iter_residual;
} db_reg_t;

typedef struct {
  double q1;
  double median;
  double q3;
  double iqr;
  I32 low_severe;
  I32 low_mild;
  I32 high_mild;
  I32 high_severe;
} db_outliers_t;

typedef struct {
  double bimodality_coeff;
  int is_multimodal;
} db_multimodality_t;

int db_ols_fit(const double* x, const double* y, I32 n, db_reg_t* out);
int db_theil_sen_fit(const double* x, const double* y, I32 n, db_reg_t* out);
int db_classify_outliers(const double* data, I32 n, db_outliers_t* out);
double db_lag1_autocorr(const double* data, I32 n);
int db_multimodality_check(const double* data, I32 n, db_multimodality_t* out);
int db_mann_whitney_u(
  const double* a, I32 n_a,
  const double* b, I32 n_b,
  double* u_a_out, double* u_b_out,
  double* u_min_out, double* p_value_out
);

#endif /* DB_STATS_H */
