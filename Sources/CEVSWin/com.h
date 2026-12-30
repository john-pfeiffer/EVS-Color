// The least a COM pointer needs: it lets go of what it holds.
#ifndef EVS_COM_H
#define EVS_COM_H

template <typename T>
class Com {
public:
    Com() = default;
    Com(const Com &) = delete;
    Com &operator=(const Com &) = delete;
    ~Com() { reset(nullptr); }

    T *get() const { return pointer; }
    T *operator->() const { return pointer; }
    explicit operator bool() const { return pointer != nullptr; }

    // For a function that fills the pointer in: what was held is let go first.
    T **put() {
        reset(nullptr);
        return &pointer;
    }

    void reset(T *other) {
        if (pointer) {
            pointer->Release();
        }
        pointer = other;
    }

    T *detach() {
        T *held = pointer;
        pointer = nullptr;
        return held;
    }

private:
    T *pointer = nullptr;
};

#endif
