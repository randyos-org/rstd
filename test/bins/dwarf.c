// A console program for the DWARF tests: rstd's build compiles it for
// x86_64-windows-gnu with DWARF 4 and DWARF 5, plain and optimized, and never
// runs it. `mark:` comments name lines the tests find.
#include <stdio.h>
#include <stdarg.h>

struct node {
  struct node *next;
  int value;
  double weight;
};

struct flags {
  unsigned low : 3;
  unsigned mid : 7;
  int top : 5;
  unsigned char tail;
};

struct span {
  long long first;
  int count;
};

union number {
  int i;
  float f;
  struct { short lo, hi; };
};

enum shade { shade_none, shade_dark = 5, shade_light, shade_minus = -2 };

typedef struct node node_t;
typedef int (*binary_fn)(int, int);
struct hidden;

int dw_counter = 7;
static short dw_grid[3][4];
_Thread_local int dw_first_tls = 1;
_Thread_local int dw_tls = 3;
struct hidden *dw_hidden;
const volatile long long dw_big = -5;

static inline __attribute__((always_inline)) int dw_twice(int v) {
  int doubled = v * 2; // mark: twice_body
  return doubled;
}

static inline __attribute__((always_inline)) int dw_nested(int w) {
  return dw_twice(w) + 1; // mark: nested_body
}

__attribute__((noinline)) int dw_add(int a, int b) {
  int sum = a + b; // mark: add_sum
  return sum; // mark: add_return
}

__attribute__((noinline)) double dw_scale(node_t *n, double k) {
  double s = n->weight * k; // mark: scale_body
  return s;
}

__attribute__((noinline)) int dw_sum(int count, ...) {
  va_list args;
  va_start(args, count);
  int total = 0;
  for (int i = 0; i < count; i++) {
    int step = va_arg(args, int); // mark: sum_step
    total += step;
  }
  va_end(args);
  return total; // mark: sum_return
}

// optimized, `s` is in two registers
__attribute__((noinline)) int dw_split(long long first, int count) {
  struct span s = { first, count };
  for (int i = 0; i < count; i++) {
    s.first += dw_counter;
    s.count ^= (int)s.first;
  }
  dw_counter = s.count; // mark: split_done
  return (int)s.first + s.count;
}

int main(int argc, char **argv) {
  static int calls = 2;
  node_t last = { 0, 2, 0.5 }; // mark: main_last
  node_t first = { &last, argc, 1.5 };
  struct flags bits = { 1, 2, -3, 4 };
  union number n;
  n.i = argc;
  enum shade c = shade_light;
  binary_fn fn = dw_add;
  dw_counter = fn(first.value, last.value); // mark: main_add
  dw_tls += dw_nested(dw_counter); // mark: main_nested
  dw_grid[1][2] = (short)dw_sum(3, 1, 2, dw_counter);
  calls += bits.mid + dw_split(argc, 2);
  printf("%d %f %d %d %d\n", dw_counter, dw_scale(first.next, 2.0), n.i, (int)c, (int)dw_grid[1][2]);
  printf("%d %d %p %d\n", dw_first_tls, calls, (void *)dw_hidden, (int)dw_big);
  (void)argv;
  return 0; // mark: main_return
}
