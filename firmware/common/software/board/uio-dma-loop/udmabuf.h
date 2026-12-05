struct udmabuf {
    char           name[128];
    char           sys_class_path[1024];
    int            file;
    unsigned char* buf;
    unsigned int   buf_size;
    unsigned long  phys_addr;
    unsigned long  debug_vma;
    unsigned long  sync_mode;
    int            cache_on;
};

int udmabuf_open(struct udmabuf* udmabuf, const char* name, int cache_on);
int udmabuf_close(struct udmabuf* udmabuf);
int udmabuf_sync_area(struct udmabuf* udmabuf, unsigned int offset, unsigned int size, int direction);
int udmabuf_sync_for_device(struct udmabuf* udmabuf);
int udmabuf_sync_for_cpu(struct udmabuf* udmabuf);
