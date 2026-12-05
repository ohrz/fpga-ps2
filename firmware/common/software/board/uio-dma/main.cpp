#include <iostream>
#include <cstdint>
#include <atomic>
#include <unistd.h>
#include <array>
#include <memory>
#include "uio.h"

#include <stdio.h>
#include <stdlib.h>
#include <dirent.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <termios.h>
#include <sys/mman.h>

#include        <stdio.h>
#include        <fcntl.h>
#include        <string.h>
#include        <time.h>
#include        <sys/types.h>
#include        <sys/mman.h>
#include        <sys/utsname.h>
#include        <time.h>

// AXI DMA: S2MM_DMASR register bits
#define IOC_IRQ_SHIFT       12
#define DLY_IRQ_SHIFT       13
#define ERR_IRQ_SHIFT       14
#define IOC_IRQ_MASK        (1<<IOC_IRQ_SHIFT)
#define DLY_IRQ_MASK        (1<<DLY_IRQ_SHIFT)
#define ERR_IRQ_MASK        (1<<ERR_IRQ_SHIFT)

struct DMAregs
{
    uint32_t src_start;
    uint32_t src_status;
    uint32_t reserved_0x08;
    uint32_t reserved_0x0c;
    uint32_t reserved_0x10;
    uint32_t reserved_0x14;
    uint32_t src_addr;
    uint32_t src_addr_msb;
    uint32_t reserved_0x20;
    uint32_t reserved_0x24;
    uint32_t src_len_and_start_mm2s;
    uint32_t reserved_0x2c;

    uint32_t dst_start;
    uint32_t dst_status;
    uint32_t reserved_0x38;
    uint32_t reserved_0x3c;
    uint32_t reserved_0x30;
    uint32_t reserved_0x34;
    uint32_t dst_addr;
    uint32_t dst_addr_msb;
    uint32_t reserved_0x50;
    uint32_t reserved_0x54;
    uint32_t dst_len_and_start_s2mm;
    uint32_t reserved_0x5c;
};


void
DumpBuffer(uint32_t const *p_Buffer, size_t p_Count)
{
    for (size_t i = 0; i < p_Count; i++)
    {
        printf("%x ", p_Buffer[i]);
    }
    printf("\n");
}


void print_diff_time(struct timeval start_time, struct timeval end_time)
{
    struct timeval diff_time;
    if (end_time.tv_usec < start_time.tv_usec) {
        diff_time.tv_sec  = end_time.tv_sec  - start_time.tv_sec  - 1;
        diff_time.tv_usec = end_time.tv_usec - start_time.tv_usec + 1000*1000;
    } else {
        diff_time.tv_sec  = end_time.tv_sec  - start_time.tv_sec ;
        diff_time.tv_usec = end_time.tv_usec - start_time.tv_usec;
    }
    printf("time = %ld.%06ld sec\n", diff_time.tv_sec, diff_time.tv_usec);
}

int check_buf(unsigned char* buf, unsigned int size)
{
    int m = 256;
    int n = 10;
    int i, k;
    int error_count = 0;
    while(--n > 0) {
      for(i = 0; i < size; i = i + m) {
        m = (i+256 < size) ? 256 : (size-i);
        for(k = 0; k < m; k++) {
          buf[i+k] = (k & 0xFF);
        }
        for(k = 0; k < m; k++) {
          if (buf[i+k] != (k & 0xFF)) {
            error_count++;
          }
        }
      }
    }
    return error_count;
}

int clear_buf(unsigned char* buf, unsigned int size)
{
    int n = 100;
    int error_count = 0;
    while(--n > 0) {
      memset((void*)buf, 0xFF, size);
    }
    return error_count;
}

void check_buf_test(unsigned int size, unsigned int sync_mode, int o_sync)
{
    int            fd;
    unsigned char  attr[1024];
    struct timeval start_time, end_time;
    int            error_count;
    unsigned char* buf;

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/sync_mode", O_WRONLY)) != -1) {
      sprintf((char *) attr, "%d", sync_mode);
      write(fd, attr, strlen((char*)attr));
      close(fd);
    }

    printf("sync_mode=%d, O_SYNC=%d, ", sync_mode, (o_sync)?1:0);

    if ((fd  = open("/dev/udmabuf0", O_RDWR | o_sync)) != -1) {
      buf = mmap(NULL, size, PROT_READ|PROT_WRITE, MAP_SHARED, fd, 0);
      //gettimeofday(&start_time, NULL);
      error_count = check_buf(buf, size);
      //gettimeofday(&end_time  , NULL);
      print_diff_time(start_time, end_time);
      close(fd);
    }
}

void clear_buf_test(unsigned int size, unsigned int sync_mode, int o_sync)
{
    int            fd;
    unsigned char  attr[1024];
    struct timeval start_time, end_time;
    int            error_count;
    unsigned char* buf;

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/sync_mode", O_WRONLY)) != -1) {
      sprintf(attr, "%d", sync_mode);
      write(fd, attr, strlen(attr));
      close(fd);
    }

    printf("sync_mode=%d, O_SYNC=%d, ", sync_mode, (o_sync)?1:0);

    if ((fd  = open("/dev/udmabuf0", O_RDWR | o_sync)) != -1) {
      buf = mmap(NULL, size, PROT_READ|PROT_WRITE, MAP_SHARED, fd, 0);
      //gettimeofday(&start_time, NULL);
      error_count = clear_buf(buf, size);
      //gettimeofday(&end_time  , NULL);
      print_diff_time(start_time, end_time);
      close(fd);
    }
}



void
ubuf_init()
{


    int            fd;
    unsigned char  attr[1024];
    unsigned char* buf;
    unsigned int   buf_size;
    unsigned long  phys_addr;
    unsigned long  debug_vma = 0;
    unsigned long  sync_mode = 2;
    int            error_count;
    struct timeval start_time, end_time;

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/phys_addr", O_RDONLY)) != -1) {
    read(fd, attr, 1024);
    sscanf(attr, "%x", &phys_addr);
    close(fd);
    }

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/size"     , O_RDONLY)) != -1) {
    read(fd, attr, 1024);
    sscanf(attr, "%d", &buf_size);
    close(fd);
    }

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/sync_mode", O_WRONLY)) != -1) {
    sprintf(attr, "%d", sync_mode);
    write(fd, attr, strlen(attr));
    close(fd);
    }

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/debug_vma", O_WRONLY)) != -1) {
    sprintf(attr, "%d", debug_vma);
    write(fd, attr, strlen(attr));
    close(fd);
    }

    printf("phys_addr=0x%x\n", phys_addr);
    printf("size=%d\n", buf_size);

    if ((fd  = open("/dev/udmabuf0", O_RDWR)) != -1) {
    long last_pos = lseek(fd, 0, 2);
    if (last_pos == -1) {
        printf("lseek error\n");
        exit(-1);
    }
    close(fd);
    }

    printf("check_buf()\n", buf_size);
    check_buf_test(buf_size, 0, 0);
    check_buf_test(buf_size, 0, O_SYNC);

    printf("clear_buf()\n", buf_size);
    clear_buf_test(buf_size, 0, 0);
    clear_buf_test(buf_size, 0, O_SYNC);
}


void sync_for_cpu()
{
    int fdt;
    unsigned char  attr[1024];
    unsigned long  buf0_sync_for_cpu = 1;
    unsigned long  buf1_sync_for_cpu = 1;

    if ((fdt  = open("/sys/class/u-dma-buf/udmabuf0/sync_for_cpu", O_WRONLY)) != -1) {
        sprintf(attr, "%d", buf0_sync_for_cpu);
        write(fdt, attr, strlen((char *)attr));
        close(fdt);
    }    
    if ((fdt  = open("/sys/class/u-dma-buf/udmabuf1/sync_for_cpu", O_WRONLY)) != -1) {
        sprintf(attr, "%d", buf0_sync_for_cpu);
        write(fdt, attr, strlen((char *)attr));
        close(fdt);
    }    
}

void sync_for_device()
{
    int fdt;
    unsigned char  attr[1024];        
    unsigned long buf0_sync_for_device = 1;
    unsigned long buf1_sync_for_device = 1;
    if ((fdt  = open("/sys/class/u-dma-buf/udmabuf0/sync_for_device", O_WRONLY)) != -1) {
        sprintf(attr, "%d", buf0_sync_for_device);
        write(fdt, attr, strlen((char *)attr));
        close(fdt);
    }
    
    if ((fdt  = open("/sys/class/u-dma-buf/udmabuf1/sync_for_device", O_WRONLY)) != -1) {
        sprintf(attr, "%d", buf1_sync_for_device);
        write(fdt, attr, strlen((char *)attr));
        close(fdt);
    }    
}

int
main()
{
    /*
    insmod u-dma-buf.ko udmabuf0=1048576 udmabuf1=1048576
    insmod u-dma-buf.ko udmabuf0=65536 udmabuf1=65536
    */
    int            fd, fd0, fd1;
    unsigned char  attr[1024];
    unsigned int   buf0_size;
    unsigned int   buf1_size;    

    unsigned long  buf0_phys_addr;
    unsigned long  buf1_phys_addr;


    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/phys_addr", O_RDONLY)) != -1) 
    {
        read(fd, attr, 1024);
        sscanf(attr, "%x", &buf0_phys_addr);
        close(fd);
    } 
    

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf1/phys_addr", O_RDONLY)) != -1) 
    {
        read(fd, attr, 1024);
        sscanf(attr, "%x", &buf1_phys_addr);
        close(fd);
    } 
        

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/size"     , O_RDONLY)) != -1) 
    {
        read(fd, attr, 1024);
        sscanf(attr, "%d", &buf0_size);
        close(fd);
    }
    if ((fd  = open("/sys/class/u-dma-buf/udmabuf1/size"     , O_RDONLY)) != -1) 
    {
        read(fd, attr, 1024);
        sscanf(attr, "%d", &buf1_size);
        close(fd);
    }

    if ((fd  = open("/dev/udmabuf0", O_RDWR)) != -1) 
    {
        long last_pos = lseek(fd, 0, 2);
        if (last_pos == -1) 
        {
            printf("lseek error\n");
            exit(-1);
        }
        close(fd);
    }
    if ((fd  = open("/dev/udmabuf1", O_RDWR)) != -1) 
    {
        long last_pos = lseek(fd, 0, 2);
        if (last_pos == -1) 
        {
            printf("lseek error\n");
            exit(-1);
        }
        close(fd);
    }

    printf("UBUF0: phys_addr  0x%x \n", buf0_phys_addr);
    printf("UBUF0: buf_size   0x%x \n", buf0_size);
    printf("UBUF1: phys_addr  0x%x \n", buf1_phys_addr);
    printf("UBUF1: buf_size   0x%x \n", buf1_size);

    uint32_t* src_buffer;
    uint32_t* dst_buffer;

    unsigned int buf0_sync_mode, buf1_sync_mode;
    int o_sync;
    /*
    #define SYNC_MODE_INVALID       (0x00)
    #define SYNC_MODE_NONCACHED     (0x01)
    #define SYNC_MODE_WRITECOMBINE  (0x02)
    #define SYNC_MODE_DMACOHERENT   (0x03)
    #define SYNC_MODE_MASK          (0x03)
    #define SYNC_MODE_MIN           (0x01)
    #define SYNC_MODE_MAX           (0x03)
    #define SYNC_ALWAYS             (0x04)
    */


    buf0_sync_mode = 3;
    buf1_sync_mode = 2;

    unsigned long  buf0_sync_direction = 1;
    unsigned long  buf1_sync_direction = 2;

    unsigned long  buf0_sync_for_device = 1;
    unsigned long  buf1_sync_for_device = 1;

    o_sync = 0;

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/sync_mode", O_WRONLY)) != -1) {
      sprintf((char *) attr, "%d", buf0_sync_mode);
      write(fd, attr, strlen((char*)attr));
      close(fd);
    }


    if ((fd  = open("/sys/class/u-dma-buf/udmabuf1/sync_mode", O_WRONLY)) != -1) {
      sprintf((char *) attr, "%d", buf1_sync_mode);
      write(fd, attr, strlen((char*)attr));
      close(fd);
    }    
    

    
    
    if ((fd  = open("/sys/class/u-dma-buf/udmabuf0/sync_direction", O_WRONLY)) != -1) {
        sprintf(attr, "%d", buf0_sync_direction);
        write(fd, attr, strlen((char *)attr));
        close(fd);
    }

    if ((fd  = open("/sys/class/u-dma-buf/udmabuf1/sync_direction", O_WRONLY)) != -1) {
            sprintf(attr, "%d", buf1_sync_direction);
            write(fd, attr, strlen((char *)attr));
            close(fd);
    }




    if ((fd0  = open("/dev/udmabuf0", O_RDWR | o_sync)) == -1) 
    {
        printf("Error open(/dev/udmabuf0 \n");
    }
    else
    {
        src_buffer = (uint32_t *) mmap(NULL, 65535, PROT_READ | PROT_WRITE , MAP_SHARED, fd0, 0);
    }

    if ((fd1 = open("/dev/udmabuf1", O_RDWR | o_sync)) == -1) 
    {
        printf("Error open(/dev/udmabuf1 \n");
    }
    else
    {
        dst_buffer = (uint32_t *) mmap(NULL, 65535, PROT_READ | PROT_WRITE , MAP_SHARED, fd1, 0);
    }


    printf("BUF0: sync_mode=%d, O_SYNC=%d \n", buf0_sync_mode, (o_sync)?1:0);
    printf("BUF1: sync_mode=%d, O_SYNC=%d \n", buf1_sync_mode, (o_sync)?1:0);


    uint32_t phy_src = buf0_phys_addr;
    uint32_t phy_dst = buf1_phys_addr;


#if 0
    int dh = open("/dev/mem", O_RDWR | O_SYNC); // Open /dev/mem which represents the whole physical memory
    uint32_t phy_src = 0x00010000;
    uint32_t phy_dst = 0x00020000;

    uint32_t* src_buffer = (uint32_t *) mmap(NULL, 65535, PROT_READ | PROT_WRITE, MAP_SHARED, dh, phy_src); // Memory map source address
    uint32_t* dst_buffer = (uint32_t *) mmap(NULL, 65535, PROT_READ | PROT_WRITE, MAP_SHARED, dh, phy_dst); // Memory map destination address
#endif

    // initizalize source buffer
    for (int i = 0; i < 31; i++)
    {
        src_buffer[i] = i;
    }

    // initialize destination buffer
    for (int i = 0; i < 31; i++)
    {
        dst_buffer[i] = 0xDEADBEEF;
    }
    

    try
    {

        UIO uio("/dev/uio4");

        Regs<DMAregs, 0> regs(uio);

        printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
        printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
        printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);

        std::cout << "Resetting DMA\n";
        regs.mem->src_start = 0x00000004;
        regs.mem->dst_start = 0x00000004;

        printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
        printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
        printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);

        /*
        std::cout << "Halting DMA\n";
        regs.mem->src_start = 0x00001000;
        regs.mem->dst_start = 0x00001000;
        printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
        printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
        printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);
        */
        
        std::cout << "Start DMA & enable both interrups\n";
        regs.mem->src_start = 0x00000001;
        regs.mem->dst_start = 0x00001001;
        printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
        printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
        printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);

        regs.mem->src_addr = (uint32_t) phy_src;
        regs.mem->dst_addr = (uint32_t) phy_dst;

        /*
        printf("Setup addresses:\n");
        printf("SRC addr: %p\n", src_buffer);
        printf("Setup addresses: %x \n", (uint32_t) regs.mem->src_addr);
        PRINTF("DST ADDR: %P\N", DST_BUFFER);              //DST_PTR.GET());
        */

        for (int iteration = 1; iteration <= 3; iteration++)
        {
            uio.unmask_interrupt();

            // initialize source buffer
            for (int i = 0; i < 31; i++)
            {
                src_buffer[i] = (iteration << 8) + i;
            }

            sync_for_device();
            //sync_for_cpu();



            std::cout << "set memory length and start dma\n";
            regs.mem->src_len_and_start_mm2s = 0x00000100;
            regs.mem->dst_len_and_start_s2mm = 0x00000100;       

            #if 0
            // busy-wait
            for (int j = 0; j < 10000000; j++)
            {  
                if ((j % 1000000) == 0) {
                    printf(".");
                }
            }
            printf("\n");
            #endif
            uint32_t l_SrcStatus = regs.mem->src_status;
            printf("DMA MM2S IRQs: Err=%d Dly=%d IOC=%d\n",
                (l_SrcStatus & ERR_IRQ_MASK) >> ERR_IRQ_SHIFT,
                (l_SrcStatus & DLY_IRQ_MASK) >> DLY_IRQ_SHIFT,
                (l_SrcStatus & IOC_IRQ_MASK) >> IOC_IRQ_SHIFT);
            if (l_SrcStatus & IOC_IRQ_MASK)
            {
                printf("!!! Got MM2S IOC interrupt\n");
            }

            uint32_t l_DstStatus = regs.mem->dst_status;
            printf("DMA S2MM IRQs: Err=%d Dly=%d IOC=%d\n",
                (l_DstStatus & ERR_IRQ_MASK) >> ERR_IRQ_SHIFT,
                (l_DstStatus & DLY_IRQ_MASK) >> DLY_IRQ_SHIFT,
                (l_DstStatus & IOC_IRQ_MASK) >> IOC_IRQ_SHIFT);
            if (l_DstStatus & IOC_IRQ_MASK)
            {
                printf("!!! Got S2MM IOC interrupt\n");
            }

            printf("!!! IRQ count: %d\n", uio.get_irq_count());


            // clear interrupt flags by writing a 1 to the IOC_Irq bit
            std::cout << "Clear interrupts\n";
            regs.mem->src_status |= IOC_IRQ_MASK;
            regs.mem->dst_status |= IOC_IRQ_MASK;

            sync_for_cpu();


            printf("Destination contents:\n");
            DumpBuffer(dst_buffer, 31);
        }

        printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
        printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
        printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);
    }
    catch (const std::runtime_error &e)
    {
        std::cerr << e.what();
    }

    return 0;
}

