#if !defined(__APPLE__) && !defined(_WIN32)
#  if (defined(__sun) || defined(__SVR4)) && !defined(__EXTENSIONS__)
#    define __EXTENSIONS__ 1
#  endif
#  if !defined(_POSIX_C_SOURCE)
#    define _POSIX_C_SOURCE 200112L
#  endif
#endif

#include "EXTERN.h"
#include "perl.h"
#include "db_core.h"

#ifdef _WIN32
#  include <windows.h>
#elif defined(__APPLE__)
#  include <time.h>
#  include <sys/resource.h>
#  include <mach/mach_time.h>
#else
#  include <time.h>
#  include <sys/time.h>
#  ifdef I_SYS_RESOURCE
#    include <sys/resource.h>
#  elif !defined(_WIN32)
#    include <sys/resource.h>
#  endif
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

#ifdef _WIN32
static double
db_filetime_to_sec(const FILETIME* ft)
{
  ULARGE_INTEGER u;
  u.LowPart  = ft->dwLowDateTime;
  u.HighPart = ft->dwHighDateTime;
  return (double)u.QuadPart * 1e-7;
}
#else
static double
db_timeval_to_sec(const struct timeval* tv)
{
  return (double)tv->tv_sec + (double)tv->tv_usec * 1e-6;
}
#endif

int
db_cpu_now(int scope, db_cpu_sample_t* out)
{
  if (out == NULL)
    return 0;
  out->total_sec = 0.0;
  out->user_sec  = -1.0;
  out->sys_sec   = -1.0;
  out->valid     = 0;

#ifdef _WIN32
  if (scope == DB_CPU_SCOPE_THREAD) {
    FILETIME ft_create, ft_exit, ft_kernel, ft_user;
    if (GetThreadTimes(GetCurrentThread(), &ft_create, &ft_exit, &ft_kernel, &ft_user)) {
      out->user_sec  = db_filetime_to_sec(&ft_user);
      out->sys_sec   = db_filetime_to_sec(&ft_kernel);
      out->total_sec = out->user_sec + out->sys_sec;
      out->valid     = 1;
      return 1;
    }
    return 0;
  }
  else if (scope == DB_CPU_SCOPE_PROCESS) {
    FILETIME ft_create, ft_exit, ft_kernel, ft_user;
    if (GetProcessTimes(GetCurrentProcess(), &ft_create, &ft_exit, &ft_kernel, &ft_user)) {
      out->user_sec  = db_filetime_to_sec(&ft_user);
      out->sys_sec   = db_filetime_to_sec(&ft_kernel);
      out->total_sec = out->user_sec + out->sys_sec;
      out->valid     = 1;
      return 1;
    }
    return 0;
  }
  return 0;
#else
  if (scope == DB_CPU_SCOPE_THREAD) {
#  ifdef CLOCK_THREAD_CPUTIME_ID
    struct timespec ts;
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0) {
      out->total_sec = (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
#    ifdef RUSAGE_THREAD
      {
        struct rusage ru;
        if (getrusage(RUSAGE_THREAD, &ru) == 0) {
          out->user_sec = db_timeval_to_sec(&ru.ru_utime);
          out->sys_sec  = db_timeval_to_sec(&ru.ru_stime);
        }
      }
#    endif
      out->valid = 1;
      return 1;
    }
#  endif
#  if defined(__sun) || defined(__SVR4)
    {
      hrtime_t hv = gethrvtime();
      if (hv >= 0) {
        out->total_sec = (double)hv * 1e-9;
        out->valid     = 1;
        return 1;
      }
    }
#  endif
    {
      struct rusage ru;
      if (getrusage(RUSAGE_SELF, &ru) == 0) {
        out->user_sec  = db_timeval_to_sec(&ru.ru_utime);
        out->sys_sec   = db_timeval_to_sec(&ru.ru_stime);
        out->total_sec = out->user_sec + out->sys_sec;
        out->valid     = 1;
        return 1;
      }
    }
    return 0;
  }
  else if (scope == DB_CPU_SCOPE_PROCESS) {
    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
      out->user_sec  = db_timeval_to_sec(&ru.ru_utime);
      out->sys_sec   = db_timeval_to_sec(&ru.ru_stime);
      out->total_sec = out->user_sec + out->sys_sec;
      out->valid     = 1;
      return 1;
    }
#  ifdef CLOCK_PROCESS_CPUTIME_ID
    {
      struct timespec ts;
      if (clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &ts) == 0) {
        out->total_sec = (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
        out->valid     = 1;
        return 1;
      }
    }
#  endif
    return 0;
  }
  else if (scope == DB_CPU_SCOPE_CHILDREN) {
    struct rusage ru;
    if (getrusage(RUSAGE_CHILDREN, &ru) == 0) {
      out->user_sec  = db_timeval_to_sec(&ru.ru_utime);
      out->sys_sec   = db_timeval_to_sec(&ru.ru_stime);
      out->total_sec = out->user_sec + out->sys_sec;
      out->valid     = 1;
      return 1;
    }
    return 0;
  }
  return 0;
#endif
}

int
db_cpu_clock_available(int scope)
{
  db_cpu_sample_t s;
  return db_cpu_now(scope, &s) ? 1 : 0;
}

double
db_cpu_clock_resolution_ns(int scope)
{
#ifdef _WIN32
  if (scope == DB_CPU_SCOPE_THREAD || scope == DB_CPU_SCOPE_PROCESS)
    return 15625000.0; /* standard ~15.625 ms Win32 thread/process quantum */
  return 0.0;
#else
  if (scope == DB_CPU_SCOPE_THREAD) {
#  ifdef CLOCK_THREAD_CPUTIME_ID
    struct timespec res;
    if (clock_getres(CLOCK_THREAD_CPUTIME_ID, &res) == 0) {
      double res_ns = (double)res.tv_sec * 1e9 + (double)res.tv_nsec;
      return res_ns >= 1.0 ? res_ns : 1.0;
    }
#  endif
    return 1000.0;
  }
  else if (scope == DB_CPU_SCOPE_PROCESS || scope == DB_CPU_SCOPE_CHILDREN) {
    return 1000.0;
  }
  return 0.0;
#endif
}

const char*
db_cpu_clock_source_name(int scope)
{
#ifdef _WIN32
  if (scope == DB_CPU_SCOPE_THREAD)
    return "GetThreadTimes";
  if (scope == DB_CPU_SCOPE_PROCESS)
    return "GetProcessTimes";
  return "unavailable";
#else
  if (scope == DB_CPU_SCOPE_THREAD) {
#  ifdef CLOCK_THREAD_CPUTIME_ID
    struct timespec ts;
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0)
      return "CLOCK_THREAD_CPUTIME_ID";
#  endif
#  if defined(__sun) || defined(__SVR4)
    return "gethrvtime";
#  else
    return "getrusage(RUSAGE_SELF)";
#  endif
  }
  if (scope == DB_CPU_SCOPE_PROCESS)
    return "getrusage(RUSAGE_SELF)";
  if (scope == DB_CPU_SCOPE_CHILDREN)
    return "getrusage(RUSAGE_CHILDREN)";
  return "unavailable";
#endif
}
