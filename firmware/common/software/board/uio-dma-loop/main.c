/**
 * Proof of concept offloaded memcopy using AXI Direct Memory Access v7.1

 insmod u-dma-buf.ko udmabuf0=33554432 udmabuf1=33554432 # 32 MByte
 insmod u-dma-buf.ko udmabuf0=1048576 udmabuf1=1048576   #  1 MByte
 insmod u-dma-buf.ko udmabuf0=65536 udmabuf1=65536       # 64 kByte
*/

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdbool.h>
#include <dirent.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <termios.h>
#include <sys/mman.h>


#include "axi-dma-driver.h"
#include "udmabuf.h"
#include "uio.h"

void memdump(void *virtual_address, int byte_count) 
{
    char *p = virtual_address;
    int offset;
    printf("\n");
    for (offset = 0; offset < byte_count; offset++) 
    {
        if ((offset < 32) || (offset >= (byte_count-32)))
        {
            printf("%02x", p[offset]);
            if ((offset+1) % 4 == 0) { printf(" "); }
            if ((offset+1) % 16 == 0) { printf("\n"); }
        }
    }
    printf("\n");
}

void generate_pattern(void *p_Buf, uint32_t p_ByteLen)
{
    uint32_t *buf;
    buf = p_Buf;                 /* No pointer arithmetic on "void *" */

    uint32_t i;
    for (i=0; i<p_ByteLen/4; i++)
    {
        buf[i] = i;
    }
}

int check_pattern(void *p_Buf, uint32_t p_ByteLen)
{
    uint32_t *buf;
    buf = p_Buf;                 /* No pointer arithmetic on "void *" */

    uint32_t i;
    uint32_t errors = 0;
    for (i=0; i<p_ByteLen/4; i++)
    {
        if (buf[i] != i)
        {
            errors++;
        }
    }
    return (int) errors;
}


/*
  Main
*/

int main()
{
    int            uio_fd;
    struct udmabuf src_buf;
    struct udmabuf dst_buf;
    uint32_t*      virtual_address_dma;
    uint32_t*      virtual_source_address;
    uint32_t*      virtual_destination_address;
    uint32_t       test_size = 32 * 1024 * 1024 - 1;
    int            buf_cache_on = 1;

    /* open DMA */
    if ((uio_fd = uio_open("xpulse-dma")) == -1) {
        printf("Can not open xpulse-dma uio\n");
        exit(1);
    }
    virtual_address_dma = (uint32_t*)mmap(NULL, 65535, PROT_READ|PROT_WRITE, MAP_SHARED, uio_fd, 0);


    /* open udmabuf */
    if (udmabuf_open(&src_buf, "udmabuf0", buf_cache_on) == -1) {
        printf("Can not open /dev/udmabuf0\n");
        exit(1);
    }
    virtual_source_address = (uint32_t*)src_buf.buf;
    udmabuf_sync_area(&src_buf, 0, test_size, 1);
    
    /* open udmabuf */
    if (udmabuf_open(&dst_buf, "udmabuf1", buf_cache_on) == -1) {
        printf("Can not open /dev/udmabuf1\n");
        exit(1);
    }
    virtual_destination_address = (uint32_t*)dst_buf.buf;
    udmabuf_sync_area(&dst_buf, 0, test_size, 2);


    {
        /* fill src buffer with data (fill 32 bit data)*/
        generate_pattern(virtual_source_address, test_size);
#if 0
        /* dump the buffers */
        printf("Source memory block:      "); memdump(virtual_source_address, test_size);
        printf("Destination memory block: "); memdump(virtual_destination_address, test_size);
#endif
    }




    uint32_t iteration = 10;

    printf("--------------------------------------------------------------\n");
    printf("Make %d iterations\n", iteration);

    while (iteration > 0)
    {
        printf("--------------------------------------------------------------\n");        
        printf("### Iteration    : %d start\n", iteration);


        /* Clear destination block */
        memset(virtual_destination_address, 0, test_size);

        /* invalidate cache */
        if (buf_cache_on == 1) 
        {
            udmabuf_sync_for_device(&src_buf);
            udmabuf_sync_for_device(&dst_buf);
        }


        /* to check the IRQ we neet to unmask them */
        uio_unmask_interrupt(uio_fd);


        /* Reseting and halting DMA */
        dma_init(virtual_address_dma);

        dma_s2mm_setup(virtual_address_dma, &dst_buf);
        dma_mm2s_setup(virtual_address_dma, &src_buf);

        /* Start DMA */
        dma_s2mm_start(virtual_address_dma, test_size);
        dma_mm2s_start(virtual_address_dma, test_size);


        int dma_irq_flag;
        uint32_t timeout_cnt = 0;
        uint32_t timeout_ms = 1;


        dma_irq_flag = uio_wait_interrupt(uio_fd, timeout_ms);

        while (dma_irq_flag < 1)
        {
            if ((dma_irq_flag = uio_wait_interrupt(uio_fd, timeout_ms)) == -1)
            {
                timeout_cnt++;
            }
            else
            {
                if (dma_irq_flag > 0) 
                {
                    printf("IRQ: We have interrupt with timeout [%d ms]\n", timeout_cnt * timeout_ms);
                    /* we done with transfer */
                    printf("### Iteration    : %d done\n", iteration);
                    iteration = iteration - 1;

                }
            }

            if ((timeout_cnt % 10) == 0)
            {
                printf(".");
                //dma_mm2s_status(virtual_address_dma);
            }

        }

        /* do we realy have an DMA interrupt */
        // dma_s2mm_status(virtual_address_dma);
        // dma_mm2s_status(virtual_address_dma);

        /* udmabuf (update cache for CPU) */
        /* invalidate cache */
        if (buf_cache_on == 1) {
            udmabuf_sync_for_cpu(&src_buf);
            udmabuf_sync_for_cpu(&dst_buf);
        }

        printf("### Errors found : %d \n", check_pattern(virtual_destination_address, test_size));
        // printf("Destination memory block: "); memdump(virtual_destination_address, test_size);

    }

    /* we accualy can't read IRQs because read function waits for IRQ (forever) */
    // printf("!!! IRQ count: %d\n", uio_get_irq_count(uio_fd));

    /* clean up buffers */
    udmabuf_close(&src_buf);
    udmabuf_close(&dst_buf);

    /* close DMA */
    close(uio_fd);
}
