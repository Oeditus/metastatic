namespace math {
    int square(int x) {
        return x * x;
    }

    int cube(int x) {
        return x * x * x;
    }
}

enum Color {
    Red,
    Green,
    Blue
};

struct IntArray {
    int data[100];
    int size;

    void push(int val) { data[size++] = val; }
    int get(int i) { return data[i]; }
};
