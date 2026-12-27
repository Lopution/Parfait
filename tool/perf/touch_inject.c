/*
 * 240Hz Type-B multitouch evdev injector for Android KernelSU benchmarking.
 *
 * Compiles cleanly with zero external dependencies under both host `cc` and
 * Android NDK `aarch64-linux-android*-clang` (-std=c11 -O2 -Wall -Wextra -Werror -lm).
 *
 * Stdin protocol (strictly parsed, zero shell execution):
 *   PHASE <name>
 *   SLEEP <ms>
 *   TAP <x> <y> [dur_ms=45]
 *   FLING <x1> <y1> <x2> <y2> <dur_ms> [power=1.65]
 *   DRAG <x1> <y1> <x2> <y2> <dur_ms>
 *   CATCH <x> <y> <dy> <dur_ms>
 *   PINCH <cx> <cy> <r_start> <r_end> <dur_ms>
 */

#define _POSIX_C_SOURCE 200809L

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/input.h>
#include <math.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define STEP_NS 4166667LL /* 240 Hz */
#define NS_PER_SEC 1000000000LL
#define MAX_SLOTS 2
#define DEFAULT_SCREEN_W 1440
#define DEFAULT_SCREEN_H 3136
#define DEFAULT_AXIS_SCALE 16
#define DEFAULT_TAP_MS 45.0
#define DEFAULT_FLING_POWER 1.65
#define MIN_CATCH_DY_PX 120.0
#define MAX_TRACKING_ID 65535
#define LINE_BUF_CAP 512

#ifndef ABS_MT_SLOT
#define ABS_MT_SLOT 0x2f
#endif
#ifndef ABS_MT_POSITION_X
#define ABS_MT_POSITION_X 0x35
#endif
#ifndef ABS_MT_POSITION_Y
#define ABS_MT_POSITION_Y 0x36
#endif
#ifndef ABS_MT_TRACKING_ID
#define ABS_MT_TRACKING_ID 0x39
#endif
#ifndef BTN_TOUCH
#define BTN_TOUCH 0x14a
#endif
#ifndef CLOCK_BOOTTIME
#define CLOCK_BOOTTIME 7
#endif

static volatile sig_atomic_t g_stop = 0;
static volatile sig_atomic_t g_fd = -1;
static volatile sig_atomic_t g_slot_active[MAX_SLOTS] = {0, 0};

typedef struct {
  int fd;
  int screen_w;
  int screen_h;
  int32_t x_min;
  int32_t x_max;
  int32_t y_min;
  int32_t y_max;
  int32_t next_tid;
  bool dry_run;
  FILE *phase_log;
  int marker_fd;
  bool marker_open_slice;
  pid_t pid;
} Injector;

static int write_all_raw(int fd, const void *buf, size_t len) {
  const uint8_t *p = (const uint8_t *)buf;
  while (len > 0) {
    ssize_t n = write(fd, p, len);
    if (n < 0) {
      if (errno == EINTR) {
        continue;
      }
      return -1;
    }
    p += (size_t)n;
    len -= (size_t)n;
  }
  return 0;
}

static void init_event(struct input_event *ev, uint16_t type, uint16_t code,
                       int32_t value) {
  memset(ev, 0, sizeof(*ev));
  ev->type = type;
  ev->code = code;
  ev->value = value;
}

static void handle_signal(int sig) {
  (void)sig;
  g_stop = 1;
  int fd = (int)g_fd;
  if (fd < 0) {
    return;
  }
  struct input_event evs[MAX_SLOTS * 2 + 2];
  size_t count = 0;
  bool any = false;
  for (int s = 0; s < MAX_SLOTS; ++s) {
    if (g_slot_active[s]) {
      init_event(&evs[count++], EV_ABS, ABS_MT_SLOT, s);
      init_event(&evs[count++], EV_ABS, ABS_MT_TRACKING_ID, -1);
      g_slot_active[s] = 0;
      any = true;
    }
  }
  if (any) {
    init_event(&evs[count++], EV_KEY, BTN_TOUCH, 0);
    init_event(&evs[count++], EV_SYN, SYN_REPORT, 0);
    ssize_t ignored = write(fd, evs, count * sizeof(evs[0]));
    (void)ignored;
  }
}

static int install_signals(void) {
  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_handler = handle_signal;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = 0; /* Do not set SA_RESTART so blocking reads/sleeps exit. */
  if (sigaction(SIGINT, &sa, NULL) != 0) {
    return -1;
  }
  if (sigaction(SIGTERM, &sa, NULL) != 0) {
    return -1;
  }
  return 0;
}

static uint64_t timespec_to_ns(const struct timespec *ts) {
  return (uint64_t)ts->tv_sec * (uint64_t)NS_PER_SEC + (uint64_t)ts->tv_nsec;
}

static void add_ns(struct timespec *ts, int64_t delta_ns) {
  int64_t sec = delta_ns / NS_PER_SEC;
  int64_t nsec = delta_ns % NS_PER_SEC;
  ts->tv_sec += (time_t)sec;
  ts->tv_nsec += (long)nsec;
  if (ts->tv_nsec >= NS_PER_SEC) {
    ts->tv_sec += 1;
    ts->tv_nsec -= NS_PER_SEC;
  } else if (ts->tv_nsec < 0) {
    ts->tv_sec -= 1;
    ts->tv_nsec += NS_PER_SEC;
  }
}

static int sleep_until_mono(const struct timespec *target) {
  while (!g_stop) {
    int rc = clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, target, NULL);
    if (rc == 0) {
      return 0;
    }
    if (rc != EINTR) {
      fprintf(stderr, "clock_nanosleep failed: %s\n", strerror(rc));
      return -1;
    }
  }
  return -1;
}

static int sleep_ms(double ms) {
  if (ms <= 0.0) {
    return g_stop ? -1 : 0;
  }
  struct timespec target;
  if (clock_gettime(CLOCK_MONOTONIC, &target) != 0) {
    perror("clock_gettime(CLOCK_MONOTONIC)");
    return -1;
  }
  add_ns(&target, (int64_t)llround(ms * 1000000.0));
  return sleep_until_mono(&target);
}

static int32_t next_tracking_id(Injector *inj) {
  int32_t tid = inj->next_tid++;
  if (inj->next_tid > MAX_TRACKING_ID) {
    inj->next_tid = 1;
  }
  return tid;
}

static double clamp_d(double v, double lo, double hi) {
  if (v < lo) {
    return lo;
  }
  if (v > hi) {
    return hi;
  }
  return v;
}

static int32_t px_to_axis(double px, int screen_dim, int32_t axis_min,
                          int32_t axis_max) {
  double clamped = clamp_d(px, 0.0, (double)screen_dim);
  double ratio = screen_dim > 0 ? (clamped / (double)screen_dim) : 0.0;
  double raw = (double)axis_min + ratio * (double)(axis_max - axis_min);
  int64_t val = llround(raw);
  if (val < axis_min) {
    return axis_min;
  }
  if (val > axis_max) {
    return axis_max;
  }
  return (int32_t)val;
}

static int emit_events(Injector *inj, const struct input_event *evs,
                       size_t count) {
  if (inj->dry_run || count == 0) {
    return 0;
  }
  if (write_all_raw(inj->fd, evs, count * sizeof(evs[0])) != 0) {
    perror("write evdev");
    return -1;
  }
  return 0;
}

static int release_all_slots(Injector *inj) {
  if (inj->dry_run || inj->fd < 0) {
    for (int s = 0; s < MAX_SLOTS; ++s) {
      g_slot_active[s] = 0;
    }
    return 0;
  }
  struct input_event evs[MAX_SLOTS * 2 + 2];
  size_t count = 0;
  bool any = false;
  for (int s = 0; s < MAX_SLOTS; ++s) {
    if (g_slot_active[s]) {
      init_event(&evs[count++], EV_ABS, ABS_MT_SLOT, s);
      init_event(&evs[count++], EV_ABS, ABS_MT_TRACKING_ID, -1);
      g_slot_active[s] = 0;
      any = true;
    }
  }
  if (!any) {
    return 0;
  }
  init_event(&evs[count++], EV_KEY, BTN_TOUCH, 0);
  init_event(&evs[count++], EV_SYN, SYN_REPORT, 0);
  return emit_events(inj, evs, count);
}

static int emit_single_down(Injector *inj, double x, double y) {
  int32_t tid = next_tracking_id(inj);
  int32_t ax = px_to_axis(x, inj->screen_w, inj->x_min, inj->x_max);
  int32_t ay = px_to_axis(y, inj->screen_h, inj->y_min, inj->y_max);
  struct input_event evs[6];
  init_event(&evs[0], EV_ABS, ABS_MT_SLOT, 0);
  init_event(&evs[1], EV_ABS, ABS_MT_TRACKING_ID, tid);
  init_event(&evs[2], EV_ABS, ABS_MT_POSITION_X, ax);
  init_event(&evs[3], EV_ABS, ABS_MT_POSITION_Y, ay);
  init_event(&evs[4], EV_KEY, BTN_TOUCH, 1);
  init_event(&evs[5], EV_SYN, SYN_REPORT, 0);
  g_slot_active[0] = 1;
  return emit_events(inj, evs, 6);
}

static int emit_single_move(Injector *inj, double x, double y) {
  int32_t ax = px_to_axis(x, inj->screen_w, inj->x_min, inj->x_max);
  int32_t ay = px_to_axis(y, inj->screen_h, inj->y_min, inj->y_max);
  struct input_event evs[4];
  init_event(&evs[0], EV_ABS, ABS_MT_SLOT, 0);
  init_event(&evs[1], EV_ABS, ABS_MT_POSITION_X, ax);
  init_event(&evs[2], EV_ABS, ABS_MT_POSITION_Y, ay);
  init_event(&evs[3], EV_SYN, SYN_REPORT, 0);
  return emit_events(inj, evs, 4);
}

static int emit_single_up(Injector *inj) {
  struct input_event evs[4];
  init_event(&evs[0], EV_ABS, ABS_MT_SLOT, 0);
  init_event(&evs[1], EV_ABS, ABS_MT_TRACKING_ID, -1);
  init_event(&evs[2], EV_KEY, BTN_TOUCH, 0);
  init_event(&evs[3], EV_SYN, SYN_REPORT, 0);
  g_slot_active[0] = 0;
  return emit_events(inj, evs, 4);
}

static int emit_dual_down(Injector *inj, double x0, double y0, double x1,
                          double y1) {
  int32_t t0 = next_tracking_id(inj);
  int32_t t1 = next_tracking_id(inj);
  struct input_event evs[10];
  init_event(&evs[0], EV_ABS, ABS_MT_SLOT, 0);
  init_event(&evs[1], EV_ABS, ABS_MT_TRACKING_ID, t0);
  init_event(&evs[2], EV_ABS, ABS_MT_POSITION_X,
             px_to_axis(x0, inj->screen_w, inj->x_min, inj->x_max));
  init_event(&evs[3], EV_ABS, ABS_MT_POSITION_Y,
             px_to_axis(y0, inj->screen_h, inj->y_min, inj->y_max));
  init_event(&evs[4], EV_ABS, ABS_MT_SLOT, 1);
  init_event(&evs[5], EV_ABS, ABS_MT_TRACKING_ID, t1);
  init_event(&evs[6], EV_ABS, ABS_MT_POSITION_X,
             px_to_axis(x1, inj->screen_w, inj->x_min, inj->x_max));
  init_event(&evs[7], EV_ABS, ABS_MT_POSITION_Y,
             px_to_axis(y1, inj->screen_h, inj->y_min, inj->y_max));
  init_event(&evs[8], EV_KEY, BTN_TOUCH, 1);
  init_event(&evs[9], EV_SYN, SYN_REPORT, 0);
  g_slot_active[0] = 1;
  g_slot_active[1] = 1;
  return emit_events(inj, evs, 10);
}

static int emit_dual_move(Injector *inj, double x0, double y0, double x1,
                          double y1) {
  struct input_event evs[7];
  init_event(&evs[0], EV_ABS, ABS_MT_SLOT, 0);
  init_event(&evs[1], EV_ABS, ABS_MT_POSITION_X,
             px_to_axis(x0, inj->screen_w, inj->x_min, inj->x_max));
  init_event(&evs[2], EV_ABS, ABS_MT_POSITION_Y,
             px_to_axis(y0, inj->screen_h, inj->y_min, inj->y_max));
  init_event(&evs[3], EV_ABS, ABS_MT_SLOT, 1);
  init_event(&evs[4], EV_ABS, ABS_MT_POSITION_X,
             px_to_axis(x1, inj->screen_w, inj->x_min, inj->x_max));
  init_event(&evs[5], EV_ABS, ABS_MT_POSITION_Y,
             px_to_axis(y1, inj->screen_h, inj->y_min, inj->y_max));
  init_event(&evs[6], EV_SYN, SYN_REPORT, 0);
  return emit_events(inj, evs, 7);
}

static int emit_dual_up(Injector *inj) {
  struct input_event evs[6];
  init_event(&evs[0], EV_ABS, ABS_MT_SLOT, 0);
  init_event(&evs[1], EV_ABS, ABS_MT_TRACKING_ID, -1);
  init_event(&evs[2], EV_ABS, ABS_MT_SLOT, 1);
  init_event(&evs[3], EV_ABS, ABS_MT_TRACKING_ID, -1);
  init_event(&evs[4], EV_KEY, BTN_TOUCH, 0);
  init_event(&evs[5], EV_SYN, SYN_REPORT, 0);
  g_slot_active[0] = 0;
  g_slot_active[1] = 0;
  return emit_events(inj, evs, 6);
}

static void close_trace_marker_slice(Injector *inj) {
  if (inj->marker_fd < 0 || !inj->marker_open_slice) {
    return;
  }
  char buf[64];
  int n = snprintf(buf, sizeof(buf), "E|%d\n", (int)inj->pid);
  if (n > 0) {
    ssize_t ignored = write(inj->marker_fd, buf, (size_t)n);
    (void)ignored;
  }
  inj->marker_open_slice = false;
}

static int open_trace_marker_best_effort(void) {
  int fd = open("/sys/kernel/tracing/trace_marker", O_WRONLY | O_CLOEXEC);
  if (fd >= 0) {
    return fd;
  }
  return open("/sys/kernel/debug/tracing/trace_marker", O_WRONLY | O_CLOEXEC);
}

static bool is_valid_phase_name(const char *name) {
  if (!name || name[0] == '\0') {
    return false;
  }
  for (const unsigned char *p = (const unsigned char *)name; *p != '\0'; ++p) {
    if (!(isalnum(*p) || *p == '_' || *p == '-' || *p == '.' || *p == ':')) {
      return false;
    }
  }
  return true;
}

static int log_phase(Injector *inj, const char *name, bool instant_marker) {
  if (!is_valid_phase_name(name)) {
    fprintf(stderr, "Invalid phase name: %s\n", name ? name : "(null)");
    return -1;
  }
  struct timespec bt;
  struct timespec rt;
  if (clock_gettime(CLOCK_BOOTTIME, &bt) != 0) {
    perror("clock_gettime(CLOCK_BOOTTIME)");
    return -1;
  }
  if (clock_gettime(CLOCK_REALTIME, &rt) != 0) {
    perror("clock_gettime(CLOCK_REALTIME)");
    return -1;
  }
  uint64_t boottime_ns = timespec_to_ns(&bt);
  uint64_t wall_ms = (uint64_t)rt.tv_sec * 1000ULL +
                     (uint64_t)rt.tv_nsec / 1000000ULL;

  if (inj->phase_log) {
    fprintf(inj->phase_log, "%" PRIu64 " %" PRIu64 " %s\n", boottime_ns,
            wall_ms, name);
    fflush(inj->phase_log);
  }
  if (inj->marker_fd >= 0) {
    if (inj->marker_open_slice) {
      close_trace_marker_slice(inj);
    }
    char buf[256];
    int n = snprintf(buf, sizeof(buf), "B|%d|parfait_phase:%s\n",
                     (int)inj->pid, name);
    if (n > 0 && n < (int)sizeof(buf)) {
      ssize_t ignored = write(inj->marker_fd, buf, (size_t)n);
      (void)ignored;
      inj->marker_open_slice = true;
      if (instant_marker) {
        close_trace_marker_slice(inj);
      }
    }
  }
  if (inj->dry_run || instant_marker) {
    printf("PHASE %" PRIu64 " %" PRIu64 " %s\n", boottime_ns, wall_ms, name);
    fflush(stdout);
  }
  return 0;
}

static double ease_cubic_in_out(double t) {
  return t * t * (3.0 - 2.0 * t);
}

static double ease_cubic_out(double t) {
  double inv = 1.0 - t;
  return 1.0 - inv * inv * inv;
}

static int run_single_curve(Injector *inj, const char *kind, double x1,
                            double y1, double x2, double y2, double dur_ms,
                            double power, bool use_power, bool use_ease_out) {
  int steps = (int)ceil((dur_ms * 1000000.0) / (double)STEP_NS);
  if (steps < 2) {
    steps = 2;
  }
  double step_s = (dur_ms / 1000.0) / (double)steps;
  double prev_x = x1;
  double prev_y = y1;
  double term_vel = 0.0;

  struct timespec next;
  if (!inj->dry_run && clock_gettime(CLOCK_MONOTONIC, &next) != 0) {
    perror("clock_gettime(CLOCK_MONOTONIC)");
    return -1;
  }
  if (emit_single_down(inj, x1, y1) != 0) {
    return -1;
  }

  for (int i = 1; i <= steps; ++i) {
    double t = (double)i / (double)steps;
    double u = use_power ? pow(t, power)
                         : (use_ease_out ? ease_cubic_out(t)
                                         : ease_cubic_in_out(t));
    double cx = x1 + (x2 - x1) * u;
    double cy = y1 + (y2 - y1) * u;
    if (i == steps) {
      cx = x2;
      cy = y2;
      term_vel = hypot(cx - prev_x, cy - prev_y) / step_s;
    }
    if (!inj->dry_run) {
      add_ns(&next, STEP_NS);
      if (sleep_until_mono(&next) != 0) {
        release_all_slots(inj);
        return -1;
      }
    }
    if (emit_single_move(inj, cx, cy) != 0) {
      release_all_slots(inj);
      return -1;
    }
    prev_x = cx;
    prev_y = cy;
  }

  /* Emit UP immediately after the final moving frame with zero pause so
   * Android MultiTouchInputMapper delivers (x2, y2) and VelocityTracker
   * preserves terminal momentum. */
  if (emit_single_up(inj) != 0) {
    return -1;
  }
  if (inj->dry_run) {
    double dist = hypot(x2 - x1, y2 - y1);
    double avg_vel = dist / (dur_ms / 1000.0);
    double ratio = avg_vel > 1e-6 ? (term_vel / avg_vel) : 0.0;
    printf("%s samples=%d start=(%.1f,%.1f) end=(%.1f,%.1f) dur_ms=%.1f "
           "avg_vel=%.1fpx/s term_vel=%.1fpx/s ratio=%.3f\n",
           kind, steps + 1, x1, y1, x2, y2, dur_ms, avg_vel, term_vel, ratio);
  }
  return 0;
}

static int run_tap(Injector *inj, double x, double y, double dur_ms) {
  if (emit_single_down(inj, x, y) != 0) {
    return -1;
  }
  if (!inj->dry_run && sleep_ms(dur_ms) != 0) {
    release_all_slots(inj);
    return -1;
  }
  if (emit_single_up(inj) != 0) {
    return -1;
  }
  if (inj->dry_run) {
    printf("TAP samples=2 start=(%.1f,%.1f) end=(%.1f,%.1f) dur_ms=%.1f "
           "term_vel=0.0px/s\n",
           x, y, x, y, dur_ms);
  }
  return 0;
}

static int run_pinch(Injector *inj, double cx, double cy, double r_start,
                     double r_end, double dur_ms) {
  int steps = (int)ceil((dur_ms * 1000000.0) / (double)STEP_NS);
  if (steps < 2) {
    steps = 2;
  }
  double step_s = (dur_ms / 1000.0) / (double)steps;
  double prev_r = r_start;
  double term_vel = 0.0;

  struct timespec next;
  if (!inj->dry_run && clock_gettime(CLOCK_MONOTONIC, &next) != 0) {
    perror("clock_gettime(CLOCK_MONOTONIC)");
    return -1;
  }
  if (emit_dual_down(inj, cx - r_start, cy, cx + r_start, cy) != 0) {
    return -1;
  }
  for (int i = 1; i <= steps; ++i) {
    double t = (double)i / (double)steps;
    double u = ease_cubic_in_out(t);
    double r = (i == steps) ? r_end : (r_start + (r_end - r_start) * u);
    if (i == steps) {
      term_vel = fabs(r - prev_r) / step_s;
    }
    if (!inj->dry_run) {
      add_ns(&next, STEP_NS);
      if (sleep_until_mono(&next) != 0) {
        release_all_slots(inj);
        return -1;
      }
    }
    if (emit_dual_move(inj, cx - r, cy, cx + r, cy) != 0) {
      release_all_slots(inj);
      return -1;
    }
    prev_r = r;
  }
  if (emit_dual_up(inj) != 0) {
    return -1;
  }
  if (inj->dry_run) {
    printf("PINCH samples=%d slots=2 start=(%.1f,%.1f)|(%.1f,%.1f) "
           "end=(%.1f,%.1f)|(%.1f,%.1f) dur_ms=%.1f term_vel=%.1fpx/s\n",
           steps + 1, cx - r_start, cy, cx + r_start, cy, cx - r_end, cy,
           cx + r_end, cy, dur_ms, term_vel);
  }
  return 0;
}

static bool parse_double_strict(const char *tok, double *out) {
  if (!tok || tok[0] == '\0') {
    return false;
  }
  errno = 0;
  char *end = NULL;
  double v = strtod(tok, &end);
  if (errno != 0 || end == tok || *end != '\0' || !isfinite(v)) {
    return false;
  }
  *out = v;
  return true;
}

static int tokenize_line(char *line, char *toks[], int max_toks) {
  int n = 0;
  char *p = line;
  while (*p != '\0') {
    while (*p != '\0' && isspace((unsigned char)*p)) {
      ++p;
    }
    if (*p == '\0') {
      break;
    }
    if (n >= max_toks) {
      return -1;
    }
    toks[n++] = p;
    while (*p != '\0' && !isspace((unsigned char)*p)) {
      ++p;
    }
    if (*p != '\0') {
      *p++ = '\0';
    }
  }
  return n;
}

static int exec_command(Injector *inj, char *line, int lineno) {
  char *toks[8];
  int n = tokenize_line(line, toks, 8);
  if (n < 0) {
    fprintf(stderr, "line %d: too many tokens\n", lineno);
    return -1;
  }
  if (n == 0 || toks[0][0] == '#') {
    return 0;
  }
  const char *cmd = toks[0];
  if (strcmp(cmd, "PHASE") == 0) {
    if (n != 2) {
      fprintf(stderr, "line %d: usage: PHASE <name>\n", lineno);
      return -1;
    }
    return log_phase(inj, toks[1], false);
  }
  if (strcmp(cmd, "SLEEP") == 0) {
    double ms = 0.0;
    if (n != 2 || !parse_double_strict(toks[1], &ms) || ms < 0.0) {
      fprintf(stderr, "line %d: usage: SLEEP <ms>=0\n", lineno);
      return -1;
    }
    if (inj->dry_run) {
      printf("SLEEP ms=%.1f\n", ms);
      return 0;
    }
    return sleep_ms(ms);
  }
  if (strcmp(cmd, "TAP") == 0) {
    double x = 0.0, y = 0.0, dur_ms = DEFAULT_TAP_MS;
    if ((n != 3 && n != 4) || !parse_double_strict(toks[1], &x) ||
        !parse_double_strict(toks[2], &y) ||
        (n == 4 && !parse_double_strict(toks[3], &dur_ms)) || dur_ms < 1.0) {
      fprintf(stderr, "line %d: usage: TAP <x> <y> [dur_ms>=1]\n", lineno);
      return -1;
    }
    return run_tap(inj, x, y, dur_ms);
  }
  if (strcmp(cmd, "FLING") == 0) {
    double x1 = 0.0, y1 = 0.0, x2 = 0.0, y2 = 0.0, dur_ms = 0.0;
    double power = DEFAULT_FLING_POWER;
    if ((n != 6 && n != 7) || !parse_double_strict(toks[1], &x1) ||
        !parse_double_strict(toks[2], &y1) ||
        !parse_double_strict(toks[3], &x2) ||
        !parse_double_strict(toks[4], &y2) ||
        !parse_double_strict(toks[5], &dur_ms) || dur_ms < 1.0 ||
        (n == 7 && !parse_double_strict(toks[6], &power)) || power <= 0.1 ||
        power > 10.0) {
      fprintf(stderr,
              "line %d: usage: FLING <x1> <y1> <x2> <y2> <dur_ms>=1 [power]\n",
              lineno);
      return -1;
    }
    return run_single_curve(inj, "FLING", x1, y1, x2, y2, dur_ms, power, true,
                            false);
  }
  if (strcmp(cmd, "DRAG") == 0) {
    double x1 = 0.0, y1 = 0.0, x2 = 0.0, y2 = 0.0, dur_ms = 0.0;
    if (n != 6 || !parse_double_strict(toks[1], &x1) ||
        !parse_double_strict(toks[2], &y1) ||
        !parse_double_strict(toks[3], &x2) ||
        !parse_double_strict(toks[4], &y2) ||
        !parse_double_strict(toks[5], &dur_ms) || dur_ms < 1.0) {
      fprintf(stderr, "line %d: usage: DRAG <x1> <y1> <x2> <y2> <dur_ms>=1\n",
              lineno);
      return -1;
    }
    return run_single_curve(inj, "DRAG", x1, y1, x2, y2, dur_ms, 1.0, false,
                            false);
  }
  if (strcmp(cmd, "CATCH") == 0) {
    double x = 0.0, y = 0.0, dy = 0.0, dur_ms = 0.0;
    if (n != 5 || !parse_double_strict(toks[1], &x) ||
        !parse_double_strict(toks[2], &y) ||
        !parse_double_strict(toks[3], &dy) ||
        !parse_double_strict(toks[4], &dur_ms) || dur_ms < 1.0 ||
        fabs(dy) < MIN_CATCH_DY_PX) {
      fprintf(stderr,
              "line %d: usage: CATCH <x> <y> <dy with |dy|>=120> <dur_ms>=1\n",
              lineno);
      return -1;
    }
    return run_single_curve(inj, "CATCH", x, y, x, y + dy, dur_ms, 1.0, false,
                            true);
  }
  if (strcmp(cmd, "PINCH") == 0) {
    double cx = 0.0, cy = 0.0, r_start = 0.0, r_end = 0.0, dur_ms = 0.0;
    if (n != 6 || !parse_double_strict(toks[1], &cx) ||
        !parse_double_strict(toks[2], &cy) ||
        !parse_double_strict(toks[3], &r_start) ||
        !parse_double_strict(toks[4], &r_end) ||
        !parse_double_strict(toks[5], &dur_ms) || r_start < 1.0 ||
        r_end < 1.0 || dur_ms < 1.0) {
      fprintf(stderr,
              "line %d: usage: PINCH <cx> <cy> <r_start>=1 <r_end>=1 "
              "<dur_ms>=1\n",
              lineno);
      return -1;
    }
    return run_pinch(inj, cx, cy, r_start, r_end, dur_ms);
  }
  fprintf(stderr, "line %d: unknown command '%s'\n", lineno, cmd);
  return -1;
}

static bool parse_screen_arg(const char *arg, int *w, int *h) {
  int pw = 0;
  int ph = 0;
  char tail = '\0';
  if (sscanf(arg, "%dx%d%c", &pw, &ph, &tail) != 2 || pw <= 0 || ph <= 0) {
    return false;
  }
  *w = pw;
  *h = ph;
  return true;
}

int main(int argc, char **argv) {
  const char *device_path = NULL;
  const char *phase_log_path = NULL;
  const char *mark_phase = NULL;
  bool use_trace_marker = false;
  bool dry_run = false;
  int screen_w = DEFAULT_SCREEN_W;
  int screen_h = DEFAULT_SCREEN_H;

  for (int i = 1; i < argc; ++i) {
    if (strcmp(argv[i], "--device") == 0 && i + 1 < argc) {
      device_path = argv[++i];
    } else if (strcmp(argv[i], "--screen") == 0 && i + 1 < argc) {
      if (!parse_screen_arg(argv[++i], &screen_w, &screen_h)) {
        fprintf(stderr, "Invalid --screen value: %s (expected WxH)\n",
                argv[i]);
        return 2;
      }
    } else if (strcmp(argv[i], "--phase-log") == 0 && i + 1 < argc) {
      phase_log_path = argv[++i];
    } else if (strcmp(argv[i], "--trace-marker") == 0) {
      use_trace_marker = true;
    } else if (strcmp(argv[i], "--mark") == 0 && i + 1 < argc) {
      mark_phase = argv[++i];
    } else if (strcmp(argv[i], "--dry-run") == 0) {
      dry_run = true;
    } else {
      fprintf(stderr,
              "Usage: %s [--device PATH] [--screen WxH] [--phase-log PATH] "
              "[--trace-marker] [--mark PHASE] [--dry-run]\n",
              argv[0]);
      return 2;
    }
  }

  Injector inj;
  memset(&inj, 0, sizeof(inj));
  inj.fd = -1;
  inj.marker_fd = -1;
  inj.screen_w = screen_w;
  inj.screen_h = screen_h;
  inj.x_min = 0;
  inj.x_max = screen_w * DEFAULT_AXIS_SCALE;
  inj.y_min = 0;
  inj.y_max = screen_h * DEFAULT_AXIS_SCALE;
  inj.next_tid = 1;
  inj.dry_run = dry_run;
  inj.pid = getpid();

  if (phase_log_path) {
    inj.phase_log = fopen(phase_log_path, "a");
    if (!inj.phase_log) {
      perror("fopen --phase-log");
      return 1;
    }
  }
  if (use_trace_marker) {
    inj.marker_fd = open_trace_marker_best_effort();
  }

  int rc = 0;
  if (mark_phase) {
    rc = log_phase(&inj, mark_phase, true) == 0 ? 0 : 1;
    goto cleanup;
  }

  if (install_signals() != 0) {
    perror("sigaction");
    rc = 1;
    goto cleanup;
  }

  if (!dry_run) {
    if (!device_path) {
      fprintf(stderr, "--device is required unless --dry-run or --mark\n");
      rc = 2;
      goto cleanup;
    }
    inj.fd = open(device_path, O_WRONLY | O_CLOEXEC);
    if (inj.fd < 0) {
      perror("open --device");
      rc = 1;
      goto cleanup;
    }
    struct input_absinfo ax;
    struct input_absinfo ay;
    memset(&ax, 0, sizeof(ax));
    memset(&ay, 0, sizeof(ay));
    if (ioctl(inj.fd, EVIOCGABS(ABS_MT_POSITION_X), &ax) != 0 ||
        ax.maximum <= ax.minimum) {
      fprintf(stderr, "EVIOCGABS(ABS_MT_POSITION_X) failed on %s\n",
              device_path);
      rc = 1;
      goto cleanup;
    }
    if (ioctl(inj.fd, EVIOCGABS(ABS_MT_POSITION_Y), &ay) != 0 ||
        ay.maximum <= ay.minimum) {
      fprintf(stderr, "EVIOCGABS(ABS_MT_POSITION_Y) failed on %s\n",
              device_path);
      rc = 1;
      goto cleanup;
    }
    inj.x_min = ax.minimum;
    inj.x_max = ax.maximum;
    inj.y_min = ay.minimum;
    inj.y_max = ay.maximum;
    g_fd = inj.fd;
  }

  char line[LINE_BUF_CAP];
  int lineno = 0;
  while (!g_stop && fgets(line, sizeof(line), stdin) != NULL) {
    ++lineno;
    size_t len = strlen(line);
    if (len == sizeof(line) - 1 && line[len - 1] != '\n') {
      fprintf(stderr, "line %d: command exceeds %d bytes\n", lineno,
              LINE_BUF_CAP - 1);
      rc = 1;
      break;
    }
    if (exec_command(&inj, line, lineno) != 0) {
      rc = g_stop ? 130 : 1;
      break;
    }
  }
  if (g_stop && rc == 0) {
    rc = 130;
  }

cleanup:
  release_all_slots(&inj);
  g_fd = -1;
  close_trace_marker_slice(&inj);
  if (inj.marker_fd >= 0) {
    close(inj.marker_fd);
  }
  if (inj.fd >= 0) {
    close(inj.fd);
  }
  if (inj.phase_log) {
    fclose(inj.phase_log);
  }
  return rc;
}
