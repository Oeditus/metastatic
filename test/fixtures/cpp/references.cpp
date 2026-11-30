void increment(int& x) {
    x++;
}

int& max_ref(int& a, int& b) {
    int& c = a;
    int& d = b;
    return (c > d) ? c : d;
}
