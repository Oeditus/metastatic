#include <initializer_list>

class Point {
public:
    double x;
    double y;

    Point(double x, double y) : x(x), y(y) {}

    Point(Point&& p) : x(p.x), y(p.y) {}

    Point(std::initializer_list<double> list) : x(*list.begin()), y(*(list.begin() + 1)) {}

    double distance() {
        return x * x + y * y;
    }
protected:
    int k;
public:
    int get_k() const { return k; }

private:
    int z;
};

struct Rectangle {
    double width;
    double height;

    double area() {
        return width * height;
    }
};
