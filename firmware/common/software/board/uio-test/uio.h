#include <cstdint>
#include <cstddef>
#include <atomic>

class UIO
{
private:
        int _fd;

public:
        explicit UIO(const char *fn);
        ~UIO();
        void unmask_interrupt();
        void wait_interrupt(int timeout_ms);
        uint32_t get_irq_count() const;
        friend class UIO_mmap;
};


class UIO_mmap
{
private:
        size_t _size;
        void *_ptr;

public:
        UIO_mmap(const UIO &u, int index, size_t size);
        ~UIO_mmap();
        size_t size() const { return _size; }
        void *get_ptr() const { return _ptr; }
};


template <typename T, int index>
class Regs
{
private:
        UIO_mmap _mmap_regs;

public:
        Regs(UIO const& uio)
        	: _mmap_regs(uio, index, sizeof(T))
        {
        }

        T *mem = reinterpret_cast<T *>(_mmap_regs.get_ptr());
};

