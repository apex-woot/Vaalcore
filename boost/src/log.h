// Logging to ~/Library/Logs/poe2-mac-boost.log. Never call from a signal or exception handler: the thread it stopped may
// hold the malloc or stdio lock.
#pragma once
void boost_log(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
