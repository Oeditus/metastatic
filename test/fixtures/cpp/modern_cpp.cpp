constexpr int square(int x) {
    return x * x;
}

constexpr double pi = 3.14159265358979;

auto add(int a, int b) {
    return a + b;
}

void structured_bindings() {
    int arr[2] = {10, 20};
    constexpr int arr2[] = {10, 20};
    auto [x, y] = arr;
}

void init_statements() {
    if (int x = square(3); x > 5) {
        x += 1;
    }
}

enum class Direction : char {
    North,
    South,
    East,
    West
};

void scoped_enum() {
    Direction d = Direction::North;
}

void nullptr_usage() {
    int* p = nullptr;
    if (p == nullptr) {
        int x = 0;
    }
}
