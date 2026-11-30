#if __cplusplus >= 202002L

// consteval
consteval int square(int x) {
    return x * x;
}

// constinit
constinit int startup_value = 42;

// comparison operators on a struct
struct Value {
    int n;
    bool operator<(const Value& o) const { return n < o.n; }
    bool operator==(const Value& o) const { return n == o.n; }
    bool operator!=(const Value& o) const { return n != o.n; }
    bool operator>(const Value& o) const { return n > o.n; }
};

// abbreviated function template (auto param)
void generic_print(auto x) {
    int y = x;
}

#endif
