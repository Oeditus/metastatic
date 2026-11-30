template<typename T>
T max_val(T a, T b) {
    return (a > b) ? a : b;
}

template<typename T>
class Stack {
    T data[100];
    int top;
public:
    Stack() : top(-1) {}
    void push(T val) { data[++top] = val; }
    T pop() { return data[top--]; }
    bool empty() const { return top < 0; }

    template<typename U>
    void push_converted(U val) { data[++top] = static_cast<T>(val); }
};

template<typename T>
class Stack<T*> {
    T* data[100];
    int top;
public:
    Stack() : top(-1) {}
    void push(T* val) { data[++top] = val; }
    T* pop() { return data[top--]; }
    bool empty() const { return top < 0; }
    T& deref_top() { return *data[top]; }
};
