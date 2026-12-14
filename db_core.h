#ifndef DB_CORE_H
#define DB_CORE_H

double db_clock_now_sec(int use_raw);
double db_clock_resolution_ns(int use_raw);
const char* db_clock_source_name(int use_raw);

#endif /* DB_CORE_H */
