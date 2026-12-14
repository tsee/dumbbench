#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

#include "ppport.h"
#include "db_core.h"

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
