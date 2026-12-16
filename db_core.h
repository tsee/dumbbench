#ifndef DB_CORE_H
#define DB_CORE_H

typedef enum {
  DB_CPU_SCOPE_THREAD   = 0,
  DB_CPU_SCOPE_PROCESS  = 1,
  DB_CPU_SCOPE_CHILDREN = 2
} db_cpu_scope_t;

typedef struct {
  double total_sec;
  double user_sec;  /* < 0.0 if user/sys split unavailable */
  double sys_sec;   /* < 0.0 if user/sys split unavailable */
  int    valid;
} db_cpu_sample_t;

double      db_clock_now_sec(int use_raw);
double      db_clock_resolution_ns(int use_raw);
const char* db_clock_source_name(int use_raw);

int         db_cpu_clock_available(int scope);
double      db_cpu_clock_resolution_ns(int scope);
const char* db_cpu_clock_source_name(int scope);
int         db_cpu_now(int scope, db_cpu_sample_t* out);

#endif /* DB_CORE_H */
