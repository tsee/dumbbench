#if !defined(__APPLE__) && !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#  define _POSIX_C_SOURCE 199309L
#endif

#include "EXTERN.h"
#include "perl.h"
#include "db_core.h"

#ifdef _WIN32
#  include <windows.h>
#elif defined(__APPLE__)
#  include <time.h>
#  include <mach/mach_time.h>
#else
#  include <time.h>
#endif

#if !defined(_WIN32) && defined(CLOCK_MONOTONIC)
static clockid_t
db_select_clockid(int use_raw)
{
#  ifdef CLOCK_MONOTONIC_RAW
  if (use_raw)
    return CLOCK_MONOTONIC_RAW;
#  else
  PERL_UNUSED_VAR(use_raw);
#  endif
  return CLOCK_MONOTONIC;
}
#endif

double
db_clock_now_sec(int use_raw)
{
#ifdef _WIN32
  static LARGE_INTEGER freq;
  static int have_freq = 0;
  LARGE_INTEGER cnt;
  PERL_UNUSED_VAR(use_raw);
  if (!have_freq) {
    QueryPerformanceFrequency(&freq);
    have_freq = 1;
  }
  QueryPerformanceCounter(&cnt);
  if (freq.QuadPart <= 0)
    return 0.0;
  return (double)cnt.QuadPart / (double)freq.QuadPart;
#elif defined(CLOCK_MONOTONIC)
  struct timespec ts;
  clockid_t cid = db_select_clockid(use_raw);
  if (clock_gettime(cid, &ts) != 0) {
#  ifdef CLOCK_MONOTONIC_RAW
    if (use_raw && clock_gettime(CLOCK_MONOTONIC, &ts) == 0)
      return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
#  endif
    return 0.0;
  }
  return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
#elif defined(__APPLE__)
  static mach_timebase_info_data_t tb;
  static int have_tb = 0;
  uint64_t t;
  PERL_UNUSED_VAR(use_raw);
  if (!have_tb) {
    mach_timebase_info(&tb);
    have_tb = 1;
  }
  t = mach_absolute_time();
  return ((double)t * (double)tb.numer / (double)tb.denom) * 1e-9;
#else
  PERL_UNUSED_VAR(use_raw);
  return 0.0;
#endif
}

double
db_clock_resolution_ns(int use_raw)
{
#ifdef _WIN32
  LARGE_INTEGER freq;
  PERL_UNUSED_VAR(use_raw);
  if (QueryPerformanceFrequency(&freq) && freq.QuadPart > 0) {
    double res_ns = 1e9 / (double)freq.QuadPart;
    return res_ns >= 1.0 ? res_ns : 1.0;
  }
  return 1000.0;
#elif defined(CLOCK_MONOTONIC)
  struct timespec res;
  clockid_t cid = db_select_clockid(use_raw);
  double res_ns = 1.0;
  if (clock_getres(cid, &res) == 0) {
    res_ns = (double)res.tv_sec * 1e9 + (double)res.tv_nsec;
  }
  else if (clock_getres(CLOCK_MONOTONIC, &res) == 0) {
    res_ns = (double)res.tv_sec * 1e9 + (double)res.tv_nsec;
  }
  if (res_ns <= 1.0) {
    /* Empirical positive-delta probe capped at 256 reads */
    double t0 = db_clock_now_sec(use_raw);
    int i;
    for (i = 0; i < 256; ++i) {
      double t1 = db_clock_now_sec(use_raw);
      if (t1 > t0) {
        double d_ns = (t1 - t0) * 1e9;
        if (d_ns > res_ns)
          res_ns = d_ns;
        break;
      }
    }
  }
  return res_ns >= 1.0 ? res_ns : 1.0;
#elif defined(__APPLE__)
  mach_timebase_info_data_t tb;
  double res_ns;
  PERL_UNUSED_VAR(use_raw);
  mach_timebase_info(&tb);
  res_ns = (double)tb.numer / (double)tb.denom;
  return res_ns >= 1.0 ? res_ns : 1.0;
#else
  PERL_UNUSED_VAR(use_raw);
  return 1000.0;
#endif
}

const char*
db_clock_source_name(int use_raw)
{
#ifdef _WIN32
  PERL_UNUSED_VAR(use_raw);
  return "QueryPerformanceCounter";
#elif defined(CLOCK_MONOTONIC)
#  ifdef CLOCK_MONOTONIC_RAW
  if (use_raw) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC_RAW, &ts) == 0)
      return "CLOCK_MONOTONIC_RAW";
  }
#  else
  PERL_UNUSED_VAR(use_raw);
#  endif
  return "CLOCK_MONOTONIC";
#elif defined(__APPLE__)
  PERL_UNUSED_VAR(use_raw);
  return "mach_absolute_time";
#else
  PERL_UNUSED_VAR(use_raw);
  return "Time::HiRes";
#endif
}
