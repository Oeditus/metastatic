#if __cplusplus >= 202302L

// static operator()
struct Doubler {
    static int operator()(int x) {
        return x * 2;
    }
};

// multidimensional subscript operator
struct Matrix {
    int data[4];
    int operator[](int r, int c) {
        return data[r * 2 + c];
    }
};

// deducing this
struct Builder {
    int value;
    void set(this Builder& self, int v) {
        self.value = v;
    }
};

#endif
