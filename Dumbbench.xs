#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

#include "ppport.h"
#include "db_core.h"
#include "db_stats.h"

static I32
db_av_len_i32(pTHX_ AV* av)
{
  IV len = (IV)av_len(av) + 1;
  if (len <= 0)
    return 0;
  if (len > (IV)2147483647L)
    croak("Sample size exceeds maximum supported length");
  return (I32)len;
}

static void
db_av_to_doubles(pTHX_ AV* av, double** out, I32* n_out)
{
  I32 n = db_av_len_i32(aTHX_ av);
  double* buf = NULL;
  I32 i;
  *out = NULL;
  *n_out = n;
  if (n <= 0)
    return;
  Newx(buf, n, double);
  *out = buf;
  for (i = 0; i < n; ++i) {
    SV** elem = av_fetch(av, i, 0);
    SV* sv;
    if (elem == NULL || *elem == NULL) {
      Safefree(buf);
      *out = NULL;
      croak("Undefined value in sample");
    }
    sv = *elem;
    SvGETMAGIC(sv);
    if (!SvOK(sv)) {
      Safefree(buf);
      *out = NULL;
      croak("Undefined value in sample");
    }
    if (!SvIOK(sv) && !SvNOK(sv) && !SvAMAGIC(sv) && !looks_like_number(sv)) {
      Safefree(buf);
      *out = NULL;
      croak("Non-numeric value in sample");
    }
    buf[i] = SvNV(sv);
  }
}

static SV*
db_reg_to_hvref(pTHX_ const db_reg_t* r)
{
  HV* hv = newHV();
  hv_stores(hv, "slope",                    newSVnv(r->slope));
  hv_stores(hv, "intercept",                newSVnv(r->intercept));
  hv_stores(hv, "r_squared",                newSVnv(r->r_squared));
  hv_stores(hv, "max_rel_residual",         newSVnv(r->max_rel_residual));
  hv_stores(hv, "max_rel_per_iter_residual", newSVnv(r->max_rel_per_iter_residual));
  return newRV_noinc((SV*)hv);
}

MODULE = Dumbbench		PACKAGE = Dumbbench
PROTOTYPES: DISABLE

double
_xs_clock_now(...)
  PREINIT:
    int use_raw = 0;
  CODE:
    if (items > 1)
      croak("Usage: _xs_clock_now([$use_raw])");
    if (items == 1)
      use_raw = SvTRUE(ST(0)) ? 1 : 0;
    RETVAL = db_clock_now_sec(use_raw);
  OUTPUT: RETVAL


double
_xs_clock_resolution_ns(...)
  PREINIT:
    int use_raw = 0;
  CODE:
    if (items > 1)
      croak("Usage: _xs_clock_resolution_ns([$use_raw])");
    if (items == 1)
      use_raw = SvTRUE(ST(0)) ? 1 : 0;
    RETVAL = db_clock_resolution_ns(use_raw);
  OUTPUT: RETVAL


const char*
_xs_clock_source(...)
  PREINIT:
    int use_raw = 0;
  CODE:
    if (items > 1)
      croak("Usage: _xs_clock_source([$use_raw])");
    if (items == 1)
      use_raw = SvTRUE(ST(0)) ? 1 : 0;
    RETVAL = db_clock_source_name(use_raw);
  OUTPUT: RETVAL


int
_xs_cpu_clock_available(...)
  PREINIT:
    int scope = DB_CPU_SCOPE_THREAD;
  CODE:
    if (items > 1)
      croak("Usage: _xs_cpu_clock_available([$scope])");
    if (items == 1)
      scope = (int)SvIV(ST(0));
    RETVAL = db_cpu_clock_available(scope);
  OUTPUT: RETVAL


double
_xs_cpu_clock_resolution_ns(...)
  PREINIT:
    int scope = DB_CPU_SCOPE_THREAD;
  CODE:
    if (items > 1)
      croak("Usage: _xs_cpu_clock_resolution_ns([$scope])");
    if (items == 1)
      scope = (int)SvIV(ST(0));
    RETVAL = db_cpu_clock_resolution_ns(scope);
  OUTPUT: RETVAL


const char*
_xs_cpu_clock_source(...)
  PREINIT:
    int scope = DB_CPU_SCOPE_THREAD;
  CODE:
    if (items > 1)
      croak("Usage: _xs_cpu_clock_source([$scope])");
    if (items == 1)
      scope = (int)SvIV(ST(0));
    RETVAL = db_cpu_clock_source_name(scope);
  OUTPUT: RETVAL


void
_xs_cpu_now(...)
  PREINIT:
    int scope = DB_CPU_SCOPE_THREAD;
    db_cpu_sample_t s;
  PPCODE:
    if (items > 1)
      croak("Usage: _xs_cpu_now([$scope])");
    if (items == 1)
      scope = (int)SvIV(ST(0));
    if (!db_cpu_now(scope, &s)) {
      XSRETURN_EMPTY;
    }
    EXTEND(SP, 3);
    PUSHs(sv_2mortal(newSVnv(s.total_sec)));
    PUSHs(s.user_sec >= 0.0 ? sv_2mortal(newSVnv(s.user_sec)) : &PL_sv_undef);
    PUSHs(s.sys_sec  >= 0.0 ? sv_2mortal(newSVnv(s.sys_sec))  : &PL_sv_undef);
    XSRETURN(3);


double
_xs_time_sub(code_sv, n, ...)
    SV* code_sv
    IV n
  PREINIT:
    int use_raw = 0;
    IV i;
    double t0, t1;
  CODE:
    if (items < 2 || items > 3)
      croak("Usage: _xs_time_sub(\\&code, $n, [$use_raw])");
    if (items == 3)
      use_raw = SvTRUE(ST(2)) ? 1 : 0;
    if (!SvROK(code_sv) || SvTYPE(SvRV(code_sv)) != SVt_PVCV)
      croak("_xs_time_sub: first argument must be a code reference");
    if (n < 1)
      croak("_xs_time_sub: iteration count n must be >= 1");

    ENTER;
    save_item(DEFSV);

    t0 = db_clock_now_sec(use_raw);
    for (i = 0; i < n; ++i) {
      dSP;
      ENTER;
      SAVETMPS;
      PUSHMARK(SP);
      PUTBACK;
      call_sv(code_sv, G_DISCARD | G_NOARGS);
      FREETMPS;
      LEAVE;
    }
    t1 = db_clock_now_sec(use_raw);

    LEAVE;
    RETVAL = t1 - t0;
  OUTPUT: RETVAL


void
black_box(...)
  PPCODE:
    U8 gimme = GIMME_V;
    if (gimme == G_VOID) {
      XSRETURN_EMPTY;
    }
    else if (gimme == G_SCALAR) {
      if (items == 0) {
        XSRETURN_UNDEF;
      }
      ST(0) = ST(items - 1);
      XSRETURN(1);
    }
    else {
      XSRETURN(items);
    }


MODULE = Dumbbench		PACKAGE = Dumbbench::Stats
PROTOTYPES: DISABLE

SV*
ols_fit(x_av, y_av)
    AV* x_av
    AV* y_av
  PREINIT:
    double *cx = NULL, *cy = NULL;
    I32 nx, ny;
    db_reg_t reg;
    int ok;
  CODE:
    ENTER;
    db_av_to_doubles(aTHX_ x_av, &cx, &nx);
    SAVEFREEPV(cx);
    db_av_to_doubles(aTHX_ y_av, &cy, &ny);
    SAVEFREEPV(cy);
    if (nx != ny)
      croak("ols_fit: x and y must have equal length");
    ok = db_ols_fit(cx, cy, nx, &reg);
    LEAVE;
    if (!ok)
      croak("ols_fit: failed (need >= 2 finite points with non-zero x variance)");
    RETVAL = db_reg_to_hvref(aTHX_ &reg);
  OUTPUT: RETVAL


SV*
theil_sen_fit(x_av, y_av)
    AV* x_av
    AV* y_av
  PREINIT:
    double *cx = NULL, *cy = NULL;
    I32 nx, ny;
    db_reg_t reg;
    int ok;
  CODE:
    ENTER;
    db_av_to_doubles(aTHX_ x_av, &cx, &nx);
    SAVEFREEPV(cx);
    db_av_to_doubles(aTHX_ y_av, &cy, &ny);
    SAVEFREEPV(cy);
    if (nx != ny)
      croak("theil_sen_fit: x and y must have equal length");
    ok = db_theil_sen_fit(cx, cy, nx, &reg);
    LEAVE;
    if (!ok)
      croak("theil_sen_fit: failed (need 2..4096 finite points with distinct x values)");
    RETVAL = db_reg_to_hvref(aTHX_ &reg);
  OUTPUT: RETVAL


SV*
classify_outliers(data_av)
    AV* data_av
  PREINIT:
    double* cdata = NULL;
    I32 n, total_outliers;
    db_outliers_t out;
    int ok;
    HV* hv;
  CODE:
    ENTER;
    db_av_to_doubles(aTHX_ data_av, &cdata, &n);
    SAVEFREEPV(cdata);
    ok = db_classify_outliers(cdata, n, &out);
    LEAVE;
    if (!ok)
      croak("classify_outliers: requires non-empty finite sample");
    total_outliers = out.low_severe + out.low_mild + out.high_mild + out.high_severe;
    hv = newHV();
    hv_stores(hv, "q1",             newSVnv(out.q1));
    hv_stores(hv, "median",         newSVnv(out.median));
    hv_stores(hv, "q3",             newSVnv(out.q3));
    hv_stores(hv, "iqr",            newSVnv(out.iqr));
    hv_stores(hv, "low_severe",     newSViv(out.low_severe));
    hv_stores(hv, "low_mild",       newSViv(out.low_mild));
    hv_stores(hv, "high_mild",      newSViv(out.high_mild));
    hv_stores(hv, "high_severe",    newSViv(out.high_severe));
    hv_stores(hv, "total_outliers", newSViv(total_outliers));
    hv_stores(hv, "total_pct",      newSVnv(100.0 * (double)total_outliers / (double)n));
    RETVAL = newRV_noinc((SV*)hv);
  OUTPUT: RETVAL


SV*
lag1_autocorr(data_av)
    AV* data_av
  PREINIT:
    double* cdata = NULL;
    I32 n;
    double r;
  CODE:
    ENTER;
    db_av_to_doubles(aTHX_ data_av, &cdata, &n);
    SAVEFREEPV(cdata);
    r = db_lag1_autocorr(cdata, n);
    LEAVE;
    if (DB_ISNAN(r))
      RETVAL = &PL_sv_undef;
    else
      RETVAL = newSVnv(r);
  OUTPUT: RETVAL


SV*
multimodality_check(data_av)
    AV* data_av
  PREINIT:
    double* cdata = NULL;
    I32 n;
    db_multimodality_t mm;
    int ok;
    HV* hv;
  CODE:
    ENTER;
    db_av_to_doubles(aTHX_ data_av, &cdata, &n);
    SAVEFREEPV(cdata);
    ok = db_multimodality_check(cdata, n, &mm);
    LEAVE;
    if (!ok)
      croak("multimodality_check: sample contains non-finite values");
    hv = newHV();
    hv_stores(hv, "bimodality_coeff", newSVnv(mm.bimodality_coeff));
    hv_stores(hv, "is_multimodal",    newSViv(mm.is_multimodal));
    RETVAL = newRV_noinc((SV*)hv);
  OUTPUT: RETVAL


SV*
mann_whitney_u(a_av, b_av)
    AV* a_av
    AV* b_av
  PREINIT:
    double *ca = NULL, *cb = NULL;
    I32 na, nb;
    double ua, ub, umin, pval;
    int ok;
    HV* hv;
  CODE:
    ENTER;
    db_av_to_doubles(aTHX_ a_av, &ca, &na);
    SAVEFREEPV(ca);
    db_av_to_doubles(aTHX_ b_av, &cb, &nb);
    SAVEFREEPV(cb);
    ok = db_mann_whitney_u(ca, na, cb, nb, &ua, &ub, &umin, &pval);
    LEAVE;
    if (!ok)
      croak("mann_whitney_u: requires non-empty finite samples");
    hv = newHV();
    hv_stores(hv, "u_stat",  newSVnv(umin));
    hv_stores(hv, "u_a",     newSVnv(ua));
    hv_stores(hv, "u_b",     newSVnv(ub));
    hv_stores(hv, "p_value", newSVnv(pval));
    RETVAL = newRV_noinc((SV*)hv);
  OUTPUT: RETVAL
