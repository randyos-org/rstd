// A C++ program for the DWARF tests, built like dwarf.c and never run. It
// uses no C++ library.
extern "C" int printf(const char *, ...);

namespace geo {
namespace inner {
struct Point {
  int x, y;
  static int made;
  int sum() const;
  static Point origin();
  enum class Side { left, right };
  Side side;
};
} // namespace inner

class Shape {
public:
  virtual int area() const { return 0; }
  int id = 3;
};

struct Tag {
  char tag;
};

class Box : public Shape, public Tag {
public:
  explicit Box(int w) : width(w) {}
  int area() const override { return width * width; }
  int width;
};

int inner::Point::made = 0;

int inner::Point::sum() const {
  int total = x + y; // mark: point_sum
  return total;
}

inner::Point inner::Point::origin() { return {0, 0, Side::left}; }

int counter = 4;
} // namespace geo

template <typename T> static T larger(const T &a, T &&b) { return a > b ? a : b; }

int main() {
  struct Local {
    bool on;
    wchar_t c;
  } local = {true, L'x'};
  geo::inner::Point p = geo::inner::Point::origin();
  p.x = 5;
  geo::Box box(7);
  const geo::Shape &shape = box;
  int geo::inner::Point::*member = &geo::inner::Point::y;
  p.*member = larger(p.x, 9);
  int (geo::inner::Point::*method)() const = &geo::inner::Point::sum;
  geo::counter += (p.*method)() + shape.area(); // mark: main_cpp
  printf("%d %d %d\n", geo::counter, (int)local.on, box.tag);
  return 0;
}
