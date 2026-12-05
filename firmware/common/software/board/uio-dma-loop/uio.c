#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <dirent.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>

#include "uio.h"

int uio_open(char* name)
{
    DIR*   dp;
    char   temp_buf[1024];
    dp = opendir("/sys/class/uio/");
    if (dp != NULL) {
        struct dirent* entry;
        do {
            entry = readdir(dp);
            if (entry != NULL) {
                FILE*   fd;
                sprintf(temp_buf, "/sys/class/uio/%s/name", entry->d_name);
                // printf("scan %s\n", temp_buf);
                if ((fd = fopen(temp_buf, "r")) != NULL) {
                    int     found = 0;
                    int     i;
                    if (fgets(temp_buf, sizeof(temp_buf), fd) != NULL) {
                        // printf("read => %s\n", temp_buf);
                        for(i = 0; i < sizeof(temp_buf); i++) {
                            if ((name[i] == '\0') && ((temp_buf[i] == '\0' || temp_buf[i] == '\n'))) {
                                found = 1;
                                break;
                            }
                            if (name[i] != temp_buf[i]) 
                                break;
                        }
                    }
                    fclose(fd);
                    if (found == 1) {
                        sprintf(temp_buf, "/dev/%s", entry->d_name);
                        // printf("found %s in %s\n", name, temp_buf);
                        return open(temp_buf, O_RDWR);
                    }
                }
            }
        } while(entry != NULL);
    }
    return -1;
}

void uio_unmask_interrupt(int fd)
{
    uint32_t unmask = 1;
    ssize_t rv = write(fd, &unmask, sizeof(unmask));
    if (rv != (ssize_t)sizeof(unmask))
    {
        perror("uio_unmask_interrupt()");
    }
}

uint32_t uio_get_irq_count(int fd)
{
	uint32_t i;
	ssize_t res = read(fd, &i, sizeof(i));
	if (res <= 0)
	{
            perror("uio_get_irq_count()");
            return 0;
	}
	return i;
}

int uio_wait_interrupt(int fd, int timeout_ms)
{
    // wait for the interrupt
    struct pollfd pfd = {.fd = fd, .events = POLLIN, .revents = POLLERR};
    int rv = poll(&pfd, 1, timeout_ms);
    
    // clear the interrupt
    if (rv >= 1)
    {
        uint32_t info;
        ssize_t nb = read(fd, &info, sizeof(info));
        if (nb == sizeof(info)) 
        {
            return (int) nb;
        }
        printf("No interrupt yet \n");
        return -1;
    }
    else if (rv == 0)
    {
        // this indicates a timeout, will be caught by device busy flag
        // printf("IRQ: Timeout \n");
        return -1;
    }
    else
    {
        perror("uio_wait_interrupt()");
        return -1;
    }

    return 0;
}
