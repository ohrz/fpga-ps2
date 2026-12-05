
int uio_open(char* name);
void uio_unmask_interrupt(int fd);
uint32_t uio_get_irq_count(int fd);
int uio_wait_interrupt(int fd, int timeout_ms);
