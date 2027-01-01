// A console program for the debug-format tests: rstd's build compiles it for
// x86_64-windows and never runs it. `mark:` comments name lines the tests find.
#include <stdio.h>

struct point {
  int x;
  int y;
  double weight;
};

union number {
  int i;
  float f;
};

enum color { color_red, color_green = 5, color_blue };

int prog_counter = 7;
_Thread_local int prog_tls_value = 3;
static const char prog_name[] = "prog";

static inline __attribute__((always_inline)) int prog_twice(int v) {
  return v * 2; // mark: twice_body
}

__attribute__((noinline)) int prog_add(int a, int b) {
  int sum = a + b; // mark: add_sum
  return sum; // mark: add_return
}

__attribute__((noinline)) double prog_scale(struct point *p, double k) {
  double s = p->weight * k; // mark: scale_body
  return s;
}

int main(int argc, char **argv) {
  struct point p = { 1, 2, 0.5 }; // mark: main_point
  union number n;
  n.i = argc;
  enum color c = color_blue;
  prog_counter = prog_add(p.x, p.y); // mark: main_add
  prog_tls_value += prog_twice(prog_counter); // mark: main_twice
  printf("%s %d %f %d %d\n", prog_name, prog_counter, prog_scale(&p, 2.0), n.i, (int)c);
  (void)argv;
  return 0; // mark: main_return
}
