#include <stdio.h>
#include <dirent.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>

#include "udmabuf.h"


int udmabuf_open(struct udmabuf* udmabuf, const char* name, int cache_on)
{
    char*          sys_class_path_list[] = {"/sys/class/u-dma-buf", "/sys/class/udmabuf"};
    char           file_name[1024];
    int            fd;
    unsigned char  attr[1024];

    strcpy(udmabuf->name, name);
    udmabuf->file = -1;
    udmabuf->cache_on = cache_on;

    {
        int i;
        int found = 0;
        for (i = 0; i < sizeof(sys_class_path_list); i++) {
            DIR*   dp;
            sprintf(file_name, "%s/%s", sys_class_path_list[i], name);
            dp = opendir(file_name);
            if (dp != NULL) {
                strncpy(udmabuf->sys_class_path, file_name, 1024);
                found = 1;
                break;
            }
        }
        if (found == 0) {
            printf("Can not found sys class\n");
            return (-1);
        }
    }

    sprintf(file_name, "%s/phys_addr", udmabuf->sys_class_path);
    if ((fd  = open(file_name, O_RDONLY)) == -1) {
        printf("Can not open %s\n", file_name);
        return (-1);
    }
    (void) !read(fd, (void*)attr, 1024);
    sscanf(attr, "%lx", &udmabuf->phys_addr);
    close(fd);

    sprintf(file_name, "%s/size", udmabuf->sys_class_path);
    if ((fd  = open(file_name, O_RDONLY)) == -1) {
        printf("Can not open %s\n", file_name);
        return (-1);
    }
    (void) !read(fd, (void*)attr, 1024);
    sscanf(attr, "%d", &udmabuf->buf_size);
    close(fd);

    sprintf(file_name, "/dev/%s", name);
    if ((udmabuf->file = open(file_name, O_RDWR | ((cache_on == 0)? O_SYNC : 0))) == -1) {
        printf("Can not open %s\n", file_name);
        return (-1);
    }

    udmabuf->buf = mmap(NULL, udmabuf->buf_size, PROT_READ|PROT_WRITE, MAP_SHARED, udmabuf->file, 0);
    udmabuf->debug_vma = 0;
    udmabuf->sync_mode = 1;

    printf("udmabuf size : %d \n", udmabuf->buf_size);

    return 0;
}

int udmabuf_close(struct udmabuf* udmabuf)
{
    if (udmabuf->file < 0) 
        return -1;

    close(udmabuf->file);
    udmabuf->file = -1;
    return 0;
}

int udmabuf_sync_area(struct udmabuf* udmabuf, unsigned int offset, unsigned int size, int direction)
{
    char           file_name[1024];
    int            fd;
    unsigned char  attr[1024];

    sprintf(file_name, "%s/sync_offset", udmabuf->sys_class_path);
    if ((fd  = open(file_name, O_RDWR)) == -1) {
        printf("Can not open %s\n", file_name);
        return (-1);
    }
    sprintf(attr, "%d", offset);
    (void) !write(fd, (void*)attr, strlen(attr));
    close(fd);
    sprintf(file_name, "%s/sync_size", udmabuf->sys_class_path);
    if ((fd  = open(file_name, O_RDWR)) == -1) {
        printf("Can not open %s\n", file_name);
        return (-1);
    }
    sprintf(attr, "%d", size);
    (void) !write(fd, (void*)attr, strlen(attr));
    close(fd);
    sprintf(file_name, "%s/sync_direction", udmabuf->sys_class_path);
    if ((fd  = open(file_name, O_RDWR)) == -1) {
        printf("Can not open %s\n", file_name);
        return (-1);
    }
    sprintf(attr, "%d", direction);
    (void) !write(fd, (void*)attr, strlen(attr));
    close(fd);
    return 0;
}

int udmabuf_sync_for_device(struct udmabuf* udmabuf)
{
    char           file_name[1024];
    int            fd;
    unsigned char  attr[1024];

    sprintf(file_name, "%s/sync_for_device", udmabuf->sys_class_path);
    if ((fd  = open(file_name, O_RDWR)) == -1) {
        printf("Can not open %s\n", file_name);
        return (-1);
    }
    sprintf(attr, "%d", 1);
    (void) !write(fd, (void*)attr, strlen(attr));
    close(fd);
    return 0;
}

int udmabuf_sync_for_cpu(struct udmabuf* udmabuf)
{
    char           file_name[1024];
    int            fd;
    unsigned char  attr[1024];

    sprintf(file_name, "%s/sync_for_cpu", udmabuf->sys_class_path);
    if ((fd  = open(file_name, O_RDWR)) == -1) {
        printf("Can not open %s\n", file_name);
        return (-1);
    }
    sprintf(attr, "%d", 1);
    (void) !write(fd, (void*)attr, strlen(attr));
    close(fd);
    return 0;
}
