#if __cplusplus >= 201703L

// if constexpr
template<typename T>
int type_size() {
    if constexpr (sizeof(T) > 4) {
        return 8;
    } else {
        return 4;
    }
}

// nested namespace
namespace outer::inner {
    int value = 42;
}

// inline variable
inline int global_counter = 0;

// [[maybe_unused]]
void unused_params([[maybe_unused]] int x) {
    int y = 10;
}

// CTAD
template<typename T>
struct Wrapper {
    T value;
    Wrapper(T v) : value(v) {}
};

// static_assert without message
static_assert(sizeof(int) >= 4);

// trailing return type
auto add(int a, int b) -> int {
    return a + b;
}

// decltype
int global_x = 1;
decltype(global_x) global_y = 2;

// rvalue reference parameter
void consume(int&& x) {
    int y = x;
}

// forwarding reference
template<typename T>
void relay(T&& arg) {
    int x = arg;
}

#endif
